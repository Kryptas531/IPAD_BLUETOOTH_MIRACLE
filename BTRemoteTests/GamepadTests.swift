import Foundation
import CoreGraphics

// SPEC §5.2 N — dependency-free coverage for the Screamer racing gamepad:
// the byte-exact gamepad encoding (field order, widths, signedness, clamping at
// full scale), the §5.2 H wheel steering mapping (`RacingMapper.screenNormalDegrees`
// + `RacingSourceState.recenterSteering()`, the committed wheel fix `7be857e`
// [spec 9adfd9d]), the latest-state-wins backpressure rule and the §5.2 L lifecycle rule
// (BLE loss neutralizes every racing source; a disconnected state cannot be cached or
// carried into a fresh racing session).
//
// The wheel-steering and RECENTER coverage below is written against the committed production
// mapping (`7be857e` [spec 9adfd9d]) and has NOT been compiled or run locally: Swift cannot be
// compiled on the Windows host used for this work (§12), so this
// harness is built and run by CI: see the "Test" step in
// `.github/workflows/unsigned.yml`. Like `companion/WindowsForeground.Tests` it uses
// no test framework and no third-party dependency — the production files are
// compiled straight into the test binary.
//
// Manual local run (macOS with Xcode):
//   swiftc -swift-version 6 \
//       BTRemote/LowEnergy/HIDReports.swift \
//       BTRemote/LowEnergy/HIDProfile.swift \
//       BTRemote/GyroAim.swift \
//       BTRemote/WF2Input.swift \
//       BTRemote/WF2Telemetry.swift \
//       BTRemoteTests/GamepadTests.swift \
//       -o .build/gamepad-tests && .build/gamepad-tests

/// SPEC §5.2 L: mirrors the guard of `HIDPeripheral.sendGamepad` — a gamepad state is only
/// cached and queued when the gamepad report characteristic exists AND at least one
/// non-inactive central is subscribed to THAT characteristic — so the unsubscribe/disconnect
/// rule is checkable without CoreBluetooth.
///
/// `gamepadSubscribedCentrals` mirrors `HIDPeripheral.gamepadSubscribedCentrals`. A plain
/// `subscribedCentrals`/`connectedCentrals` set cannot stand in for it: every report
/// characteristic shares the 0x2A4D UUID and is only distinguished by its Report Reference
/// descriptor, so the central that stays subscribed to keyboard/mouse after the gamepad
/// characteristic unsubscribes is NOT a gamepad recipient.
struct FakeGamepadTransport {
    var cached = GamepadReport.zero.data
    var pending = GamepadPendingState()
    /// The generic shared slot (`HIDPeripheral.pendingBroadcast`). A gamepad payload must
    /// never land here: `peripheralManagerIsReadyToUpdateSubscribers` drains it first and a
    /// later release/unsubscribe clears `pending` only, so a gamepad state parked in it would
    /// be replayed on its own and violate latest-state-wins/release semantics.
    var pendingBroadcast: Data?
    var sentCount = 0
    /// centrals subscribed to the Report ID 7 (gamepad) characteristic
    var gamepadSubscribedCentrals: Set<UUID> = []
    /// the same central, still subscribed to keyboard/mouse only — never a gamepad recipient
    var keyboardMouseOnlyCentrals: Set<UUID> = []

    mutating func sendGamepad(_ report: GamepadReport) {
        guard !gamepadSubscribedCentrals.isEmpty else { return }
        cached = report.data
        // Stands in for a rejected `updateValue`: the newest state is held, never queued.
        pending.replace(report.data)
        sentCount += 1
    }

    /// Mirrors the gamepad branch of `HIDPeripheral.didSubscribeTo`: the cached bootstrap
    /// payload a just-subscribed host receives is a gamepad state like any other, so it goes
    /// through `updateGamepadValue` (the single latest-wins slot), never through generic
    /// `updateValue`, whose rejected write would be parked in `pendingBroadcast`.
    mutating func didSubscribeGamepad(cached newest: Data) {
        guard !gamepadSubscribedCentrals.isEmpty else { return }
        pending.replace(newest)
        sentCount += 1
    }

    /// Mirrors generic `updateValue`: a rejected non-gamepad send is parked in the shared
    /// `pendingBroadcast` slot. Kept to prove the gamepad path never touches that slot.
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

        // The two helpers below only BUILD inputs for the production mapping. The
        // quaternion→steering arithmetic under test is never recomputed in this harness.

        /// A unit quaternion for a right-hand rotation of `degrees` about `axis`.
        func quaternion(_ axisX: Double, _ axisY: Double, _ axisZ: Double,
                        degrees: Double) -> RacingQuaternion {
            let half = degrees * Double.pi / 360
            let s = sin(half)
            let n = sqrt(axisX * axisX + axisY * axisY + axisZ * axisZ)
            return RacingQuaternion(w: cos(half), x: axisX * s / n, y: axisY * s / n,
                                    z: axisZ * s / n)
        }

        /// Hamilton product `a ⊗ b`: composes a pose that is `degrees` of rotation about
        /// an axis of a nonidentity baseline.
        func multiply(_ a: RacingQuaternion, _ b: RacingQuaternion) -> RacingQuaternion {
            RacingQuaternion(
                w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
                x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
                y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
                z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w
            )
        }

        // MARK: report IDs and Report Reference (SPEC §5.2 B/C)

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
        expectEqual(ReportID.gamepad.rawValue, 7, "the gamepad takes the next unused report ID 7")
        expectEqual(
            Set([
                ReportID.mouse.rawValue, ReportID.keyboard.rawValue, ReportID.keyboardLEDs.rawValue,
                ReportID.battery.rawValue, ReportID.systemControl.rawValue,
                ReportID.consumerControl.rawValue, ReportID.gamepad.rawValue,
            ]).count,
            7,
            "report IDs stay unique"
        )
        expectEqual(
            ReportID.gamepad.descriptor(.input),
            Data([7, 1]),
            "the gamepad Report Reference descriptor is [7, input]"
        )

        // MARK: byte-exact fixed-length payload (SPEC §5.2 C)

        expectEqual(
            Array(GamepadReport.zero.data),
            [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "the neutral report is eight zero bytes (axes 0, triggers 0, all bits released)"
        )
        expectEqual(
            GamepadReport(buttons: [.a, .b, .x], lx: -127, ly: 0, rx: 127, ry: 0, lt: 255, rt: 128).data,
            Data([0x07, 0x81, 0x00, 0x7F, 0x00, 0xFF, 0x80, 0x00]),
            "field order and widths are buttons + four signed axes + two unsigned triggers + one gear byte"
        )
        expectEqual(
            GamepadReport(buttons: [.a, .b, .x], lx: -127, ly: 0, rx: 127, ry: 0, lt: 255, rt: 128).data.count,
            8,
            "the payload is exactly 8 bytes with no leading Report ID byte"
        )
        expectEqual(GamepadReport.clampSigned(-128), -127, "signed axes clamp to -127")
        expectEqual(GamepadReport.clampSigned(127), 127, "signed clamp keeps the positive extreme")
        expectEqual(
            Array(GamepadReport(buttons: [.a], lx: -128, rx: 127, lt: 255, rt: 255).data),
            [0x01, 0x81, 0x00, 0x7F, 0x00, 0xFF, 0xFF, 0x00],
            "out-of-range field values are clamped before they are sent"
        )
        // SPEC §5.3: six one-bit buttons are defined; padding bits 6–7 are always clear.
        expectEqual(
            Array(GamepadReport(buttons: GamepadButtons(rawValue: 0xFF), lx: -127, ly: 0,
                                rx: 127, ry: 0, lt: 255, rt: 128).data),
            [0x3F, 0x81, 0x00, 0x7F, 0x00, 0xFF, 0x80, 0x00],
            "a rawValue with padding bits set still sends only bits 0–5"
        )

        // MARK: absolute steering mapping (SPEC §5.2 H)

        expectEqual(RacingTuning.gyroDeadzoneDegrees, 2, "deadzone starts at ~2 degrees")
        expectEqual(RacingTuning.gyroFullLockDegrees, 32, "full lock starts at 32 degrees")
        expectEqual(RacingTuning.expo, 1.4, "expo starts at 1.4")
        expectEqual(RacingMapper.axis(fromAngle: 1), 0, "inside the deadzone the axis stays 0")
        expectEqual(RacingMapper.axis(fromAngle: 2), 0, "at the deadzone the axis stays 0")
        expectEqual(RacingMapper.axis(fromAngle: 32), 127, "full lock reaches full-scale deflection")
        expectEqual(RacingMapper.axis(fromAngle: -32), -127, "steering left is negative")
        expectEqual(RacingMapper.axis(fromAngle: 64), 127, "beyond full lock clamps to full scale")
        expectEqual(RacingMapper.axis(fromAngle: -64), -127, "beyond full lock clamps to -full scale")
        // Half of the 2...32 degree travel (17 degrees) with expo 1.4: 0.5^1.4 * 127 = 48.16 -> 48.
        expectEqual(RacingMapper.axis(fromAngle: 17), 48, "expo 1.4 shapes the mid-range ramp")
        expectEqual(RacingMapper.axis(fromAngle: -17), -48, "the expo ramp keeps the sign")

        // MARK: floating free-surface drag (SPEC §5.2 I)

        expectEqual(RacingTuning.touchDeadzonePoints, 8, "the floating drag deadzone is ~8 pt")
        expectEqual(RacingTuning.touchFullTravelPoints, 100, "full travel is ~100 pt")
        expectEqual(RacingMapper.axis(fromDrag: 4), 0, "a drag inside the deadzone produces no RX")
        expectEqual(RacingMapper.axis(fromDrag: 8), 0, "a drag at the deadzone produces no RX")
        expectEqual(RacingMapper.axis(fromDrag: 100), 127, "full drag travel gives full-scale X")
        expectEqual(RacingMapper.axis(fromDrag: -100), -127, "dragging left gives negative X")
        expectEqual(RacingMapper.axis(fromDrag: 200), 127, "a drag past full travel clamps")
        expectEqual(RacingMapper.axis(fromDrag: 54), 64, "half travel gives half-scale X")

        // MARK: racing sources release independently, then one neutral report (SPEC §5.2 E/I/J/L)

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
            [0x07, 0x00, 0x00, 0x7F, 0x00, 0xFF, 0xFF, 0x00],
            "three ability bits, both pedals and the floating drag are held in one report"
        )
        racing.setButton(.b, pressed: false)
        expectEqual(
            Array(racing.gamepad.data),
            [0x05, 0x00, 0x00, 0x7F, 0x00, 0xFF, 0xFF, 0x00],
            "releasing one ability button clears only its own bit, the others stay held"
        )
        racing.setTrigger(.gas, pressed: false)
        expectEqual(
            Array(racing.gamepad.data),
            [0x05, 0x00, 0x00, 0x7F, 0x00, 0xFF, 0x00, 0x00],
            "releasing gas clears RT while the brake is still held"
        )
        racing.setTrigger(.brake, pressed: false)
        expectEqual(
            Array(racing.gamepad.data),
            [0x05, 0x00, 0x00, 0x7F, 0x00, 0x00, 0x00, 0x00],
            "releasing the brake clears LT while the held buttons and RX stay untouched"
        )
        racing.endTouch()
        expectEqual(
            Array(racing.gamepad.data),
            [0x05, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "ending the floating drag clears RX only"
        )
        // SPEC §5.2 L: leaving RACING (mode switch, leaving GAME, backgrounding, link loss)
        // goes through the one state-neutralization helper: every source returns to neutral
        // in a single newest-state report.
        racing.neutralize()
        expectEqual(
            Array(racing.gamepad.data),
            [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "the neutralization helper clears every field: axes 0, triggers 0, all bits released"
        )
        expect(racing.touchOrigin == nil, "neutralizing drops the floating drag origin")
        expect(racing.heldButtons.isEmpty, "neutralizing releases every ability button")

        // SPEC §5.2 C/E: steering is one field of the same single report as the pedals and
        // the ability buttons. The gyro source writes `racing.gamepad.lx` (the same state the
        // touch/button/pedal sources write their fields into) and re-sends the whole report.
        var full = RacingSourceState()
        full.gamepad.lx = RacingMapper.axis(fromAngle: -32)
        full.setTrigger(.gas, pressed: true)
        full.setButton(.a, pressed: true)
        expectEqual(
            Array(full.gamepad.data),
            [0x01, 0x81, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x00],
            "steering, gas and an ability button are held in one report"
        )

        // MARK: wheel steering = signed rotation about the device screen-normal (SPEC §5.2 H/N)

        // These checks call the ACTUAL production mapping the iOS build uses
        // (`RacingMapper.screenNormalDegrees` and `RacingSourceState.recenterSteering()`, the
        // committed wheel fix `7be857e` [spec 9adfd9d]). Nothing here re-implements the
        // quaternion→steering arithmetic; the helpers above only build the inputs.

        let neutralPose = RacingQuaternion(w: 1, x: 0, y: 0, z: 0)
        let heldPose = multiply(quaternion(1, 0, 0, degrees: 40),
                                quaternion(0, 0, 1, degrees: 25))

        // SPEC §5.2 H: a clockwise turn as the user faces the screen (a right-hand rotation
        // about the negated device screen normal) must produce POSITIVE steering.
        expectClose(RacingMapper.screenNormalDegrees(from: neutralPose,
                                                    to: quaternion(0, 0, -1, degrees: 32)),
                    RacingTuning.gyroFullLockDegrees, 1e-6,
                    "a clockwise turn about the device screen-normal is positive steering")
        // The opposite (counterclockwise) turn must produce NEGATIVE steering.
        expectClose(RacingMapper.screenNormalDegrees(from: neutralPose,
                                                    to: quaternion(0, 0, 1, degrees: 32)),
                    -RacingTuning.gyroFullLockDegrees, 1e-6,
                    "a counterclockwise turn about the device screen-normal is negative steering")

        // SPEC §5.2 H/N: a neutral and a held starting orientation. A device that never moved
        // from the recorded pose maps to exactly zero, so the stick cannot stay deflected.
        expectEqual(RacingMapper.screenNormalDegrees(from: neutralPose, to: neutralPose), 0,
                    "a device that never moved from the recorded neutral pose maps to zero")
        expectEqual(RacingMapper.screenNormalDegrees(from: heldPose, to: heldPose), 0,
                    "a device that never moved from the recorded held pose maps to zero")
        let turnedFromHeld = multiply(heldPose, quaternion(0, 0, -1, degrees: 32))
        let firstSteeringSample = RacingMapper.screenNormalDegrees(from: heldPose,
                                                                  to: turnedFromHeld)
        expectClose(firstSteeringSample, RacingTuning.gyroFullLockDegrees, 1e-6,
                    "a clockwise turn from a nonidentity (held) baseline is still positive")
        expectEqual(RacingMapper.screenNormalDegrees(from: heldPose, to: turnedFromHeld),
                    firstSteeringSample,
                    "repeating the same held pose gives the same steering angle")

        // SPEC §5.2 H: because the axis is the device's own screen normal the result must not
        // depend on how the device is held, so both landscape orientations stay symmetric.
        let landscapeLeft = quaternion(0, 0, 1, degrees: 90)
        let landscapeRight = quaternion(0, 0, -1, degrees: 90)
        expectClose(RacingMapper.screenNormalDegrees(from: landscapeLeft,
                                                    to: multiply(landscapeLeft,
                                                                quaternion(0, 0, -1,
                                                                          degrees: 32))),
                    RacingTuning.gyroFullLockDegrees, 1e-6,
                    "landscape left: the same clockwise turn gives the same positive steering")
        expectClose(RacingMapper.screenNormalDegrees(from: landscapeRight,
                                                    to: multiply(landscapeRight,
                                                                quaternion(0, 0, -1,
                                                                          degrees: 32))),
                    RacingTuning.gyroFullLockDegrees, 1e-6,
                    "landscape right: the same clockwise turn gives the same positive steering")

        // SPEC §5.2 N: `q` and `-q` describe the same rotation, so a turn handed to the
        // production mapping in either representation must map identically.
        let turnedNegated = RacingQuaternion(w: -turnedFromHeld.w, x: -turnedFromHeld.x,
                                            y: -turnedFromHeld.y, z: -turnedFromHeld.z)
        expectEqual(RacingMapper.screenNormalDegrees(from: heldPose, to: turnedNegated),
                    firstSteeringSample,
                    "q and -q (the same rotation) map to the same steering angle")

        // SPEC §5.2 H/N: a pure device-X (somersault) rotation is not steering, from either a
        // neutral or a nonidentity baseline.
        expectEqual(RacingMapper.screenNormalDegrees(from: neutralPose,
                                                    to: quaternion(1, 0, 0, degrees: 45)), 0,
                    "a pure device-X (somersault) rotation produces no steering")
        expectClose(RacingMapper.screenNormalDegrees(from: heldPose,
                                                    to: multiply(heldPose,
                                                                quaternion(1, 0, 0,
                                                                          degrees: 45))),
                    0, 1e-9,
                    "a pure device-X rotation from a held pose also produces no steering")

        // SPEC §5.2 H: the angle produced by the real mapping then goes through the existing
        // deadzone/full-lock/expo ramp.
        let deadzoneSample = RacingMapper.screenNormalDegrees(
            from: neutralPose, to: quaternion(0, 0, -1, degrees: 1)
        )
        expectEqual(RacingMapper.axis(fromAngle: deadzoneSample), 0,
                    "a 1 degree quaternion-level turn stays inside the steering deadzone")
        let fullLockSample = RacingMapper.screenNormalDegrees(
            from: neutralPose, to: quaternion(0, 0, -1, degrees: 32)
        )
        expectEqual(RacingMapper.axis(fromAngle: fullLockSample), 127,
                    "a 32 degree quaternion-level turn gives full-scale positive left-stick X")
        let beyondLockSample = RacingMapper.screenNormalDegrees(
            from: neutralPose, to: quaternion(0, 0, -1, degrees: 45)
        )
        expectEqual(RacingMapper.axis(fromAngle: beyondLockSample), 127,
                    "a rotation beyond full lock clamps to full scale")
        let ccwLockSample = RacingMapper.screenNormalDegrees(
            from: neutralPose, to: quaternion(0, 0, 1, degrees: 32)
        )
        expectEqual(RacingMapper.axis(fromAngle: ccwLockSample), -127,
                    "a 32 degree counterclockwise turn gives full-scale negative left-stick X")

        // MARK: RECENTER clears LX and preserves every other held field (SPEC §5.2 H/E/J/L)

        // This exercises the production operation `RacingSourceState.recenterSteering()`, the
        // one `GyroAimController.recenter()` calls, so the "clear steering, keep everything
        // else" rule is not duplicated in the harness.
        var recentered = RacingSourceState()
        recentered.setButton(.a, pressed: true)
        recentered.setButton(.b, pressed: true)
        recentered.setButton(.x, pressed: true)
        recentered.setTrigger(.brake, pressed: true)
        recentered.setTrigger(.gas, pressed: true)
        recentered.beginTouch(at: CGPoint(x: 40, y: 20))
        recentered.moveTouch(to: CGPoint(x: 140, y: 20))
        recentered.gamepad.lx = RacingMapper.axis(fromAngle: fullLockSample)
        expectEqual(recentered.gamepad.lx, 127,
                    "a full-lock turn holds LX at full scale before RECENTER")
        recentered.recenterSteering()
        expectEqual(recentered.gamepad.lx, 0,
                    "RECENTER clears a steering deflection that was already transmitted")
        expectEqual(recentered.gamepad.rx, 127, "RECENTER keeps the held floating drag")
        expectEqual(recentered.gamepad.lt, 255, "RECENTER keeps the held brake pedal")
        expectEqual(recentered.gamepad.rt, 255, "RECENTER keeps the held gas pedal")
        let heldButtonsAfterRecenter: GamepadButtons = [.a, .b, .x]
        expect(recentered.gamepad.buttons == heldButtonsAfterRecenter,
               "RECENTER keeps every held ability button")
        expect(recentered.touchOrigin != nil, "RECENTER keeps the floating drag origin")
        expect(recentered.heldButtons == heldButtonsAfterRecenter,
               "RECENTER keeps all three ability bits")
        expectEqual(
            Array(recentered.gamepad.data),
            [0x07, 0x00, 0x00, 0x7F, 0x00, 0xFF, 0xFF, 0x00],
            "after RECENTER one report still carries the drag, both pedals and all buttons"
        )

        // MARK: BLE link loss and a fresh racing session (SPEC §5.2 L)

        // Everything the player can hold at once is held when the link drops.
        var session = RacingSourceState()
        session.setTrigger(.brake, pressed: true)
        session.setButton(.a, pressed: true)
        session.beginTouch(at: CGPoint(x: 40, y: 20))
        session.moveTouch(to: CGPoint(x: 140, y: 20))
        expectEqual(
            Array(session.gamepad.data),
            [0x01, 0x00, 0x00, 0x7F, 0x00, 0xFF, 0x00, 0x00],
            "a racing session can hold a pedal, an ability button and the floating drag at once"
        )

        // The BLE link drops (or the radio is reset): `KeyboardView` reacts to the published
        // `lowEnergy` connection/service state, so `GyroAimController.stop()` runs — it stops
        // the motion source and neutralizes the racing sources. With no active BLE recipient
        // `HIDPeripheral.sendGamepad` must neither send nor cache anything.
        var transport = FakeGamepadTransport()
        transport.sendGamepad(session.gamepad)
        expectEqual(transport.sentCount, 0, "no gamepad report is sent while no BLE recipient is active")
        expect(transport.pending.data == nil, "no gamepad state is queued for a disconnected host")
        expectEqual(
            Array(transport.cached),
            [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "a non-neutral state is never cached while there is no active BLE recipient"
        )
        session.neutralize()
        expectEqual(
            Array(session.gamepad.data),
            [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "BLE disconnect neutralizes every racing field: axes 0, triggers 0, all bits released"
        )

        // Reconnect: `configureGyro()` restarts the same motion pipeline and `start()` resets
        // the racing state, so a pre-disconnect held state cannot survive into a new session.
        session = RacingSourceState()
        expectEqual(session.gamepad, GamepadReport.zero, "a fresh racing session starts from one neutral state")
        transport.gamepadSubscribedCentrals = [UUID()]
        transport.sendGamepad(session.gamepad)
        expectEqual(transport.sentCount, 1, "the reconnected host receives the newest state")
        expectEqual(transport.cached, GamepadReport.zero.data,
                    "the reconnected host gets neutral, never the pre-disconnect held state")
        expect(transport.pending.data == GamepadReport.zero.data,
               "the newest state after reconnect is the neutral release, not the stale held one")

        // MARK: latest-state-wins backpressure (SPEC §5.2 E)

        var pending = GamepadPendingState()
        expect(pending.data == nil, "no gamepad state is held before the first send")
        let first = GamepadReport(buttons: [.a], lx: 100, rt: 255).data
        pending.replace(first)
        expect(pending.data == first, "a state produced while not ready is held pending")
        let second = GamepadReport(buttons: [.a, .b], lx: -64, rt: 0).data
        pending.replace(second)
        expect(pending.data == second, "a newer state replaces the pending one, it is never queued")
        expect(pending.take() == second, "exactly one newest state is re-sent on ready")
        expect(pending.data == nil, "the re-sent state is not held any more")
        expect(pending.take() == nil, "nothing is ever replayed after it has been drained")

        // MARK: a release replaces the stale held state (SPEC §5.2 E/J/L)

        // The player released what was held, so the neutral release payload is the newest
        // state: it must be the one that is re-sent, and it must not be replayed again.
        var released = GamepadPendingState()
        released.replace(GamepadReport(buttons: [.a], lx: 100, rt: 255).data)
        let releasePayload = GamepadReport.zero.data
        released.replace(releasePayload)
        expect(released.data == releasePayload,
               "a release replaces the stale pending state before anything is taken")
        expect(released.take() == releasePayload,
               "the release payload is the one state that is re-sent")
        expect(released.take() == nil, "a released state is never replayed")

        // MARK: readiness guard in the shared ready-to-update callback (SPEC §5.2 E)

        // `peripheralManagerIsReadyToUpdateSubscribers` drains the broadcast and the mouse
        // reports first; if either was rejected again the gamepad must not push a report
        // and must not consume its one latest-wins state.
        var backlog = GamepadPendingState()
        let newest = GamepadReport(buttons: [.b], lx: -64, lt: 255).data
        backlog.replace(newest)
        expect(backlog.take(ifReady: false) == nil,
               "the gamepad is not pushed after readiness was cleared by another report's drain")
        expect(backlog.data == newest,
               "the latest gamepad state is retained instead of being consumed and lost")
        expect(backlog.take(ifReady: true) == newest,
               "the retained state is re-sent once the stack is ready again")
        expect(backlog.data == nil, "and the re-sent state is not held any more")

        // MARK: gamepad unsubscribe with keyboard/mouse still subscribed (SPEC §5.2 L)

        // Review finding: unsubscribing from the gamepad does not disconnect the central,
        // because the same central is usually still subscribed to keyboard/mouse. A gyro
        // sample that still arrives afterwards must not send a non-neutral state, and it
        // must not repopulate the read-back cache with one.
        var detached = FakeGamepadTransport()
        detached.gamepadSubscribedCentrals = []            // gamepad characteristic unsubscribed
        detached.keyboardMouseOnlyCentrals = [UUID()]      // same central, keyboard/mouse only
        var stillHeld = RacingSourceState()
        stillHeld.setTrigger(.gas, pressed: true)
        stillHeld.setButton(.a, pressed: true)
        stillHeld.beginTouch(at: CGPoint(x: 40, y: 20))
        stillHeld.moveTouch(to: CGPoint(x: 140, y: 20))
        detached.sendGamepad(stillHeld.gamepad)
        expectEqual(detached.sentCount, 0,
                    "a central that only subscribes to keyboard/mouse is not a gamepad recipient")
        expect(detached.pending.data == nil,
               "no gamepad state is queued for a central that unsubscribed from the gamepad")
        expectEqual(
            Array(detached.cached),
            [0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
            "a non-neutral state is never cached when the gamepad characteristic is unsubscribed"
        )

        // MARK: the didSubscribe bootstrap uses the same latest-wins gamepad slot (SPEC §5.2 E/L)

        // Backpressure: the stack cannot accept a notification and a host subscribes to the
        // gamepad characteristic, so the cached bootstrap payload has to be held. It must be
        // held in the gamepad's own latest-wins slot and never in the shared `pendingBroadcast`
        // slot, otherwise a later button release/unsubscribe cannot clear it and
        // `drainPendingBroadcast()` would replay a stale non-neutral state.
        var bootstrap = FakeGamepadTransport()
        bootstrap.gamepadSubscribedCentrals = [UUID()]
        bootstrap.sendGamepad(GamepadReport(buttons: [.a], lx: 100, rt: 255))
        let heldState = bootstrap.cached
        bootstrap.didSubscribeGamepad(cached: heldState)
        expect(bootstrap.pendingBroadcast == nil,
               "a bootstrap gamepad state is never parked in the shared pendingBroadcast slot")
        expect(bootstrap.pending.data == heldState,
               "the bootstrap state is held in the single gamepad latest-wins slot")
        // The player releases everything and the link drops: the newest state is neutral, so
        // the only thing that can still be re-sent is that neutral release.
        bootstrap.sendGamepad(GamepadReport.zero)
        expect(bootstrap.pending.data == GamepadReport.zero.data,
               "a release after the bootstrap replaces the stale bootstrap state")
        expect(bootstrap.pending.take() == GamepadReport.zero.data,
               "the ready drain re-sends the newest neutral state only")
        expect(bootstrap.pending.data == nil, "and nothing is ever replayed a second time")
        // Non-gamepad report behavior is unchanged: a rejected generic send still lands in the
        // shared `pendingBroadcast` slot.
        var generic = FakeGamepadTransport()
        generic.updateValue(KeyboardReport.zero.data)
        expect(generic.pendingBroadcast == KeyboardReport.zero.data,
               "a rejected non-gamepad report still uses the shared pendingBroadcast slot")

        // MARK: nested RACING source and existing sources (SPEC §5.2 G)

        expectEqual(GameInputMode.touch.rawValue, "touch", "the persisted touch source still resolves")
        expectEqual(GameInputMode.gyro.rawValue, "gyro", "the persisted gyro source still resolves")
        expectEqual(GameInputMode.hybrid.rawValue, "hybrid", "the persisted hybrid source still resolves")
        expectEqual(GameInputMode.racing.rawValue, "racing", "RACING is a nested GAME input source")
        expectEqual(GameInputMode(rawValue: "trackpad"), nil, "no fourth top-level mode was added")
        expectEqual(GamepadButtons.a.rawValue, 1 << 0, "ability button 1 uses bit0")
        expectEqual(GamepadButtons.b.rawValue, 1 << 1, "ability button 2 uses bit1")
        expectEqual(GamepadButtons.x.rawValue, 1 << 2, "ability button 3 uses bit2")
        expectEqual(
            GamepadReport(buttons: [.a, .b, .x], lt: 200, rt: 255).data,
            Data([0x07, 0x00, 0x00, 0x00, 0x00, 200, 255, 0]),
            "three ability buttons and both pedals coexist in one report"
        )

        // MARK: report map is append-only (SPEC §5.2 C)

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
        expectEqual(legacyMap.count, 239, "the legacy map literal is the original 239 bytes")
        expectEqual(
            Array(HIDProfile.reportMapData.prefix(239)),
            legacyMap,
            "every existing report-map byte is unchanged (append-only)"
        )
        let gamepadBlock: [UInt8] = [
            0x05, 0x01, 0x09, 0x04, 0xA1, 0x01, 0x85, 0x07, 0x05, 0x09, 0x19, 0x01, 0x29, 0x06,
            0x75, 0x01, 0x95, 0x06, 0x15, 0x00, 0x25, 0x01, 0x81, 0x02, 0x75, 0x02, 0x95, 0x01,
            0x81, 0x03, 0x05, 0x01, 0x09, 0x30, 0x09, 0x31, 0x09, 0x33, 0x09, 0x34, 0x75, 0x08,
            0x95, 0x04, 0x15, 0x81, 0x25, 0x7F, 0x81, 0x02, 0x09, 0x32, 0x09, 0x35, 0x95, 0x02,
            0x15, 0x00, 0x26, 0xFF, 0x00, 0x81, 0x02,
            0x05, 0x09, 0x19, 0x07, 0x29, 0x0E, 0x75, 0x01, 0x95, 0x08, 0x15, 0x00, 0x25, 0x01,
            0x81, 0x02, 0xC0,
        ]
        expectEqual(
            Array(HIDProfile.reportMapData.suffix(80)),
            gamepadBlock,
            "the gamepad block is byte-exact (Game Pad, unchanged buttons/axes followed by eight gear buttons)"
        )
        expectEqual(HIDProfile.reportMapData.count, 239 + 80, "the report map is 319 bytes in total")

        // MARK: shared-characteristic subscription accounting
        let reportUUID = "2A4D"
        let bootKeyboardUUID = "2A22"
        let host = UUID()
        let otherHost = UUID()
        var subscriptions = HIDSubscriptionLedger<String>()
        subscriptions.subscribe(host, reportUUID, report: 2)
        subscriptions.subscribe(host, reportUUID, report: 7)
        subscriptions.subscribe(host, reportUUID, report: 7) // duplicate callback is idempotent
        subscriptions.subscribe(otherHost, reportUUID, report: 7)
        subscriptions.unsubscribe(host, reportUUID, report: 2)
        expectEqual(subscriptions.uuids(for: host), [reportUUID], "keyboard unsubscribe keeps shared-UUID gamepad")
        expect(subscriptions.contains(host, reportUUID, report: 7), "gamepad still has a recipient")
        expect(!subscriptions.contains(host, reportUUID, report: 2), "keyboard subscription was removed")
        subscriptions.subscribe(host, reportUUID, report: 2)
        subscriptions.unsubscribe(host, reportUUID, report: 7)
        expect(subscriptions.contains(host, reportUUID, report: 2), "gamepad unsubscribe keeps keyboard")
        expect(subscriptions.contains(otherHost, reportUUID, report: 7), "other host's subscriptions are untouched")
        subscriptions.subscribe(host, bootKeyboardUUID, report: nil)
        subscriptions.unsubscribe(host, reportUUID, report: 2)
        expectEqual(subscriptions.uuids(for: host), [bootKeyboardUUID], "boot keyboard has independent identity")
        subscriptions.unsubscribe(host, bootKeyboardUUID, report: nil)
        expect(subscriptions.uuids(for: host).isEmpty, "only last unsubscribe drops the host")

        // MARK: independent WF2 touch state, steering, recovery and neutralization (§5.3)
        let size = CGSize(width: 1000, height: 655)
        let wfLayout = WF2Layout(size: size, shifter: .paddles)
        let hLayout = WF2Layout(size: size, shifter: .hPattern)
        func center(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        expectEqual(wfLayout.region(at: center(wfLayout.brake)), .brake, "WF2 brake target is on the left")
        expectEqual(wfLayout.region(at: center(wfLayout.throttle)), .throttle, "WF2 throttle target is on the right")
        expectEqual(wfLayout.region(at: center(wfLayout.handbrake)), .handbrake, "WF2 has a separate handbrake target")
        expect(wfLayout.handbrake.maxY < wfLayout.throttle.minY, "WF2 keeps a gap between handbrake and throttle")
        expectEqual(wfLayout.region(at: center(wfLayout.leftTop)), .down, "Paddles has a left downshift")
        expectEqual(wfLayout.region(at: center(wfLayout.rightTop)), .up, "Paddles has a right upshift")
        expectEqual(wfLayout.region(at: center(wfLayout.leftStrip)), .clutch, "Paddles has clutch below downshift")
        expectEqual(hLayout.region(at: center(hLayout.leftTop)), .clutch, "H gate moves clutch to large left target")
        expectEqual(hLayout.region(at: center(hLayout.leftStrip)), nil, "H mode steering-limit strip sends no input")
        for gear in WF2Gear.allCases {
            expectEqual(hLayout.region(at: center(hLayout.gear(gear))), .gate, "detent belongs to gate owner")
            expectEqual(hLayout.detent(at: center(hLayout.gear(gear))), gear, "H gate: distinct \(gear.label) target")
        }
        expectEqual(wfLayout.region(at: center(wfLayout.recovery)), .recovery, "WF2 RESET is a separate target")
        expectEqual(wfLayout.region(at: center(wfLayout.recenter)), nil, "WF2 RECENTER is not a raw HID target")
        for size in [size, CGSize(width: 1194, height: 834), CGSize(width: 844, height: 390)] {
            for shifter in WF2Shifter.allCases {
                let layout = WF2Layout(size: size, shifter: shifter)
                let rear = layout.rearView
                expectEqual(layout.region(at: center(rear)), .rearView, "A has its own target in both layouts")
                expectEqual(layout.region(at: center(layout.handbrake)), .handbrake, "B stays on the handbrake")
                expect(CGRect(origin: .zero, size: size).contains(rear), "A is on screen")
                let existing = [layout.leftTop, layout.rightTop, layout.leftStrip, layout.handbrake,
                                layout.brake, layout.throttle, layout.recovery, layout.recenter]
                expect(existing.allSatisfy { !rear.intersects($0) }, "A does not overlap existing targets")
                let gap = CGPoint(x: (layout.handbrake.maxX + rear.minX) / 2, y: rear.midY)
                expectEqual(layout.region(at: gap), nil, "A and B have separate hit targets")
            }
        }
        expectEqual(wfLayout.pedalLevel(at: 500 * wfLayout.scaleY, for: .brake), 255, "above the pedal scale is clamped to 100%")
        expectEqual(wfLayout.pedalLevel(at: 549 * wfLayout.scaleY, for: .brake), 255, "pedal top is 100%")
        expectEqual(wfLayout.pedalLevel(at: 659.5 * wfLayout.scaleY, for: .brake), 128, "pedal midpoint is 50%")
        expectEqual(wfLayout.pedalLevel(at: 770 * wfLayout.scaleY, for: .brake), 0, "pedal bottom is 0%")
        expectEqual(wfLayout.pedalLevel(at: .greatestFiniteMagnitude, for: .brake), 0, "below the scale stays 0%")
        expectEqual(wfLayout.pedalLevel(at: .nan, for: .brake), 0, "invalid touch cannot assert a pedal")

        let reported = WF2Link(service: true, hosts: [host], gamepads: [host], keyboards: [host])
        expect(reported.canDrive(.analog) && reported.canDrive(.keyboard), "both routes may be available independently")
        let noGamepad = WF2Link(service: true, hosts: [host], gamepads: [], keyboards: [host])
        expect(!noGamepad.canDrive(.analog) && noGamepad.canDrive(.keyboard), "keyboard-only requires explicit fallback")
        let split = WF2Link(service: true, hosts: [host, otherHost], gamepads: [host], keyboards: [otherHost])
        expectEqual(split.recipients(for: .analog), [host], "Analog uses only joystick subscription")
        expectEqual(split.recipients(for: .keyboard), [otherHost], "Digital uses only keyboard subscription")
        let serviceDown = WF2Link(service: false, hosts: [host], gamepads: [host], keyboards: [host])
        expect(!serviceDown.canDrive(.analog) && !serviceDown.canDrive(.keyboard), "service loss gates both paths")
        let gamepadOnly = WF2Link(service: true, hosts: [host], gamepads: [host], keyboards: [])
        expect(gamepadOnly.canDrive(.analog), "gamepad-only is a valid Analog link")
        expectEqual(gamepadOnly.recipients(for: .analog), reported.recipients(for: .analog),
                    "keyboard joining or leaving doesn't restart Analog")
        expect(noGamepad.recipients(for: .analog) != reported.recipients(for: .analog),
               "gamepad leaving invalidates the Analog session")
        let replacement = WF2Link(service: true, hosts: [otherHost], gamepads: [otherHost], keyboards: [])
        expect(replacement.recipients(for: .analog) != reported.recipients(for: .analog),
               "gamepad replacement invalidates the Analog session")
        for region in [WF2Region.down, .up, .rearView, .gate] {
            expect(WF2Route.analog.accepts(region), "all Analog controls need no keyboard")
        }
        expect(WF2Route.keyboard.accepts(.down) && WF2Route.keyboard.accepts(.up) &&
               WF2Route.keyboard.accepts(.gate), "Digital still accepts both paddles and H gate")
        expect(!WF2Route.keyboard.accepts(.rearView), "Digital rejects rear-view button")
        func keys(_ input: WF2Input) -> [Keycode] {
            guard case let .keyboard(report) = input.output(for: .keyboard) else {
                expect(false, "Digital must never emit joystick reports")
                return []
            }
            return report.keys
        }

        // Use one full six-button chord to verify the wire bits and one batch end while axes stay live.
        var chord = WF2Input()
        let axes = UUID()
        _ = chord.begin(axes, in: .throttle, level: 173, now: 0)
        chord.updateSteering(quaternion(0, 0, 1, degrees: 0))
        chord.updateSteering(quaternion(0, 0, 1, degrees: -30))
        let mapping: [(WF2Region, UInt8)] = [(.handbrake, 1), (.recovery, 2), (.clutch, 4),
                                             (.rearView, 8), (.down, 16), (.up, 32)]
        var chordTouches: [UUID] = []
        var expectedBits: UInt8 = 0
        for (region, bit) in mapping {
            let id = UUID()
            let prior = chord.report
            let deadline = chord.begin(id, in: region, now: 0)
            if let deadline { chord.advanceRecovery(id, now: deadline) }
            expectedBits |= bit
            expectEqual(Array(chord.report.data), [expectedBits, 32, 0, 0, 0, 0, 173, 0],
                        "each WF2 control adds exactly its own bit and preserves axes")
            expectEqual(chord.output(for: .analog), .joystick(chord.report), "Analog buttons send no parallel keys")
            _ = chord.begin(id, in: .brake, level: 255, now: 1)
            expectEqual(chord.report.buttons.rawValue, prior.buttons.rawValue | bit, "same touch cannot press twice")
            chordTouches.append(id)
        }
        chord.move(chordTouches[3], to: .throttle, level: 255)
        expectEqual(chord.report, GamepadReport(buttons: GamepadButtons(rawValue: 0x3F), lx: 32, rt: 173),
                    "rear-view touch never becomes a pedal touch")
        chord.end(chordTouches)
        expectEqual(chord.report, GamepadReport(lx: 32, rt: 173), "simultaneous release clears all six bits, not axes")
        expect(!chord.holdingRecovery, "simultaneous cancellation clears RESET feedback")
        chord.end(chordTouches)
        expectEqual(chord.report, GamepadReport(lx: 32, rt: 173), "duplicate release leaves the report unchanged")
        expectEqual(chord.output(for: .analog), .joystick(chord.report), "no parallel release keys")
        var rearOnly = WF2Input()
        _ = rearOnly.begin(UUID(), in: .rearView, now: 0)
        expectEqual(rearOnly.output(for: .keyboard), .keyboard(.zero), "rear view cannot generate keyboard A")

        var wf2 = WF2Input()
        let wfBrake = UUID()
        let wfThrottle = UUID()
        let wfStrip = UUID()
        let wfClutch = UUID()
        let wfDown = UUID()
        let wfUp = UUID()
        _ = wf2.begin(wfBrake, in: .brake, level: 64, now: 0)
        _ = wf2.begin(wfThrottle, in: .throttle, level: 183, now: 0)
        _ = wf2.begin(wfClutch, in: .clutch, now: 0)
        _ = wf2.begin(wfDown, in: .down, now: 0)
        _ = wf2.begin(wfUp, in: .up, now: 0)
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .wf2ShiftDown, .wf2ShiftUp], lt: 64, rt: 183),
                    "pedals, clutch and both paddles coexist in the Analog report")
        expectEqual(wf2.output(for: .analog), .joystick(wf2.report), "Analog paddles never duplicate shifts via Q/E")
        expectEqual(keys(wf2), [.q, .e, .s, .w, .c], "fallback holds both pedals and clutch")
        wf2.move(wfBrake, to: .throttle, level: 63)
        wf2.move(wfThrottle, to: .handbrake, level: 255)
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .wf2ShiftDown, .wf2ShiftUp], lt: 63, rt: 255),
                    "moving across targets does not change touch ownership")
        expectEqual(keys(wf2), [.q, .e, .w, .c], "digital pedal threshold has no early press")
        _ = wf2.begin(wfStrip, in: .handbrake, now: 0)
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .a, .wf2ShiftDown, .wf2ShiftUp], lt: 63, rt: 255),
                    "independent handbrake overlays pedals and paddles")
        wf2.end([wfThrottle, wfDown])
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .a, .wf2ShiftUp], lt: 63),
                    "throttle and downshift release together without clearing other controls")
        expectEqual(keys(wf2), [.e, .space, .c], "only Digital keeps an E hold")
        wf2.end(wfUp)
        wf2.move(wfStrip, to: .throttle, level: 200)
        expect(wf2.report.rt == 0 && wf2.report.buttons.contains(.a), "handbrake never asserts throttle")
        _ = wf2.begin(UUID(), in: .brake, level: 170, now: 0)
        expectEqual(wf2.report.lt, 170, "multiple owners use maximum pressure")
        wf2.end(wfBrake)
        expectEqual(wf2.report.lt, 170, "one owner's release preserves another owner")

        var gate = WF2Input()
        let gateBrake = UUID(), gateThrottle = UUID(), detent = UUID(), secondFinger = UUID()
        _ = gate.begin(gateBrake, in: .brake, level: 101, now: 0)
        _ = gate.begin(gateThrottle, in: .throttle, level: 203, now: 0)
        func at(_ gear: WF2Gear) -> CGPoint { center(hLayout.gear(gear)) }
        func tap(_ gear: WF2Gear, in input: inout WF2Input) {
            input.beginGate(detent, at: at(gear), layout: hLayout)
            input.endGate(detent, at: at(gear))
        }
        let gearbox: [(WF2Gear, UInt8, Keycode)] = [
            (.first, 0x01, .digit1), (.second, 0x02, .digit2), (.third, 0x04, .digit3),
            (.fourth, 0x08, .digit4), (.fifth, 0x10, .digit5), (.sixth, 0x20, .digit6),
            (.reverse, 0x40, .v), (.neutral, 0x80, .n)
        ]
        let unshifted = gate.report
        gate.beginGate(detent, at: at(.first), layout: wfLayout)
        gate.endGate(detent, at: at(.first))
        expectEqual(gate.report, unshifted, "Paddles layout cannot acquire the H gate")
        for (gear, bit, key) in gearbox {
            let prior = gate.report
            gate.beginGate(detent, at: at(gear), layout: hLayout)
            expectEqual(gate.gearCandidate, gear, "on-touch preview marks \(gear.label)")
            expectEqual(gate.report, prior, "touch down does not change the latched gear")
            gate.endGate(detent, at: at(gear))
            gate.end(detent)
            expectEqual(Array(gate.report.data), [0, 0, 0, 0, 0, 101, 203, bit],
                        "gear \(gear.label) latches exactly one independent bit through lift")
            expectEqual(gate.gearCandidate, nil, "lift clears preview only")
            expectEqual(gate.output(for: .analog), .joystick(gate.report), "no Analog keyboard gear duplicate")
            expectEqual(keys(gate).first, key, "explicit fallback maps the same detent to its key")
        }
        let railY = hLayout.gateRail.midY
        func rail(_ gear: WF2Gear) -> CGPoint { CGPoint(x: at(gear).x, y: railY) }
        tap(.first, in: &gate)
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.beginGate(secondFinger, at: at(.reverse), layout: hLayout)
        gate.endGate(secondFinger, at: at(.reverse))
        expectEqual(gate.gear, .first, "second gate finger cannot select reverse")
        gate.moveGate(detent, to: rail(.first))
        gate.moveGate(detent, to: rail(.third))
        gate.moveGate(detent, to: at(.third))
        expectEqual(gate.gearCandidate, .third, "center traversal previews only")
        expectEqual(gate.gear, .first, "intermediate detent never reaches HID")
        gate.moveGate(detent, to: rail(.third))
        gate.moveGate(detent, to: rail(.sixth))
        gate.move(gateThrottle, to: .gate, level: 255)
        gate.end(gateBrake)
        gate.endGate(detent, at: at(.sixth))
        expectEqual(gate.report, GamepadReport(rt: 255, wf2Gear: .sixth),
                    "only final detent commits with independent pedal move and release")
        gate.beginGate(detent, at: at(.sixth), layout: hLayout)
        gate.endGate(detent, at: at(.reverse))
        expectEqual(gate.gear, .sixth, "sideways slip into R cannot select reverse")
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.moveGate(detent, to: rail(.first))
        gate.moveGate(detent, to: at(.sixth))
        gate.endGate(detent, at: at(.reverse))
        expectEqual(gate.gear, .sixth, "a rail visit elsewhere does not arm sideways entry into R")
        gate.beginGate(detent, at: at(.sixth), layout: hLayout)
        gate.moveGate(detent, to: rail(.sixth))
        gate.moveGate(detent, to: rail(.reverse))
        gate.endGate(detent, at: at(.reverse))
        expectEqual(gate.gear, .reverse, "a deliberate swipe down the reverse lane commits R")
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.endGate(detent, at: at(.second))
        expectEqual(gate.gear, .second, "a fast crossing between coalesced points still traverses the rail")
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.endGate(detent, at: at(.fifth))
        expectEqual(gate.gear, .second, "same-row swipe without the rail cannot shift")
        gate.beginGate(detent, at: at(.third), layout: hLayout)
        gate.end([detent, gateThrottle])
        gate.endGate(detent, at: at(.third))
        expectEqual(gate.report, GamepadReport(wf2Gear: .second), "cancellation preserves latch and releases pedals")
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.endGate(detent, at: rail(.first))
        expectEqual(gate.gear, .second, "lifting on an empty rail does not shift")
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        gate.moveGate(detent, to: center(hLayout.throttle))
        gate.moveGate(detent, to: rail(.first))
        gate.endGate(detent, at: at(.second))
        expectEqual(gate.gear, .second, "leaving and re-entering gate cannot commit another detent")
        let gateReset = UUID()
        gate.beginGate(detent, at: at(.reverse), layout: hLayout)
        _ = gate.begin(gateReset, in: .recovery, now: 0)
        gate.advanceRecovery(gateReset, now: 1)
        expectEqual(gate.report, GamepadReport(buttons: [.wf2Reset]), "RESET fires while clearing the latched gear")
        gate.endGate(detent, at: at(.reverse))
        gate.end(gateReset)
        expectEqual(gate.report, .zero, "RESET invalidates a gate lift from before the reset")
        tap(.neutral, in: &gate)
        gate.beginGate(detent, at: at(.first), layout: hLayout)
        var pendingGear = GamepadPendingState()
        pendingGear.replace(gate.report.data)
        gate.neutralize()
        pendingGear.replace(gate.report.data)
        gate.endGate(detent, at: at(.first))
        expectEqual(pendingGear.take(), GamepadReport.zero.data, "newest neutral replaces pending latched gear")
        expectEqual(gate.output(for: .analog), .joystick(.zero), "link/mode neutralization clears even explicit N")
        expectEqual(gate.output(for: .keyboard), .keyboard(.zero), "neutralized state cannot replay into fallback")
        tap(.fifth, in: &gate)
        expectEqual(gate.gear, .fifth, "a fresh post-neutralization touch is accepted")
        _ = gate.begin(gateBrake, in: .brake, level: 170, now: 1)
        _ = gate.begin(gateThrottle, in: .throttle, level: 210, now: 1)
        let gateClutch = UUID()
        _ = gate.begin(gateClutch, in: .clutch, now: 1)
        _ = gate.begin(gateReset, in: .recovery, now: 1)
        gate.advanceRecovery(gateReset, now: 1.699)
        expectEqual(gate.report, GamepadReport(buttons: [.wf2Clutch], lt: 170, rt: 210, wf2Gear: .fifth),
                    "pending reset preserves the gear, clutch and both pedal levels")
        gate.advanceRecovery(gateReset, now: 1.7)
        expectEqual(gate.report, GamepadReport(buttons: [.wf2Clutch, .wf2Reset], lt: 170, rt: 210),
                    "reset drops only gear, not independent holds")
        gate.end([gateBrake, gateThrottle, gateClutch, gateReset])
        expectEqual(gate.report, .zero, "batch release clears reset and independent holds")

        let zeroWF2 = quaternion(0, 0, 1, degrees: 0)
        for limit in WF2Input.limits {
            for sign in [-1.0, 1.0] {
                var steering = WF2Input()
                steering.setLimit(limit)
                steering.updateSteering(zeroWF2)
                steering.updateSteering(quaternion(0, 0, 1, degrees: -sign * Double(limit) / 2))
                expectClose(Double(steering.report.lx), sign * 63.5, 0.51, "±\(limit) gives half scale at half lock")
                steering.updateSteering(quaternion(0, 0, 1, degrees: -sign * Double(limit)))
                expectEqual(steering.report.lx, Int8(sign * 127), "±\(limit) reaches full signed lock")
                steering.updateSteering(quaternion(0, 0, 1, degrees: -sign * (Double(limit) + 5)))
                expectEqual(steering.report.lx, Int8(sign * 127), "lock stays saturated even across ±180°")
                steering.updateSteering(quaternion(0, 0, 1, degrees: -sign * Double(limit) / 2))
                expectClose(Double(steering.report.lx), sign * 63.5, 0.51, "steering returns from stop without sign flip")
            }
        }
        wf2.updateSteering(zeroWF2)
        let turnedWF2 = quaternion(0, 0, 1, degrees: -30)
        wf2.updateSteering(turnedWF2)
        expectClose(wf2.angle, 30, 1e-9, "wheel uses physical clockwise angle")
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .a], lx: 32, lt: 170), "steering preserves simultaneous holds")
        expectEqual(keys(wf2), [.d, .s, .space, .c], "digital steering holds D independently")
        wf2.recenter()
        wf2.updateSteering(turnedWF2)
        expectEqual(wf2.report, GamepadReport(buttons: [.x, .a], lt: 170), "RECENTER clears only LX")
        wf2.updateSteering(zeroWF2)
        expectEqual(wf2.report.lx, -32, "motion after RECENTER measures from the new pose")
        wf2.setLimit(90)
        expectEqual(wf2.report.lx, -42, "changing lock rescales the current steer")
        wf2.setLimit(42)
        expectEqual(wf2.limit, 90, "unsupported steering range was ignored")
        wf2.clearSteering()
        wf2.updateSteering(quaternion(1, 0, 0, degrees: 23))
        wf2.updateSteering(quaternion(1, 0, 0, degrees: 50))
        expectEqual(wf2.report.lx, 0, "WF2 discards pure rotation away from the screen normal")

        let wfReset = UUID()
        let otherReset = UUID()
        let wfDeadline = wf2.begin(wfReset, in: .recovery, now: 10)
        expectClose(wfDeadline ?? 0, 10.7, 1e-12, "WF2 reset deadline is 700 ms")
        expect(wf2.holdingRecovery, "RESET signals the hold immediately without asserting the button")
        expectEqual(wf2.begin(otherReset, in: .recovery, now: 10), nil, "only one RESET owner")
        wf2.advanceRecovery(wfReset, now: 10.699)
        expect(!wf2.report.buttons.contains(.b), "RESET cannot fire before 700 ms")
        wf2.advanceRecovery(wfReset, now: 10.7)
        expect(wf2.report.buttons.contains(.b), "RESET fires at the threshold")
        expect(keys(wf2).contains(.r), "digital RESET asserts R after the same hold")
        expectEqual(wf2.recoveryDeadline(for: wfReset), nil, "RESET does not fire twice within one hold")
        wf2.end(wfReset)
        wf2.advanceRecovery(otherReset, now: 11)
        expect(!wf2.report.buttons.contains(.b), "RESET release does not promote an ignored touch")
        _ = wf2.begin(wfReset, in: .recovery, now: 12)
        wf2.end(wfReset)
        wf2.advanceRecovery(wfReset, now: 13)
        expect(!wf2.report.buttons.contains(.b), "early release cancels RESET")
        _ = wf2.begin(wfReset, in: .recovery, now: 14)
        wf2.move(wfReset, to: nil)
        wf2.move(wfReset, to: .recovery)
        wf2.advanceRecovery(wfReset, now: 15)
        expect(!wf2.report.buttons.contains(.b), "leaving RESET cancels even after re-entry")

        _ = wf2.begin(wfReset, in: .recovery, now: 15)
        wf2.advanceRecovery(wfReset, now: 16)
        tap(.first, in: &wf2)
        _ = wf2.begin(wfThrottle, in: .throttle, level: 160, now: 16)
        wf2.updateSteering(multiply(quaternion(1, 0, 0, degrees: 50), turnedWF2))
        expectEqual(keys(wf2), [.digit1, .d, .s, .w, .space, .c],
                    "six-key rollover keeps gear and drive ahead of reset")
        wf2.neutralize()
        wf2.advanceRecovery(wfReset, now: 17)
        wf2.move(wfThrottle, to: .throttle, level: 255)
        expectEqual(wf2.report, .zero, "stale timers and touches cannot reassert input after release")
        expectEqual(wf2.output(for: .keyboard), .keyboard(.zero), "lifecycle also clears keys and detent")
        expectEqual(wf2.limit, 90, "lifecycle does not overwrite the selected limit")
        _ = wf2.begin(UUID(), in: .throttle, level: 255, now: 17)
        wf2.updateSteering(turnedWF2)
        expectEqual(wf2.report, GamepadReport(rt: 255), "fresh input works with a fresh steering baseline")

        // WF2 Analog: the first left finger owns Y+, and the right pedal stays independent.
        let pad = WF2Layout(size: CGSize(width: 1200, height: 834), shifter: .paddles, analog: true)
        let h = WF2Layout(size: pad.size, shifter: .hPattern, analog: true)
        func clutchPoint(_ percent: CGFloat, _ layout: WF2Layout = pad) -> CGPoint {
            CGPoint(x: layout.clutch.midX, y: layout.pedalMark(percent, for: .clutch))
        }
        func lanePoint(_ layout: WF2Layout = pad, dy: CGFloat = 0) -> CGPoint {
            CGPoint(x: layout.shiftLane.midX, y: layout.pedalMark(1, for: .clutch) + dy * layout.scaleY)
        }
        let c0 = clutchPoint(0), cMid = clutchPoint(0.5), cFull = clutchPoint(1)
        let cEdge = CGPoint(x: cFull.x, y: cFull.y + 0.1)
        func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        let clutchID = UUID(), gasID = UUID(), brakeID = UUID(), another = UUID(), shift = UUID()
        for screen in [pad.size, CGSize(width: 1180, height: 820), CGSize(width: 1024, height: 680)] {
            for shifter in WF2Shifter.allCases {
                let layout = WF2Layout(size: screen, shifter: shifter, analog: true)
                let pedals: [(WF2Region, CGRect, CGFloat)] = [
                    (.clutch, layout.clutch, 96), (.brake, layout.brake, 160), (.throttle, layout.throttle, 224)
                ]
                expect(layout.clutch.maxX < layout.brake.minX && layout.brake.maxX < screen.width * 0.3
                       && layout.throttle.minX > screen.width * 0.79, "clutch/brake at left grip, throttle at right grip")
                expect(layout.shiftLane.maxX < layout.clutch.minX && layout.gatePanel.maxY < layout.brake.minY,
                       "gate and shift lane do not overlap pedal targets")
                expect(layout.gatePanel.intersection(layout.clutch).isNull, "H selection is separate from the clutch pad")
                expectEqual(layout.region(at: lanePoint(layout), shifterOpen: true), nil, "only an owned clutch finger can arm the lane")
                for (region, frame, travel) in pedals {
                    let zero = layout.pedalMark(0, for: region), full = layout.pedalMark(1, for: region)
                    expectClose(zero / layout.scaleY, 650, 1e-9, "all analog scales share an inset baseline")
                    expectClose((zero - full) / layout.scaleY, travel, 1e-9, "each analog axis has its own travel")
                    expect(screen.height - zero > 100 * layout.scaleY, "0% is away from bottom edge")
                    expectEqual(layout.region(at: CGPoint(x: frame.midX, y: zero), shifterOpen: true), region, "0% is hittable")
                    expectEqual(layout.region(at: CGPoint(x: frame.midX, y: full), shifterOpen: true), region, "100% is hittable")
                    expectEqual(layout.pedalLevel(at: zero, for: region), 0, "visible zero is no pedal")
                    expectEqual(layout.pedalLevel(at: full, for: region), 255, "visible full is full pedal")
                    expect(layout.pedalLevel(at: full + 0.01, for: region) < 255, "full cannot round up below the top tick")
                    expectEqual(layout.pedalLevel(at: (full + zero) / 2, for: region), region == .clutch ? 127 : 64,
                                "clutch is linear; the other axes retain the square curve")
                    expectEqual(layout.pedalLevel(at: layout.pedalMark(0.25, for: region), for: region),
                                region == .clutch ? 63 : 64, "each displayed quarter tick maps to its own curve")
                }
            }
        }
        expectEqual(h.region(at: middle(h.throttle), shifterOpen: true), .throttle, "opening H leaves right gas available")
        expectEqual(pad.region(at: middle(pad.shiftUp)), nil, "no sequential target before full clutch")
        expectEqual(pad.region(at: middle(pad.shiftUp), shifterOpen: true), .up, "sequential target opens at full")
        expectEqual(h.region(at: middle(h.gear(.second)), shifterOpen: true), .gate, "compact H gate is on the left")

        var pedalOwners = WF2Input()
        for (id, region, frame) in [(brakeID, WF2Region.brake, pad.brake), (gasID, .throttle, pad.throttle)] {
            let atZero = CGPoint(x: frame.midX, y: pad.pedalMark(0, for: region))
            guard let owner = pad.region(at: atZero) else {
                expect(false, "pedal baseline must acquire its owner")
                continue
            }
            _ = pedalOwners.begin(id, in: owner, level: pad.pedalLevel(at: atZero.y, for: owner), now: 0)
        }
        let crossing = middle(pad.throttle)
        pedalOwners.move(brakeID, to: pad.region(at: crossing), level: pad.pedalLevel(at: crossing.y, for: .brake))
        expectEqual(pedalOwners.report, GamepadReport(lt: pad.pedalLevel(at: crossing.y, for: .brake)),
                    "brake owner crosses the gas pad using only the brake scale")
        let aboveGas = middle(pad.analogHandbrake)
        pedalOwners.move(gasID, to: pad.region(at: aboveGas), level: pad.pedalLevel(at: aboveGas.y, for: .throttle))
        expectEqual(pedalOwners.report, GamepadReport(lt: pad.pedalLevel(at: crossing.y, for: .brake), rt: 255),
                    "throttle owner clamps at full, never acquires the handbrake")
        pedalOwners.end(brakeID)
        expectEqual(pedalOwners.report, GamepadReport(rt: 255), "releasing brake preserves the independently held gas")

        var analog = WF2Input()
        analog.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        analog.beginClutch(another, at: c0, layout: pad, pitchSign: 1)
        analog.moveClutch(another, to: cFull, now: 1)
        _ = analog.begin(gasID, in: .throttle, level: 189, now: 1)
        _ = analog.begin(brakeID, in: .brake, level: 81, now: 1)
        expectEqual(analog.report.ly, 0, "touch-down and competing touch cannot depress clutch")
        analog.moveClutch(clutchID, to: cMid, now: 1)
        expectEqual(analog.clutchLevel, 127, "vertical midpoint gives intermediate input")
        expectEqual(Array(analog.report.data), [0, 0, 63, 0, 0, 81, 189, 0], "Y+, brake and throttle transmit simultaneously without a digital clutch")
        analog.beginAnalogShift(shift, at: middle(pad.shiftUp), layout: pad)
        analog.finishAnalogTouches([shift], lifts: [shift: middle(pad.shiftUp)], now: 1)
        expectEqual(analog.report.buttons, [], "touch on a closed shifter cannot shift")
        analog.moveClutch(clutchID, to: cEdge, now: 1)
        expect(!analog.shifterOpen && analog.report.ly < 127, "just before detent does not reach full")
        analog.moveClutch(clutchID, to: cFull, now: 1)
        expect(analog.shifterOpen && analog.report.ly == 127, "max and immediate shifter open coincide")
        analog.moveClutch(clutchID, to: lanePoint(), now: 1)
        analog.moveClutch(clutchID, to: middle(pad.shiftDown), now: 1)
        expectEqual(analog.report.buttons, [], "one-finger paddle preview does not shift")
        analog.moveClutch(clutchID, to: middle(pad.shiftUp), now: 1)
        analog.finishAnalogTouches([clutchID], lifts: [clutchID: middle(pad.shiftUp)], now: 2)
        expectEqual(analog.report.buttons, [.wf2ShiftUp], "only the lift's sequential direction fires")
        expectEqual(analog.report.ly, 127, "clutch stays full during the shift pulse")
        analog.advanceTiming(now: 2.1)
        expect(analog.report.buttons.contains(.wf2ShiftUp), "pulse persists before its deadline")
        analog.advanceTiming(now: 2.121)
        analog.advanceTiming(now: 2.196)
        expect(analog.report.ly > 0 && analog.report.ly < 127 && analog.report.buttons.isEmpty,
               "pulse clears before smooth clutch return finishes")
        analog.advanceTiming(now: 2.30)
        expectEqual(analog.report, GamepadReport(lt: 81, rt: 189), "clutch return releases only Y+")

        var analogGate = WF2Input()
        analogGate.beginClutch(clutchID, at: c0, layout: h, pitchSign: 1)
        analogGate.moveClutch(clutchID, to: cFull, now: 1)
        let third = middle(h.gear(.third)), fourth = middle(h.gear(.fourth))
        let rail = CGPoint(x: third.x, y: h.gateRail.midY)
        let reverse = middle(h.gear(.reverse))
        analogGate.moveClutch(clutchID, to: rail, now: 1)
        analogGate.moveClutch(clutchID, to: third, now: 1)
        expectEqual(analogGate.gearCandidate, nil, "an upward clutch swipe without lateral entry cannot select a gear")
        analogGate.moveClutch(clutchID, to: cFull, now: 1)
        analogGate.moveClutch(clutchID, to: lanePoint(h), now: 1)
        analogGate.moveClutch(clutchID, to: rail, now: 1)
        analogGate.moveClutch(clutchID, to: third, now: 1)
        expectEqual(analogGate.gearCandidate, .third, "one finger previews a compact H detent")
        analogGate.moveClutch(clutchID, to: fourth, now: 1)
        expectEqual(analogGate.gear, nil, "no crossed H detent is emitted")
        analogGate.finishAnalogTouches([clutchID], lifts: [clutchID: fourth], now: 3)
        expectEqual(analogGate.report.wf2Gear, .fourth, "only landing gear latches")
        expectEqual(analogGate.report.ly, 127, "gear is transmitted before clutch return")
        analogGate.advanceTiming(now: 3.2)
        expectEqual(analogGate.report, GamepadReport(wf2Gear: .fourth), "gear remains latched after release")
        analogGate.beginClutch(clutchID, at: c0, layout: h, pitchSign: 1)
        analogGate.moveClutch(clutchID, to: cFull, now: 1)
        analogGate.moveClutch(clutchID, to: lanePoint(h), now: 1)
        analogGate.moveClutch(clutchID, to: reverse, now: 1)
        analogGate.finishAnalogTouches([clutchID], lifts: [clutchID: reverse], now: 4)
        expectEqual(analogGate.gear, .fourth, "entering reverse from outside is not a deliberate reverse tap")
        analogGate.advanceTiming(now: 4.2)
        analogGate.beginClutch(clutchID, at: c0, layout: h, pitchSign: 1)
        analogGate.moveClutch(clutchID, to: cFull, now: 1)
        analogGate.beginAnalogShift(shift, at: reverse, layout: h)
        analogGate.finishAnalogTouches([shift, clutchID], lifts: [shift: reverse, clutchID: cFull], now: 5)
        expectEqual(analogGate.gear, .reverse, "deliberate second-finger reverse tap commits before simultaneous clutch lift")
        analogGate.advanceTiming(now: 5.2)
        analogGate.beginClutch(clutchID, at: c0, layout: h, pitchSign: 1)
        analogGate.moveClutch(clutchID, to: cFull, now: 1)
        analogGate.beginAnalogShift(shift, at: third, layout: h)
        analogGate.finishAnalogTouches([clutchID, shift], lifts: [:], now: 6)
        expectEqual(analogGate.report, GamepadReport(wf2Gear: .reverse), "touch cancellation drops the axis immediately without overwriting a latched gear")

        var pitched = WF2Input()
        let pose = quaternion(0, 0, 1, degrees: 55)
        func tilt(_ degrees: Double) -> RacingQuaternion { multiply(pose, quaternion(0, 1, 0, degrees: degrees)) }
        pitched.updateSteering(pose)
        pitched.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        pitched.moveClutch(clutchID, to: cFull, now: 1)
        pitched.updateClutchPitch(pose, now: 7)
        expect(pitched.pitchReady, "pitch is centered relative to the current pose")
        let pureSteering = multiply(pose, quaternion(0, 0, 1, degrees: 88))
        pitched.updateSteering(pureSteering)
        pitched.updateClutchPitch(pureSteering, now: 7)
        expectEqual(pitched.pitchDegrees, 0, "pure steering does not affect pitch indicator")
        expectEqual(pitched.report.buttons, [], "pure steering cannot shift")
        pitched.updateClutchPitch(tilt(11), now: 7)
        expectEqual(pitched.report.buttons, [], "pitch below threshold does not shift")
        pitched.updateClutchPitch(multiply(tilt(14), quaternion(0, 0, 1, degrees: 65)), now: 7)
        expectEqual(pitched.report.buttons, [.wf2ShiftUp], "pitch triggers even with concurrent steering twist")
        pitched.advanceTiming(now: 7.2)
        pitched.updateClutchPitch(tilt(0), now: 7.2)
        pitched.updateClutchPitch(tilt(-15), now: 7.2)
        expectEqual(pitched.report.buttons, [], "center crossing and opposite tilt cannot duplicate a consumed shift")
        pitched.finishAnalogTouches([clutchID], lifts: [:], now: 7.3)
        expectEqual(pitched.report.ly, 0, "pitch-cycle cancel has no release tail")
        pitched.beginClutch(clutchID, at: c0, layout: pad, pitchSign: -1)
        pitched.moveClutch(clutchID, to: cFull, now: 1)
        pitched.updateClutchPitch(pureSteering, now: 8)
        pitched.updateClutchPitch(multiply(pureSteering, quaternion(0, 1, 0, degrees: 15)), now: 8)
        expectEqual(pitched.report.buttons, [.wf2ShiftDown], "other landscape orientation reverses the device axis")
        pitched.neutralize()
        pitched.advanceTiming(now: 9)
        expectEqual(pitched.report, .zero, "lifecycle drops pitch pulses and stale timers")

        for turn in [-180.0, -65.0, 65.0, 180.0] {
            let steered = multiply(pose, quaternion(0, 0, 1, degrees: turn))
            for tiltDegrees in [-14, 14] {
                let scenario = "steer \(turn)° then tilt \(tiltDegrees)° about the current device Y"
                var input = WF2Input()
                input.updateSteering(pose)
                input.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
                input.moveClutch(clutchID, to: cFull, now: 10)
                input.updateClutchPitch(pose, now: 10)
                input.updateSteering(steered)
                input.updateClutchPitch(steered, now: 10.01)
                expectEqual(input.pitchDegrees, 0, "pure steering leaves pitch at zero: \(scenario)")
                expect(input.pitchReady, "pure steering leaves pitch armed: \(scenario)")
                expectEqual(input.report.buttons, [], "pure steering does not shift: \(scenario)")

                let tilted = multiply(steered, quaternion(0, 1, 0, degrees: Double(tiltDegrees)))
                input.updateSteering(tilted)
                input.updateClutchPitch(tilted, now: 10.02)
                expectEqual(input.pitchDegrees, tiltDegrees, scenario)
                expectEqual(input.report.buttons, tiltDegrees > 0 ? [.wf2ShiftUp] : [.wf2ShiftDown],
                            "correct shift direction: \(scenario)")
            }

            var rolled = WF2Input()
            rolled.updateSteering(pose)
            rolled.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
            rolled.moveClutch(clutchID, to: cFull, now: 11)
            rolled.updateClutchPitch(pose, now: 11)
            rolled.updateSteering(steered)
            rolled.updateClutchPitch(steered, now: 11.01)
            for roll in [-30.0, 30.0] {
                let rolledPose = multiply(steered, quaternion(1, 0, 0, degrees: roll))
                rolled.updateSteering(rolledPose)
                rolled.updateClutchPitch(rolledPose, now: 11.02)
                expectEqual(rolled.pitchDegrees, 0, "pure roll \(roll)° after steering \(turn)° leaves pitch at zero")
                expectEqual(rolled.report.buttons, [], "pure roll \(roll)° after steering \(turn)° does not shift")
            }
        }

        // Replay intermediate touch samples, not just the final paddle coordinate.
        for screen in [pad.size, CGSize(width: 1180, height: 820)] {
            let layout = WF2Layout(size: screen, shifter: .paddles, analog: true)
            let zero = clutchPoint(0, layout), full = clutchPoint(1, layout)
            for (target, region, button) in [
                (layout.shiftDown, WF2Region.down, GamepadButtons.wf2ShiftDown),
                (layout.shiftUp, .up, .wf2ShiftUp),
            ] {
                for startX in [layout.shiftLane.minX + 4 * layout.scaleX, layout.shiftLane.midX,
                               layout.shiftLane.maxX - 8 * layout.scaleX] {
                    var stroke = WF2Input()
                    stroke.beginClutch(clutchID, at: zero, layout: layout, pitchSign: 1)
                    stroke.moveClutch(clutchID, to: full, now: 10)
                    let start = CGPoint(x: startX, y: full.y)
                    for step in 1...30 {
                        let x = full.x + (start.x - full.x) * CGFloat(step) / 30
                        stroke.moveClutch(clutchID, to: CGPoint(x: x, y: full.y), now: 10)
                    }
                    expect(stroke.shiftLaneActive, "continuous leftward entry arms the lane")
                    let end = middle(target)
                    // At step 24 from the strip center toward X, this is about (51, 530).
                    var pulses: [GamepadButtons] = []
                    for step in 1...183 {
                        let t = CGFloat(step) / 183
                        let p = CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)
                        stroke.moveClutch(clutchID, to: p, now: 10 + Double(step) * 0.001)
                        if !stroke.report.buttons.isEmpty { pulses.append(stroke.report.buttons) }
                        stroke.advanceTiming(now: 10 + Double(step) * 0.001)
                    }
                    expect(pulses.isEmpty, "continuous reach to \(region) never fires before lift")
                    expectEqual(stroke.report, GamepadReport(ly: 127), "continuous reach to \(region) keeps clutch full")
                    expectEqual(stroke.paddleCandidate, region, "continuous reach previews only the destination")
                    stroke.finishAnalogTouches([clutchID], lifts: [clutchID: end], now: 10.2)
                    expectEqual(stroke.report, GamepadReport(buttons: [button], ly: 127), "lift sends only \(region)")
                }
            }
        }

        // The exact same down swipe only shifts after a distinct, full-clutch lateral entry.
        for screen in [pad.size, CGSize(width: 1180, height: 820)] {
            let layout = WF2Layout(size: screen, shifter: .paddles, analog: true)
            let zero = clutchPoint(0, layout), full = clutchPoint(1, layout), mid = clutchPoint(0.5, layout)
            for (dy, button) in [(-24.0, GamepadButtons.wf2ShiftUp), (24.0, .wf2ShiftDown)] {
                var swipe = WF2Input()
                let deadzone = lanePoint(layout, dy: dy < 0 ? -23 : 23)
                let trigger = lanePoint(layout, dy: dy < 0 ? -24.01 : 24.01)
                swipe.beginClutch(clutchID, at: zero, layout: layout, pitchSign: 1)
                swipe.moveClutch(clutchID, to: full, now: 10)
                for step in 1...24 {
                    let y = full.y + (trigger.y - full.y) * CGFloat(step) / 24
                    swipe.moveClutch(clutchID, to: CGPoint(x: full.x, y: y), now: 10)
                }
                expectEqual(swipe.report.buttons, [], "same vertical motion on the clutch cannot shift")
                expectEqual(swipe.shifterOpen, dy < 0, "down closes the shifter; up clamps at full")
                swipe.moveClutch(clutchID, to: full, now: 10)
                swipe.moveClutch(clutchID, to: lanePoint(layout), now: 10)
                expect(swipe.shiftLaneActive && swipe.report.buttons.isEmpty, "lateral entry arms without sending a command")
                for step in 1...23 {
                    let y = full.y + (deadzone.y - full.y) * CGFloat(step) / 23
                    let jitter = (step.isMultiple(of: 2) ? -1.5 : 1.5) * layout.scaleX
                    swipe.moveClutch(clutchID, to: CGPoint(x: deadzone.x + jitter, y: y), now: 10)
                }
                expectEqual(swipe.report.buttons, [], "lane stroke must clear its deadzone")
                swipe.moveClutch(clutchID, to: trigger, now: 10)
                expectEqual(swipe.report.buttons, [button], "stroke in lane sends the intended direction without lift")
                expectEqual(swipe.report.ly, 127, "lane stroke holds full clutch")
                swipe.moveClutch(clutchID, to: mid, now: 10.05)
                expectEqual(swipe.report.ly, 63, "back to pedal and down gives manual release even during the pulse")
                swipe.moveClutch(clutchID, to: full, now: 10.08)
                swipe.advanceTiming(now: 10.13)
                swipe.moveClutch(clutchID, to: lanePoint(layout), now: 10.14)
                swipe.moveClutch(clutchID, to: trigger, now: 10.14)
                expectEqual(swipe.report.buttons, [], "partial return cannot rearm a shift")
                swipe.moveClutch(clutchID, to: zero, now: 10.16)
                expectEqual(swipe.report.ly, 0, "same owner returns to zero before lifting")
                expect(!swipe.shifterOpen && !swipe.needsTiming, "manual zero closes shifter without a release timer")
                swipe.moveClutch(clutchID, to: full, now: 10.17)
                swipe.moveClutch(clutchID, to: lanePoint(layout), now: 10.18)
                swipe.moveClutch(clutchID, to: trigger, now: 10.18)
                expectEqual(swipe.report.buttons, [button], "fresh full engagement shifts on the same touch")
                swipe.finishAnalogTouches([clutchID], lifts: [clutchID: trigger], now: 10.19)
                swipe.advanceTiming(now: 10.31)
                swipe.advanceTiming(now: 10.47)
                expectEqual(swipe.report, .zero, "lift after a swipe preserves the pulse and lift fallback")
            }
        }

        var manual = WF2Input()
        manual.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        var seenY = Set<Int8>()
        for hundredth in 0...1000 {
            manual.moveClutch(clutchID, to: clutchPoint(CGFloat(hundredth) / 1000), now: 11)
            seenY.insert(manual.report.ly)
        }
        expectEqual(seenY, Set((0...127).map(Int8.init)), "full pedal travel reaches every positive Y value")
        manual.moveClutch(clutchID, to: lanePoint(dy: 24), now: 11)
        expect(!manual.shiftLaneActive && manual.report.buttons.isEmpty && manual.report.ly < 127,
               "a diagonal fall into the lane cannot arm or shift")
        manual.moveClutch(clutchID, to: lanePoint(dy: -24), now: 11)
        manual.moveClutch(clutchID, to: lanePoint(dy: 24), now: 11)
        expect(!manual.shiftLaneActive && manual.report.buttons.isEmpty, "vertical path within the lane has no lateral full entry")
        manual.moveClutch(clutchID, to: cFull, now: 11)
        manual.moveClutch(clutchID, to: lanePoint(), now: 11)
        manual.moveClutch(clutchID, to: CGPoint(x: lanePoint().x + 5, y: cFull.y + 12), now: 11)
        manual.moveClutch(clutchID, to: lanePoint(dy: 30), now: 11)
        expectEqual(manual.report.buttons, [], "a rightward turn inside the lane permanently disarms the live swipe")
        manual.moveClutch(clutchID, to: cMid, now: 11)
        manual.moveClutch(clutchID, to: cFull, now: 11)
        manual.moveClutch(clutchID, to: lanePoint(), now: 11)
        manual.moveClutch(clutchID, to: CGPoint(x: pad.shiftLane.maxX + 2, y: cFull.y + 12), now: 11)
        manual.moveClutch(clutchID, to: lanePoint(dy: 30), now: 11)
        expectEqual(manual.report.buttons, [], "exiting and re-entering the swipe lane cannot turn into a shift")
        manual.moveClutch(clutchID, to: cMid, now: 11)
        expectEqual(manual.report.ly, 63, "downward travel is analog even when no shift happened")
        manual.moveClutch(clutchID, to: clutchPoint(0.15), now: 111)
        expect(manual.report.ly > 0 && manual.report.ly < 63, "manual release follows position, not elapsed time")
        manual.moveClutch(clutchID, to: c0, now: 111)
        expectEqual(manual.report, .zero, "unshifted return rests at zero without lift or a shift pulse")
        manual.moveClutch(clutchID, to: cFull, now: 111)
        manual.moveClutch(clutchID, to: lanePoint(), now: 111)
        manual.finishAnalogTouches([clutchID], lifts: [clutchID: lanePoint(dy: 24)], now: 111)
        expectEqual(manual.report.buttons, [], "a final lift coordinate alone does not trigger a live stroke")

        var separatePaddle = WF2Input()
        separatePaddle.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        separatePaddle.moveClutch(clutchID, to: cFull, now: 12)
        separatePaddle.beginAnalogShift(shift, at: middle(pad.shiftDown), layout: pad)
        separatePaddle.moveClutch(clutchID, to: lanePoint(), now: 12)
        separatePaddle.moveClutch(clutchID, to: lanePoint(dy: -24), now: 12)
        separatePaddle.finishAnalogTouches([shift], lifts: [shift: middle(pad.shiftDown)], now: 12)
        expectEqual(separatePaddle.report.buttons, [.wf2ShiftDown], "separate paddle owner wins over the clutch stroke")
        separatePaddle.moveClutch(clutchID, to: cMid, now: 12.05)
        separatePaddle.advanceTiming(now: 12.13)
        expectEqual(separatePaddle.report, GamepadReport(ly: 63), "separate paddle lift leaves manual clutch ownership intact")

        var manualGate = WF2Input()
        manualGate.beginClutch(clutchID, at: c0, layout: h, pitchSign: 1)
        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        manualGate.moveClutch(clutchID, to: cMid, now: 13)
        expectEqual(manualGate.report, GamepadReport(ly: 63), "H clutch returns even without a selection")
        manualGate.moveClutch(clutchID, to: c0, now: 13)
        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        for point in [lanePoint(h), rail, third, fourth, CGPoint(x: fourth.x, y: h.gatePanel.maxY + 20), cFull] {
            manualGate.moveClutch(clutchID, to: point, now: 13)
            expectEqual(manualGate.report, GamepadReport(ly: 127), "preview and departure do not emit an intermediate gear")
        }
        manualGate.moveClutch(clutchID, to: cMid, now: 13)
        expectEqual(manualGate.report, GamepadReport(ly: 63, wf2Gear: .fourth), "deliberate vertical return commits only the chosen gear")
        manualGate.moveClutch(clutchID, to: c0, now: 13)
        expectEqual(manualGate.report, GamepadReport(wf2Gear: .fourth), "H clutch reaches zero without lift and retains the selection")
        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        for point in [lanePoint(h), rail, fourth, reverse, CGPoint(x: reverse.x, y: h.gatePanel.maxY + 12), cMid, c0] {
            manualGate.moveClutch(clutchID, to: point, now: 13)
            expectEqual(manualGate.gear, .fourth, "H return after crossing into invalid reverse cannot send a gear")
        }
        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        let reverseRail = CGPoint(x: reverse.x, y: rail.y)
        let emptyRail = CGPoint(x: reverse.x - 40, y: rail.y)
        expectEqual(h.detent(at: emptyRail), nil, "rail discard fixture must not be the neutral detent")
        for point in [lanePoint(h), reverseRail, reverse, emptyRail, cMid, c0] {
            manualGate.moveClutch(clutchID, to: point, now: 13)
            expectEqual(manualGate.gear, .fourth, "return via the rail discards a previously valid reverse preview")
        }
        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        for point in [lanePoint(h), reverseRail, reverse, CGPoint(x: reverse.x, y: h.gatePanel.maxY + 12), cMid, c0] {
            manualGate.moveClutch(clutchID, to: point, now: 13)
        }
        expectEqual(manualGate.report, GamepadReport(wf2Gear: .reverse), "a deliberate reverse lane selection can commit on manual return")

        manualGate.moveClutch(clutchID, to: cFull, now: 13)
        let belowGate = CGPoint(x: fourth.x, y: h.gatePanel.maxY + 12)
        for point in [lanePoint(h), rail, fourth, belowGate] { manualGate.moveClutch(clutchID, to: point, now: 13) }
        manualGate.finishAnalogTouches([clutchID], lifts: [clutchID: belowGate], now: 13)
        expectEqual(manualGate.gear, .reverse, "lift outside the gate is not a deliberate return to the pedal")

        var manualPitch = WF2Input()
        manualPitch.updateSteering(pose)
        manualPitch.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        manualPitch.moveClutch(clutchID, to: cFull, now: 14)
        manualPitch.updateClutchPitch(pose, now: 14)
        manualPitch.updateClutchPitch(tilt(15), now: 14)
        manualPitch.updateSteering(pureSteering)
        _ = manualPitch.begin(gasID, in: .throttle, level: 233, now: 14)
        manualPitch.moveClutch(clutchID, to: cMid, now: 14.05)
        expectEqual(manualPitch.report, GamepadReport(buttons: [.wf2ShiftUp], lx: -93, ly: 63, rt: 233),
                    "manual return works after pitch without disturbing steering or throttle")
        manualPitch.moveClutch(clutchID, to: c0, now: 14.06)
        manualPitch.advanceTiming(now: 14.13)
        expectEqual(manualPitch.report, GamepadReport(lx: -93, rt: 233), "pitch pulse expires at manual zero without a release tail")
        manualPitch.moveClutch(clutchID, to: cFull, now: 14.14)
        manualPitch.recenter()
        manualPitch.updateClutchPitch(pureSteering, now: 14.15)
        expect(manualPitch.pitchReady && manualPitch.pitchDegrees == 0 && manualPitch.report.lx == 0,
               "re-engagement and recenter reset the relative pitch at the latest pose")

        // Values here are fixture data only, not production thresholds.
        var pino = [UInt8](repeating: 0, count: 1218)
        func put(_ value: Int32, at offset: Int) {
            let word = UInt32(bitPattern: value)
            for i in 0..<4 { pino[offset + i] = UInt8(truncatingIfNeeded: word >> (8 * i)) }
        }
        put(1869769584, at: 0)
        put(4200, at: 435)
        put(8400, at: 439)
        put(7000, at: 443)
        let expectedRPM = WF2RPM(rpm: 4200, limiter: 8400, redline: 7000)
        expectEqual(WF2RPM.decode(pino), expectedRPM, "Pino Main parses documented little-endian fields")
        expectEqual(WF2RPM.decode(pino)?.fraction, 0.5, "tach scales against packet limiter")
        expectEqual(WF2RPM.decode(pino)?.redlineFraction, 7000.0 / 8400, "redline is from packet")
        expectEqual(WF2RPM.decode(Array(pino.dropLast())), nil, "truncated datagram rejected")
        expectEqual(WF2RPM.decode(pino + [0]), nil, "oversized datagram rejected")
        var stream = WF2Telemetry()
        stream.receive(pino, now: 1)
        expectEqual(stream.rpm(at: 1.999), expectedRPM, "fresh packet displays RPM")
        expectEqual(stream.rpm(at: 2), nil, "stale packet clears RPM at one second")
        pino[4] = 1
        expectEqual(WF2RPM.decode(pino), nil, "non-Main packet rejected")
        pino[4] = 0
        pino[0] ^= 0xff
        stream.receive(pino, now: 3)
        expectEqual(stream.rpm(at: 3), nil, "bad signature clears a previous value")
        pino[0] ^= 0xff
        put(-1, at: 435)
        expectEqual(WF2RPM.decode(pino), nil, "signed negative RPM rejected")
        put(0, at: 435)
        put(0, at: 439)
        expectEqual(WF2RPM.decode(pino)?.rpm, 0, "engine off zero is valid")
        expectEqual(WF2RPM.decode(pino)?.fraction, nil, "missing limiter does not invent a scale")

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
