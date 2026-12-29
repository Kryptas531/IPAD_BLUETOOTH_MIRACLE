import Foundation
import CoreGraphics

// SPEC §5.2 N & §5.3 F — dependency-free Swift 6 unit tests for the 16-byte BLE HID
// gamepad / rally steering wheel:
// - 239-byte legacy report-map prefix identity + 64-byte HID 1.11 Report ID 7 block
// - 16-byte little-endian serialization and strict clamping (-32767...32767, 0...32767)
// - Rally wheel swing-twist decomposition (CW/CCW, 65° tilted baseline, pitch wobble rejection,
//   q/-q equivalence) and continuous phase unwrapping past ±180° to ±270° with zero-drift return
// - Lock presets (±90°/±135°/±180°/±270°), Linear/Expo curves, live preset update, RECENTER
//   clearing lx while preserving held analog brake/gas/handbrake and buttons, and neutralization
// - Screamer RacingSourceState 16-bit compatibility
// - Latest-state-wins backpressure and gamepad unsubscribe isolation
//
// Compiled and run on macOS GitHub Actions (`.github/workflows/unsigned.yml`):
//   swiftc -swift-version 6 \
//       BTRemote/LowEnergy/HIDReports.swift \
//       BTRemote/LowEnergy/HIDProfile.swift \
//       BTRemote/GyroAim.swift \
//       BTRemoteTests/GamepadTests.swift \
//       -o .build/gamepad-tests && .build/gamepad-tests

struct FakeGamepadTransport {
    var cached = GamepadReport.neutral.data
    var pending = GamepadPendingState()
    var pendingBroadcast: Data?
    var sentCount = 0
    var gamepadSubscribedCentrals: Set<UUID> = []
    var keyboardMouseOnlyCentrals: Set<UUID> = []

    mutating func sendGamepad(_ report: GamepadReport) {
        guard !gamepadSubscribedCentrals.isEmpty else { return }
        cached = report.data
        pending.replace(report.data)
        sentCount += 1
    }

    mutating func didSubscribeGamepad(cached newest: Data) {
        guard !gamepadSubscribedCentrals.isEmpty else { return }
        pending.replace(newest)
        sentCount += 1
    }

    mutating func updateValue(_ data: Data) {
        pendingBroadcast = data
    }
}

@main
struct GamepadTests {
    static func main() {
        var failures: [String] = []
        var checks = 0

        func expect(_ condition: Bool, _ name: String) {
            checks += 1
            if !condition { failures.append(name) }
        }

        func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ name: String) {
            checks += 1
            if actual != expected {
                failures.append("\(name): expected \(expected), got \(actual)")
            }
        }

        func expectClose(_ actual: Double, _ expected: Double, _ tolerance: Double,
                         _ name: String) {
            checks += 1
            if !(abs(actual - expected) <= tolerance) || actual.isNaN {
                failures.append("\(name): expected \(expected) ±\(tolerance), got \(actual)")
            }
        }

        /// A unit quaternion for a right-hand rotation of `degrees` about `axis`.
        func quaternion(_ axisX: Double, _ axisY: Double, _ axisZ: Double,
                        degrees: Double) -> RacingQuaternion {
            let half = degrees * Double.pi / 360.0
            let s = sin(half)
            let n = sqrt(axisX * axisX + axisY * axisY + axisZ * axisZ)
            return RacingQuaternion(w: cos(half), x: axisX * s / n, y: axisY * s / n,
                                    z: axisZ * s / n)
        }

        /// Hamilton product `a ⊗ b`.
        func multiply(_ a: RacingQuaternion, _ b: RacingQuaternion) -> RacingQuaternion {
            RacingQuaternion(
                w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
                x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
                y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
                z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
            )
        }

        func leBytes(_ values: [UInt16]) -> [UInt8] {
            var out: [UInt8] = []
            for v in values {
                out.append(UInt8(v & 0xFF))
                out.append(UInt8((v >> 8) & 0xFF))
            }
            return out
        }

        let neutralBytes = [UInt8](repeating: 0, count: 16)

        // MARK: 1. Report IDs and Report Reference (SPEC §5.2 B/C, §5.3 A)

        expectEqual(
            [
                ReportID.mouse.rawValue,
                ReportID.keyboard.rawValue,
                ReportID.keyboardLEDs.rawValue,
                ReportID.battery.rawValue,
                ReportID.systemControl.rawValue,
                ReportID.consumerControl.rawValue,
            ],
            [1, 2, 3, 4, 5, 6],
            "existing report IDs 1...6 are unchanged"
        )
        expectEqual(ReportID.gamepad.rawValue, 7, "gamepad takes Report ID 7")
        expectEqual(
            ReportID.gamepad.descriptor(.input),
            Data([7, 1]),
            "gamepad Report Reference descriptor is [7, input]"
        )

        // MARK: 2. 16-byte little-endian payload & clamping (SPEC §5.3 A)

        expectEqual(GamepadReport.byteCount, 16, "GamepadReport.byteCount is 16")
        expectEqual(GamepadReport.zero, GamepadReport.neutral, "zero and neutral aliases match")
        expectEqual(
            Array(GamepadReport.neutral.data),
            neutralBytes,
            "neutral report is 16 zero bytes with no leading Report ID byte"
        )
        expectEqual(GamepadReport.neutral.data.count, 16, "payload fits inside 20-byte ATT MTU")

        let sampleReport = GamepadReport(
            buttons: [.a, .shiftDown, .clutch], // bits 0, 3, 10 -> 0x0409
            lx: -32767, // 0x8001 -> [0x01, 0x80]
            ly: -1000,  // 0xFC18 -> [0x18, 0xFC]
            rx: 32767,  // 0x7FFF -> [0xFF, 0x7F]
            ry: 1234,   // 0x04D2 -> [0xD2, 0x04]
            lt: 32767,  // 0x7FFF -> [0xFF, 0x7F]
            rt: 16384,  // 0x4000 -> [0x00, 0x40]
            slider: 20000 // 0x4E20 -> [0x20, 0x4E]
        )
        expectEqual(
            Array(sampleReport.data),
            leBytes([
                0x0409,
                UInt16(bitPattern: Int16(-32767)),
                UInt16(bitPattern: Int16(-1000)),
                UInt16(bitPattern: Int16(32767)),
                UInt16(bitPattern: Int16(1234)),
                32767,
                16384,
                20000
            ]),
            "16-byte little-endian field order: buttons, lx, ly, rx, ry, lt, rt, slider"
        )
        expectEqual(sampleReport.data.count, 16, "populated report is exactly 16 bytes")

        // Clamping extremes
        expectEqual(GamepadReport.clampSigned(Int16.min), -32767, "signed clamp lifts -32768 to -32767")
        expectEqual(GamepadReport.clampSigned(32767), 32767, "signed clamp keeps +32767")
        expectEqual(GamepadReport.clampUnsigned(UInt16.max), 32767, "unsigned clamp caps 65535 to 32767")
        expectEqual(GamepadReport.clampUnsigned(40000), 32767, "unsigned clamp caps >32767 to 32767")
        expectEqual(GamepadReport.clampUnsigned(0), 0, "unsigned clamp keeps 0")

        let clampedReport = GamepadReport(
            buttons: GamepadButtons(rawValue: 0xFFFF),
            lx: Int16.min,
            ly: Int16.min,
            rx: Int16.max,
            ry: 0,
            lt: UInt16.max,
            rt: 50000,
            slider: 60000
        )
        expectEqual(
            Array(clampedReport.data),
            leBytes([
                0xFFFF,
                UInt16(bitPattern: Int16(-32767)),
                UInt16(bitPattern: Int16(-32767)),
                UInt16(bitPattern: Int16(32767)),
                0,
                32767,
                32767,
                32767
            ]),
            "out-of-range axis/trigger/slider values clamp cleanly on the wire and all 16 buttons transmit"
        )

        // MARK: 3. Rally wheel swing-twist & continuous phase unwrapping (SPEC §5.3 C/F)

        let neutralPose = RacingQuaternion(w: 1, x: 0, y: 0, z: 0)

        // Pure CW / CCW turns about local screen-normal Z
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: neutralPose, to: quaternion(0, 0, -1, degrees: 45)) ?? .nan,
            45.0, 1e-6,
            "swing-twist clockwise turn is positive"
        )
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: neutralPose, to: quaternion(0, 0, 1, degrees: 45)) ?? .nan,
            -45.0, 1e-6,
            "swing-twist counterclockwise turn is negative"
        )
        expectEqual(
            WheelSteeringMapper.swingTwistDegrees(from: neutralPose, to: neutralPose),
            0.0,
            "swing-twist identity pose maps to exact 0"
        )

        // Tilted baseline (65° pitch toward driver) + pitch/roll wobble rejection
        let tiltedBaseline = quaternion(1, 0, 0, degrees: 65)
        let turnedFromTilted = multiply(tiltedBaseline, quaternion(0, 0, -1, degrees: 90))
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: turnedFromTilted) ?? .nan,
            90.0, 1e-6,
            "90° clockwise turn from 65° tilted baseline reads +90°"
        )
        // Add 20° wrist pitch wobble in both composition orders (swing * twist and twist * swing)
        let wobbleAfter = multiply(turnedFromTilted, quaternion(1, 0, 0, degrees: 20))
        let wobbleBefore = multiply(
            multiply(tiltedBaseline, quaternion(1, 0, 0, degrees: 20)),
            quaternion(0, 0, -1, degrees: 90)
        )
        let rollWobble = multiply(turnedFromTilted, quaternion(0, 1, 0, degrees: -18))
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: wobbleAfter) ?? .nan,
            90.0, 1e-6,
            "swing-twist rejects +20° wrist pitch wobble after turn"
        )
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: wobbleBefore) ?? .nan,
            90.0, 1e-6,
            "swing-twist rejects +20° wrist pitch wobble before turn"
        )
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: rollWobble) ?? .nan,
            90.0, 1e-6,
            "swing-twist rejects -18° wrist roll wobble"
        )
        // Pure pitch wobble with zero twist produces exact 0°
        let purePitchWobble = multiply(tiltedBaseline, quaternion(1, 0, 0, degrees: 45))
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: purePitchWobble) ?? .nan,
            0.0, 1e-9,
            "pure 45° pitch wobble from 65° tilted baseline produces 0° steering"
        )

        // q / -q equivalence
        let negatedTurn = RacingQuaternion(
            w: -turnedFromTilted.w, x: -turnedFromTilted.x,
            y: -turnedFromTilted.y, z: -turnedFromTilted.z
        )
        expectClose(
            WheelSteeringMapper.swingTwistDegrees(from: tiltedBaseline, to: negatedTurn) ?? .nan,
            90.0, 1e-6,
            "q and -q map to identical swing-twist degrees"
        )

        // Continuous phase unwrapping past ±180° to +270° and back to exact 0° (zero drift)
        var wheelCW = WheelSourceState()
        wheelCW.lockPreset = .deg270
        wheelCW.curvePreset = .linear
        wheelCW.updateAttitude(tiltedBaseline) // baseline at 0°
        expectEqual(wheelCW.continuousDegrees, 0.0, "first attitude sample sets baseline at 0°")
        expectEqual(wheelCW.gamepad.lx, 0, "baseline establishment emits lx = 0")

        // Turn clockwise from 0° -> +270° in 15° steps (crossing +180° seam!)
        var prevDeg = 0.0
        for step in stride(from: 15.0, through: 270.0, by: 15.0) {
            var q = multiply(tiltedBaseline, quaternion(0, 0, -1, degrees: step))
            // Alternate q / -q sign on odd steps to verify sign flips never confuse unwrapping
            if Int(step / 15.0) % 2 == 1 {
                q = RacingQuaternion(w: -q.w, x: -q.x, y: -q.y, z: -q.z)
            }
            wheelCW.updateAttitude(q)
            expect(
                wheelCW.continuousDegrees > prevDeg,
                "unwrapping stays strictly increasing across +180° at +\(Int(step))°"
            )
            expectClose(
                wheelCW.continuousDegrees, step, 1e-6,
                "continuous angle matches +\(Int(step))°"
            )
            prevDeg = wheelCW.continuousDegrees
        }
        expectEqual(wheelCW.gamepad.lx, 32767, "at +270° with ±270° lock, lx reaches +32767")

        // Unwind back from +270° -> 0° in 15° steps and verify exact 0° (zero drift!)
        for step in stride(from: 255.0, through: 0.0, by: -15.0) {
            let q = multiply(tiltedBaseline, quaternion(0, 0, -1, degrees: step))
            wheelCW.updateAttitude(q)
            expectClose(
                wheelCW.continuousDegrees, step, 1e-6,
                "unwinding matches +\(Int(step))°"
            )
        }
        expectEqual(wheelCW.continuousDegrees, 0.0, "returning to baseline after +270° turn has exact 0.0° (zero drift)")
        expectEqual(wheelCW.gamepad.lx, 0, "returning to baseline produces exact lx = 0")

        // Turn counter-clockwise from 0° -> -270° (crossing -180° seam!) and back to 0°
        prevDeg = 0.0
        for step in stride(from: -15.0, through: -270.0, by: -15.0) {
            let q = multiply(tiltedBaseline, quaternion(0, 0, -1, degrees: step))
            wheelCW.updateAttitude(q)
            expect(
                wheelCW.continuousDegrees < prevDeg,
                "unwrapping stays strictly decreasing across -180° at \(Int(step))°"
            )
            expectClose(
                wheelCW.continuousDegrees, step, 1e-6,
                "continuous angle matches \(Int(step))°"
            )
            prevDeg = wheelCW.continuousDegrees
        }
        expectEqual(wheelCW.gamepad.lx, -32767, "at -270° with ±270° lock, lx reaches -32767")

        for step in stride(from: -255.0, through: 0.0, by: 15.0) {
            let q = multiply(tiltedBaseline, quaternion(0, 0, -1, degrees: step))
            wheelCW.updateAttitude(q)
        }
        expectEqual(wheelCW.continuousDegrees, 0.0, "returning to baseline after -270° turn has exact 0.0°")
        expectEqual(wheelCW.gamepad.lx, 0, "returning from -270° produces exact lx = 0")

        // MARK: 4. Lock presets, deadzone, linear/expo curves (SPEC §5.3 C)

        expectEqual(WheelLockPreset.defaultPreset, .deg135, "default wheel lock preset is ±135°")
        expectEqual(WheelLockPreset.deg90.next, .deg135, "lock cycle 90 -> 135")
        expectEqual(WheelLockPreset.deg135.next, .deg180, "lock cycle 135 -> 180")
        expectEqual(WheelLockPreset.deg180.next, .deg270, "lock cycle 180 -> 270")
        expectEqual(WheelLockPreset.deg270.next, .deg90, "lock cycle 270 -> 90")
        expectEqual(WheelLockPreset(storedDegrees: 999), .deg135, "invalid stored lock falls back to ±135°")

        expectEqual(WheelCurvePreset.defaultPreset, .linear, "default wheel curve is Linear (1.0)")
        expectEqual(WheelCurvePreset.linear.exponent, 1.0, "linear exponent is 1.0")
        expectEqual(WheelCurvePreset.expo.exponent, 1.3, "expo exponent is 1.3")
        expectEqual(WheelCurvePreset.linear.toggled, .expo, "curve toggle linear -> expo")
        expectEqual(WheelCurvePreset.expo.toggled, .linear, "curve toggle expo -> linear")
        expectEqual(WheelCurvePreset(storedRawValue: "unknown"), .linear, "invalid stored curve falls back to linear")

        expectEqual(WheelTuning.deadzoneDegrees, 1.0, "wheel deadzone is 1°")
        expectEqual(WheelSteeringMapper.axis(fromAngle: 0.5), 0, "0.5° stays inside 1° deadzone")
        expectEqual(WheelSteeringMapper.axis(fromAngle: 1.0), 0, "1.0° stays inside 1° deadzone")
        expectEqual(WheelSteeringMapper.axis(fromAngle: -1.0), 0, "-1.0° stays inside 1° deadzone")
        // Midpoint of 1°...135° is 68° (fraction = 0.5)
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: 68.0, lockDegrees: 135.0, curve: .linear),
            16384,
            "linear curve midpoint at 68° (±135° lock) gives half full-scale (16384)"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: -68.0, lockDegrees: 135.0, curve: .linear),
            -16384,
            "linear curve keeps negative sign"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: 68.0, lockDegrees: 135.0, curve: .expo),
            13308,
            "expo 1.3 midpoint at 68° (±135° lock) gives 0.5^1.3 * 32767 = 13308"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: -68.0, lockDegrees: 135.0, curve: .expo),
            -13308,
            "expo 1.3 keeps negative sign"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: 135.0, lockDegrees: 135.0, curve: .linear),
            32767,
            "at +135° lock, lx reaches +32767"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: 200.0, lockDegrees: 135.0, curve: .linear),
            32767,
            "beyond +135° lock clamps cleanly to +32767"
        )
        expectEqual(
            WheelSteeringMapper.axis(fromAngle: -200.0, lockDegrees: 135.0, curve: .linear),
            -32767,
            "beyond -135° lock clamps cleanly to -32767"
        )

        // MARK: 5. Rally wheel multi-control isolation, RECENTER & neutralization (SPEC §5.3 C/D/E)

        var wheel = WheelSourceState()
        wheel.updateAttitude(neutralPose)
        wheel.updateAttitude(quaternion(0, 0, -1, degrees: 68)) // +68° -> 16384 linear at ±135°
        wheel.setBrake(0.6)     // 19660
        wheel.setGas(0.8)       // 26214
        wheel.setHandbrake(1.0) // 32767
        wheel.setButton(.shiftUp, pressed: true)
        wheel.setButton(.clutch, pressed: true)
        wheel.setButton(.lights, pressed: true)

        expectEqual(wheel.gamepad.lx, 16384, "steering holds +16384 before preset switch")
        expectEqual(wheel.gamepad.lt, 19660, "analog brake 0.6 encodes to 19660")
        expectEqual(wheel.gamepad.rt, 26214, "analog gas 0.8 encodes to 26214")
        expectEqual(wheel.gamepad.slider, 32767, "analog handbrake 1.0 encodes to 32767")
        expectEqual(wheel.gamepad.buttons, [.shiftUp, .clutch, .lights], "simultaneous rally buttons coexist")

        // Live settings change updates lx without losing baseline
        wheel.applySteeringSettings(lock: .deg135, curve: .expo)
        expectEqual(wheel.gamepad.lx, 13308, "live curve toggle updates lx immediately without resetting baseline")
        expect(wheel.baseline != nil, "live curve toggle keeps active baseline")

        // Instant RECENTER clears lx & baseline while preserving ALL held pedals/handbrake/buttons
        wheel.recenterSteering()
        expectEqual(wheel.gamepad.lx, 0, "wheel RECENTER clears lx immediately")
        expectEqual(wheel.continuousDegrees, 0.0, "wheel RECENTER clears continuous angle")
        expect(wheel.baseline == nil, "wheel RECENTER clears baseline for next sample")
        expectEqual(wheel.gamepad.lt, 19660, "wheel RECENTER preserves held analog brake")
        expectEqual(wheel.gamepad.rt, 26214, "wheel RECENTER preserves held analog gas")
        expectEqual(wheel.gamepad.slider, 32767, "wheel RECENTER preserves held analog handbrake")
        expectEqual(wheel.gamepad.buttons, [.shiftUp, .clutch, .lights], "wheel RECENTER preserves held rally buttons")

        // Releasing individual controls isolates every other held field
        wheel.setButton(.clutch, pressed: false)
        expectEqual(wheel.gamepad.buttons, [.shiftUp, .lights], "releasing clutch clears only bit 10")
        wheel.setHandbrake(0.0)
        expectEqual(wheel.gamepad.slider, 0, "releasing handbrake zeroes slider only")
        expectEqual(wheel.gamepad.lt, 19660, "releasing handbrake preserves brake")
        expectEqual(wheel.gamepad.rt, 26214, "releasing handbrake preserves gas")

        // Full neutralization
        wheel.neutralize()
        expectEqual(Array(wheel.gamepad.data), neutralBytes, "wheel neutralize produces 16 zero bytes")
        expectEqual(wheel.brakeFraction, 0.0, "wheel neutralize clears brakeFraction")
        expectEqual(wheel.gasFraction, 0.0, "wheel neutralize clears gasFraction")
        expectEqual(wheel.handbrakeFraction, 0.0, "wheel neutralize clears handbrakeFraction")
        expect(wheel.heldButtons.isEmpty, "wheel neutralize clears heldButtons")

        // MARK: 6. Screamer RacingSourceState 16-bit compatibility (SPEC §5.2 & §5.3 B)

        expectEqual(RacingTuning.gyroDeadzoneDegrees, 2, "Screamer deadzone remains 2°")
        expectEqual(RacingTuning.gyroFullLockDegrees, 32, "Screamer full lock remains 32°")
        expectEqual(RacingTuning.expo, 1.4, "Screamer expo remains 1.4")
        expectEqual(RacingMapper.axis(fromAngle: 1), 0, "Screamer deadzone holds 0")
        expectEqual(RacingMapper.axis(fromAngle: 32), 32767, "Screamer full lock reaches +32767")
        expectEqual(RacingMapper.axis(fromAngle: -32), -32767, "Screamer left full lock reaches -32767")
        expectEqual(RacingMapper.axis(fromAngle: 17), 12416, "Screamer expo 1.4 midpoint scales cleanly to 16-bit")
        expectEqual(RacingMapper.axis(fromAngle: -17), -12416, "Screamer expo 1.4 keeps sign")

        expectEqual(RacingMapper.axis(fromDrag: 8), 0, "Screamer floating drag deadzone holds 0")
        expectEqual(RacingMapper.axis(fromDrag: 100), 32767, "Screamer full drag reaches +32767")
        expectEqual(RacingMapper.axis(fromDrag: -100), -32767, "Screamer left drag reaches -32767")
        expectEqual(RacingMapper.axis(fromDrag: 54), 16384, "Screamer half drag gives +16384")

        var racing = RacingSourceState()
        racing.setButton(.a, pressed: true)
        racing.setButton(.b, pressed: true)
        racing.setButton(.x, pressed: true)
        racing.setTrigger(.brake, pressed: true)
        racing.setTrigger(.gas, pressed: true)
        racing.beginTouch(at: CGPoint(x: 40, y: 20))
        racing.moveTouch(to: CGPoint(x: 140, y: 20))
        expectEqual(
            Array(racing.gamepad.data),
            leBytes([0x0007, 0, 0, 32767, 0, 32767, 32767, 0]),
            "Screamer racing state packs into 16-bit report with slider = 0"
        )
        racing.gamepad.lx = RacingMapper.axis(fromAngle: 32)
        racing.recenterSteering()
        expectEqual(racing.gamepad.lx, 0, "Screamer recenter clears lx")
        expectEqual(racing.gamepad.rx, 32767, "Screamer recenter keeps RX")
        expectEqual(racing.gamepad.lt, 32767, "Screamer recenter keeps LT")
        expectEqual(racing.gamepad.rt, 32767, "Screamer recenter keeps RT")
        expectEqual(racing.gamepad.buttons, [.a, .b, .x], "Screamer recenter keeps A/B/X")
        racing.neutralize()
        expectEqual(Array(racing.gamepad.data), neutralBytes, "Screamer neutralize clears all 16 bytes")

        // Screamer screen-normal steering checks
        let heldPose = multiply(quaternion(1, 0, 0, degrees: 40), quaternion(0, 0, 1, degrees: 25))
        expectClose(
            RacingMapper.screenNormalDegrees(from: neutralPose, to: quaternion(0, 0, -1, degrees: 32)),
            32.0, 1e-6,
            "Screamer CW turn is positive"
        )
        expectClose(
            RacingMapper.screenNormalDegrees(from: heldPose, to: multiply(heldPose, quaternion(0, 0, -1, degrees: 32))),
            32.0, 1e-6,
            "Screamer CW turn from held pose is positive"
        )
        expectClose(
            RacingMapper.screenNormalDegrees(from: heldPose, to: multiply(heldPose, quaternion(1, 0, 0, degrees: 45))),
            0.0, 1e-9,
            "Screamer pure X rotation produces no steering"
        )

        // MARK: 7. Nested modes & 1-to-1 button bit assignments (SPEC §5.2 G, §5.3 B/D)

        expectEqual(GameInputMode.touch.rawValue, "touch", "touch resolves")
        expectEqual(GameInputMode.gyro.rawValue, "gyro", "gyro resolves")
        expectEqual(GameInputMode.hybrid.rawValue, "hybrid", "hybrid resolves")
        expectEqual(GameInputMode.racing.rawValue, "racing", "racing resolves")
        expectEqual(GameInputMode.wheel.rawValue, "wheel", "wheel resolves as nested GAME input mode")
        expectEqual(GameInputMode(rawValue: "trackpad"), nil, "no fourth top-level mode added")

        let allAssignedBits: [UInt16] = [
            GamepadButtons.a.rawValue,
            GamepadButtons.b.rawValue,
            GamepadButtons.x.rawValue,
            GamepadButtons.shiftDown.rawValue,
            GamepadButtons.shiftUp.rawValue,
            GamepadButtons.resetCar.rawValue,
            GamepadButtons.camera.rawValue,
            GamepadButtons.wipers.rawValue,
            GamepadButtons.lights.rawValue,
            GamepadButtons.menu.rawValue,
            GamepadButtons.clutch.rawValue,
        ]
        expectEqual(
            allAssignedBits,
            (0..<11).map { UInt16(1 << $0) },
            "11 gamepad/rally button bits (bits 0..10) are contiguous, unique, and 1-to-1"
        )

        // MARK: 8. Latest-state-wins backpressure & unsubscribe isolation (SPEC §5.2 E/L, §5.3 E)

        var pending = GamepadPendingState()
        let first = GamepadReport(buttons: [.shiftUp], lx: 12000, rt: 32767).data
        let second = GamepadReport(buttons: [.shiftDown], lx: -24000, lt: 20000, slider: 32767).data
        pending.replace(first)
        pending.replace(second)
        expectEqual(pending.data, second, "latest-state-wins replaces pending state")
        expectEqual(pending.take(ifReady: false), nil, "take(ifReady: false) retains pending state")
        expectEqual(pending.data, second, "pending state survives non-ready callback")
        expectEqual(pending.take(ifReady: true), second, "take(ifReady: true) drains newest state once")
        expectEqual(pending.take(ifReady: true), nil, "drained state is never replayed")

        var detached = FakeGamepadTransport()
        detached.gamepadSubscribedCentrals = []
        detached.keyboardMouseOnlyCentrals = [UUID()]
        detached.sendGamepad(GamepadReport(buttons: [.clutch], lx: 30000, rt: 32767, slider: 32767))
        expectEqual(detached.sentCount, 0, "keyboard/mouse-only central is not a gamepad recipient")
        expectEqual(detached.pending.data, nil, "no gamepad state queued when unsubscribed")
        expectEqual(Array(detached.cached), neutralBytes, "unsubscribed gamepad cache stays 16 zero bytes")

        var bootstrap = FakeGamepadTransport()
        bootstrap.gamepadSubscribedCentrals = [UUID()]
        bootstrap.sendGamepad(GamepadReport(buttons: [.shiftUp], lx: 10000, rt: 32767))
        let heldBootstrap = bootstrap.cached
        bootstrap.didSubscribeGamepad(cached: heldBootstrap)
        expectEqual(bootstrap.pendingBroadcast, nil, "bootstrap gamepad state never lands in pendingBroadcast")
        expectEqual(bootstrap.pending.data, heldBootstrap, "bootstrap state stays in single gamepad slot")
        bootstrap.sendGamepad(.neutral)
        expectEqual(bootstrap.pending.take(), GamepadReport.neutral.data, "neutral release overrides bootstrap state")

        // MARK: 9. Report map: 239-byte legacy prefix + 64-byte HID 1.11 Report ID 7 block (SPEC §5.3 A)

        let legacyMap: [UInt8] = [
            0x05, 0x01, 0x09, 0x02, 0xA1, 0x01, 0x85, 0x01, 0x09, 0x01, 0xA1, 0x00, 0x05, 0x09,
            0x19, 0x01, 0x29, 0x03, 0x75, 0x01, 0x95, 0x03, 0x15, 0x00, 0x25, 0x01, 0x81, 0x02,
            0x95, 0x05, 0x81, 0x03, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x38, 0x75, 0x08,
            0x95, 0x03, 0x15, 0x81, 0x25, 0x7F, 0x81, 0x06, 0xC0, 0xC0,
            // keyboard input + LED output (report IDs 2 and 3)
            0x05, 0x01, 0x09, 0x06, 0xA1, 0x01, 0x85, 0x02, 0x05, 0x07, 0x19, 0xE0, 0x29, 0xE7,
            0x75, 0x01, 0x95, 0x08, 0x15, 0x00, 0x25, 0x01, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08,
            0x81, 0x01, 0x19, 0x00, 0x29, 0xDD, 0x95, 0x06, 0x25, 0xDD, 0x81, 0x00, 0x85, 0x03,
            0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x95, 0x05, 0x75, 0x01, 0x25, 0x01, 0x91, 0x02,
            0x95, 0x03, 0x91, 0x03, 0xC0,
            // battery via HID (report ID 4)
            0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x04, 0x05, 0x06, 0x09, 0x20, 0x75, 0x08,
            0x95, 0x01, 0x15, 0x00, 0x25, 0x64, 0x81, 0x02, 0xC0,
            // system control (report ID 5)
            0x05, 0x01, 0x09, 0x80, 0xA1, 0x01, 0x85, 0x05, 0x09, 0x81, 0x09, 0x82, 0x09, 0x8E,
            0x09, 0xA8, 0x09, 0x8F, 0x09, 0x85, 0x09, 0x86, 0x09, 0xA7, 0x75, 0x01, 0x95, 0x08,
            0x15, 0x00, 0x25, 0x01, 0x81, 0x06, 0xC0,
            // consumer control (report ID 6)
            0x05, 0x0C, 0x09, 0x01, 0xA1, 0x01, 0x85, 0x06, 0x19, 0x00, 0x2A, 0x74, 0x01,
            0x75, 0x10, 0x95, 0x01, 0x15, 0x00, 0x26, 0x74, 0x01, 0x81, 0x00,
            0x1A, 0x81, 0x01, 0x2A, 0xCB, 0x01, 0x95, 0x01, 0x75, 0x08, 0x15, 0x01, 0x25, 0x4B,
            0x81, 0x00, 0x1A, 0x01, 0x02, 0x2A, 0xB0, 0x02, 0x25, 0xB0, 0x81, 0x00,
            0xA1, 0x03, 0x19, 0x00, 0x29, 0xFF, 0x95, 0x01, 0x75, 0x08, 0x15, 0x00, 0x25, 0xFF,
            0x81, 0x00, 0xC0, 0xC0,
        ]
        expectEqual(legacyMap.count, 239, "legacy Report IDs 1..6 map is 239 bytes")
        expectEqual(
            Array(HIDProfile.reportMapData.prefix(239)),
            legacyMap,
            "every legacy Report IDs 1..6 byte is 100% byte-identical"
        )

        let expectedReportID7: [UInt8] = [
            0x05, 0x01, // Usage Page (Generic Desktop)
            0x09, 0x04, // Usage (Joystick)
            0xA1, 0x01, // Collection (Application)
            0x85, 0x07, //   Report ID (7)
            0x05, 0x09, //   Usage Page (Button)
            0x19, 0x01, //   Usage Min (1)
            0x29, 0x10, //   Usage Max (16)
            0x15, 0x00, //   Logical Min (0)
            0x25, 0x01, //   Logical Max (1)
            0x75, 0x01, //   Report Size (1)
            0x95, 0x10, //   Report Count (16)
            0x81, 0x02, //   Input (Data,Var,Abs)
            0x05, 0x01, //   Usage Page (Generic Desktop)
            0x09, 0x30, //   Usage (X)
            0x09, 0x31, //   Usage (Y)
            0x09, 0x33, //   Usage (Rx)
            0x09, 0x34, //   Usage (Ry)
            0x16, 0x01, 0x80, // Logical Min (-32767)
            0x26, 0xFF, 0x7F, // Logical Max (32767)
            0x75, 0x10, //   Report Size (16)
            0x95, 0x04, //   Report Count (4)
            0x81, 0x02, //   Input (Data,Var,Abs)
            0x09, 0x32, //   Usage (Z)
            0x09, 0x35, //   Usage (Rz)
            0x09, 0x36, //   Usage (Slider)
            0x15, 0x00, //   Logical Min (0)
            0x26, 0xFF, 0x7F, // Logical Max (32767)
            0x75, 0x10, //   Report Size (16)
            0x95, 0x03, //   Report Count (3)
            0x81, 0x02, //   Input (Data,Var,Abs)
            0xC0,       // End Collection
        ]
        expectEqual(expectedReportID7.count, 64, "Report ID 7 descriptor block is 64 bytes")
        expectEqual(
            Array(HIDProfile.reportMapData.dropFirst(239)),
            expectedReportID7,
            "Report ID 7 HID 1.11 descriptor block matches byte-for-byte"
        )
        expectEqual(HIDProfile.reportMapData.count, 239 + 64, "report map total is 303 bytes")

        if failures.isEmpty {
            print("GamepadTests: all \(checks) checks passed")
            exit(0)
        }
        print("GamepadTests: \(failures.count) of \(checks) checks FAILED")
        for failure in failures {
            print("  - \(failure)")
        }
        exit(1)
    }
}
