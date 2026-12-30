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
        func clutchPoint(_ percent: CGFloat, _ layout: WF2Layout = pad) -> CGPoint {
            CGPoint(x: layout.clutch.midX, y: layout.pedalMark(percent, for: .clutch))
        }
        let c0 = clutchPoint(0), cMid = clutchPoint(0.5), cFull = clutchPoint(1)
        let cEdge = CGPoint(x: cFull.x, y: cFull.y + 0.1)
        func middle(_ rect: CGRect) -> CGPoint { CGPoint(x: rect.midX, y: rect.midY) }
        let clutchID = UUID(), gasID = UUID(), brakeID = UUID(), another = UUID(), shift = UUID()
        for screen in [pad.size, CGSize(width: 1180, height: 820), CGSize(width: 1024, height: 680)] {
            for shifter in WF2Shifter.allCases {
                let layout = WF2Layout(size: screen, shifter: shifter, analog: true)
                let pedals: [(WF2Region, CGRect, CGFloat, CGFloat, CGFloat)] = [
                    (.clutch, layout.clutch, 72, 96, 96), (.brake, layout.brake, 178, 96, 160),
                    (.throttle, layout.throttle, 1110, 140, 224)
                ]
                expectEqual(layout.gatePanel, layout.rect(900, 412, 226, 168), "right selector dimensions")
                expectEqual(layout.analogHandbrake, layout.rect(1126, 412, 58, 168), "vertical handbrake touches selector edge")
                expectEqual(layout.region(at: middle(layout.analogHandbrake)), .handbrake, "B is a separate region")
                expectEqual(layout.region(at: layout.point(CGPoint(x: 36, y: 495))), nil, "there is no left shift strip")
                expectEqual(layout.region(at: layout.point(layout.sequentialCenter)),
                            shifter == .paddles ? .sequential : .gate, "right selector is always targetable")
                expectEqual(layout.sequentialCenter, CGPoint(x: 1039, y: 495), "sequential design center")
                expectClose(layout.gateRail.midY / layout.scaleY, 495, 1e-9, "rail shares the sequential centerline")
                expectClose(layout.gateRail.minX / layout.scaleX, 962, 1e-9, "rail starts at the 1/2 column")
                expectClose(layout.gateRail.maxX / layout.scaleX, 1100, 1e-9, "rail ends at the N/R column")
                for (gear, x, y): (WF2Gear, CGFloat, CGFloat) in [
                    (.first, 962, 442), (.second, 962, 540), (.third, 1008, 442), (.fourth, 1008, 540),
                    (.fifth, 1054, 442), (.sixth, 1054, 540), (.neutral, 1100, 442), (.reverse, 1100, 540)
                ] {
                    let point = layout.designPoint(middle(layout.gear(gear)))
                    expectClose(point.x, x, 1e-9, "gear center column")
                    expectClose(point.y, y, 1e-9, "gear center row")
                    expectEqual(layout.detent(at: layout.point(CGPoint(x: x, y: y))), gear, "gear hit agrees with artwork")
                    let detent = layout.gear(gear)
                    expect(layout.gatePanel.contains(CGPoint(x: detent.minX, y: detent.minY))
                            && layout.gatePanel.contains(CGPoint(x: detent.maxX, y: detent.maxY)),
                           "the entire detent fits in the selector")
                }
                let reverse = layout.gear(.reverse)
                let bEdge = CGPoint(x: layout.analogHandbrake.minX, y: reverse.midY)
                expectClose((bEdge.x - reverse.maxX) / layout.scaleX, 12, 1e-9, "R has clearance from B")
                expectEqual(layout.detent(at: bEdge), nil, "B edge cannot hit the reverse detent")
                expectEqual(layout.region(at: bEdge), .handbrake, "B owns its edge beside R")
                for (region, frame, x, width, travel) in pedals {
                    let zero = layout.pedalMark(0, for: region), full = layout.pedalMark(1, for: region)
                    expectClose(frame.midX / layout.scaleX, x, 1e-9, "pedal center")
                    expectClose(frame.width / layout.scaleX, width, 1e-9, "pedal width")
                    expectClose(frame.maxY / layout.scaleY, 400, 1e-9, "card does not extend below y=400")
                    expect(!frame.intersects(layout.gatePanel) && !frame.intersects(layout.analogHandbrake),
                           "pedals are clear of right selector and B")
                    expectClose(zero / layout.scaleY, 374, 1e-9, "all analog scales share an inset baseline")
                    expectClose((zero - full) / layout.scaleY, travel, 1e-9, "each analog axis has its own travel")
                    expectEqual(layout.region(at: CGPoint(x: frame.midX, y: zero)), region, "0% is hittable")
                    expectEqual(layout.region(at: CGPoint(x: frame.midX, y: full)), region, "100% is hittable")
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
        let handbrakePoint = middle(pad.analogHandbrake)
        pedalOwners.move(gasID, to: pad.region(at: handbrakePoint), level: pad.pedalLevel(at: handbrakePoint.y, for: .throttle))
        expectEqual(pedalOwners.report, GamepadReport(lt: pad.pedalLevel(at: crossing.y, for: .brake)), "crossing to the handbrake releases the pedal without holding B")
        let aboveGas = CGPoint(x: handbrakePoint.x, y: 120)
        pedalOwners.move(gasID, to: pad.region(at: aboveGas), level: pad.pedalLevel(at: aboveGas.y, for: .throttle))
        expectEqual(pedalOwners.report, GamepadReport(lt: pad.pedalLevel(at: crossing.y, for: .brake), rt: 255),
                    "throttle owner clamps at full, never acquires the handbrake")
        pedalOwners.end(brakeID)
        expectEqual(pedalOwners.report, GamepadReport(rt: 255), "releasing brake preserves the independently held gas")

        var analog = WF2Input()
        analog.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        analog.beginClutch(another, at: c0, layout: pad, pitchSign: 1)
        analog.moveClutch(another, to: cFull)
        _ = analog.begin(gasID, in: .throttle, level: 189, now: 1)
        _ = analog.begin(brakeID, in: .brake, level: 81, now: 1)
        expectEqual(analog.report.ly, 0, "touch-down and competing touch cannot depress clutch")
        analog.moveClutch(clutchID, to: cMid)
        expectEqual(analog.clutchLevel, 127, "vertical midpoint gives intermediate input")
        expectEqual(Array(analog.report.data), [0, 0, 63, 0, 0, 81, 189, 0], "Y+, brake and throttle transmit simultaneously without a digital clutch")
        analog.moveClutch(clutchID, to: cEdge)
        expect(!analog.clutchFull && analog.report.ly < 127, "just before detent does not reach full")
        analog.moveClutch(clutchID, to: cFull)
        expect(analog.clutchFull && analog.report.ly == 127, "the top tick reaches the full clutch")
        analog.moveClutch(clutchID, to: CGPoint(x: pad.analogHandbrake.midX, y: cMid.y))
        expectEqual(analog.report, GamepadReport(ly: 63, lt: 81, rt: 189),
                    "clutch follows vertical position off-card without acquiring B")
        analog.finishAnalogTouches([clutchID], lifts: [clutchID: cMid], now: 2)
        analog.advanceTiming(now: 2.075)
        expect(analog.report.ly > 0 && analog.report.ly < 63, "clutch release ramps smoothly")
        analog.advanceTiming(now: 2.151)
        expectEqual(analog.report, GamepadReport(lt: 81, rt: 189), "clutch return releases only Y+")
        for shifter in WF2Shifter.allCases {
            let layout = WF2Layout(size: pad.size, shifter: shifter, analog: true)
            var retouch = WF2Input()
            retouch.beginClutch(clutchID, at: clutchPoint(1, layout), layout: layout, pitchSign: 1)
            retouch.finishAnalogTouches([clutchID], lifts: [clutchID: clutchPoint(1, layout)], now: 2)
            retouch.advanceTiming(now: 2.05)
            expect(retouch.needsTiming && retouch.report.ly > 63, "clutch is still releasing before re-touch")
            retouch.beginClutch(another, at: clutchPoint(0.5, layout), layout: layout, pitchSign: 1)
            expectEqual(retouch.report.ly, 63, "new clutch finger sets its level immediately during release")
            expect(!retouch.needsTiming, "new clutch finger cancels the old release ramp")
            retouch.moveClutch(clutchID, to: clutchPoint(0, layout))
            retouch.advanceTiming(now: 2.16)
            expectEqual(retouch.report.ly, 63, "stale finger and timer cannot overwrite the new clutch level")
            retouch.moveClutch(another, to: clutchPoint(1, layout))
            expect(retouch.clutchFull && retouch.report.ly == 127, "new finger owns the clutch after re-touch")
            retouch.finishAnalogTouches([another], lifts: [another: clutchPoint(1, layout)], now: 2.17)
            retouch.advanceTiming(now: 2.33)
            expectEqual(retouch.report, .zero, "the new finger can lift and complete its own release")
        }
        expectEqual(pad.pedalLevel(at: pad.pedalMark(0, for: .throttle) - 35, for: .throttle),
                    6, "long throttle stroke retains low-end resolution")

        for screen in [pad.size, CGSize(width: 1180, height: 820), CGSize(width: 1024, height: 680)] {
            let h = WF2Layout(size: screen, shifter: .hPattern, analog: true)
            let pickup = h.point(h.sequentialCenter)
            func at(_ gear: WF2Gear) -> CGPoint { middle(h.gear(gear)) }
            func rail(_ gear: WF2Gear) -> CGPoint { CGPoint(x: at(gear).x, y: h.gateRail.midY) }

            // All eight detents use the same rule, including explicit N (usage 14).
            for gear in WF2Gear.allCases {
                var input = WF2Input()
                input.beginAnalogShift(shift, at: pickup, layout: h)
                input.moveAnalogShift(shift, to: rail(gear), now: 3)
                expectClose(Double(input.hKnob?.x ?? 0), WF2Layout.analogDetentCenter(gear).x, 1e-9, "knob follows rail")
                expectEqual(input.hKnob?.y, 495, "knob is centered vertically on the rail")
                input.moveAnalogShift(shift, to: at(gear), now: 3)
                expectEqual(input.gearCandidate, gear, "valid path previews the destination")
                expectEqual(input.report, .zero, "preview alone sends no gear or clutch")
                let detentY = WF2Layout.analogDetentCenter(gear).y
                let beyond = CGPoint(x: at(gear).x, y: at(gear).y + (detentY > 495 ? 4 : -4) * h.scaleY)
                input.moveAnalogShift(shift, to: beyond, now: 3)
                expectEqual(input.hKnob?.y, detentY, "knob cannot travel beyond the drawn slot")
                expectEqual(input.gearCandidate, gear, "small overshoot within the detent remains valid")
                input.finishAnalogTouches([shift], lifts: [shift: at(gear)], now: 3)
                expectEqual(input.report.wf2Gear, gear, "lift latches only the destination")
                expectEqual(input.hKnob, WF2Layout.analogDetentCenter(gear), "latched knob parks in the detent")
                input.beginAnalogShift(shift, at: at(gear), layout: h)
                input.finishAnalogTouches([shift], lifts: [shift: at(gear)], now: 3)
                expectEqual(input.report.wf2Gear, gear, "pickup and release without movement retains the latched detent")
                input.beginAnalogShift(shift, at: at(gear), layout: h)
                input.moveAnalogShift(shift, to: rail(gear), now: 3)
                expectEqual(input.report, .zero, "leaving a latched detent releases its button immediately")
                input.finishAnalogTouches([shift], lifts: [:], now: 3)
                expectEqual(input.report, .zero, "cancel from the rail leaves neutral, including after explicit N")
                expectEqual(input.hKnob, nil, "cancel clears the knob gesture")
            }

            var input = WF2Input()
            input.beginAnalogShift(shift, at: at(.reverse), layout: h)
            input.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(input.report, .zero, "R cannot engage by tapping its label")
            input.beginAnalogShift(shift, at: pickup, layout: h)
            input.moveAnalogShift(shift, to: at(.reverse), now: 4)
            expectEqual(input.gearCandidate, nil, "diagonal shortcut cannot engage reverse")
            input.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(input.report, .zero, "invalid reverse lift stays neutral")

            let hand = UUID()
            let besideReverse = CGPoint(x: h.analogHandbrake.minX + h.scaleX, y: at(.reverse).y)
            var adjacent = WF2Input()
            guard let bRegion = h.region(at: besideReverse) else {
                expect(false, "the handbrake is hittable beside R")
                continue
            }
            _ = adjacent.begin(hand, in: bRegion, now: 4)
            adjacent.move(hand, to: h.region(at: at(.reverse)))
            expectEqual(adjacent.report, GamepadReport(buttons: [.wf2Handbrake]),
                        "a B-owned finger cannot acquire R by crossing into it")
            adjacent.beginAnalogShift(shift, at: pickup, layout: h)
            adjacent.moveAnalogShift(shift, to: rail(.reverse), now: 4)
            adjacent.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(adjacent.report, GamepadReport(buttons: [.wf2Handbrake], wf2Gear: .reverse),
                        "R can latch from its rail while independent B is held")
            adjacent.end(hand)
            expectEqual(adjacent.report, GamepadReport(wf2Gear: .reverse), "releasing B leaves R latched")

            var reverseLane = adjacent
            reverseLane.beginAnalogShift(shift, at: at(.reverse), layout: h)
            reverseLane.moveAnalogShift(shift, to: at(.sixth), now: 4)
            expectEqual(reverseLane.report, .zero, "leaving the reverse lane releases the latched R")
            reverseLane.moveAnalogShift(shift, to: at(.reverse), now: 4)
            expectEqual(reverseLane.gearCandidate, nil, "returning horizontally cannot preview R without a fresh rail")
            reverseLane.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(reverseLane.report, .zero, "1100→1054→1100 cannot re-latch R on lift")

            reverseLane.beginAnalogShift(shift, at: pickup, layout: h)
            reverseLane.moveAnalogShift(shift, to: rail(.reverse), now: 4)
            reverseLane.moveAnalogShift(shift, to: at(.reverse), now: 4)
            reverseLane.moveAnalogShift(shift, to: at(.sixth), now: 4)
            reverseLane.moveAnalogShift(shift, to: rail(.reverse), now: 4)
            reverseLane.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(reverseLane.report, GamepadReport(wf2Gear: .reverse), "a fresh rail approach restores R in the same gesture")

            let offsetPickup = CGPoint(x: at(.reverse).x + 18 * h.scaleX, y: at(.reverse).y)
            adjacent.beginAnalogShift(shift, at: offsetPickup, layout: h)
            adjacent.moveAnalogShift(shift, to: besideReverse, now: 4)
            expectEqual(adjacent.report, .zero, "a selector finger entering B releases R without pressing B")
            expectEqual(adjacent.gearCandidate, nil, "physical exit invalidates R even with a pickup offset")
            var reverseAtEdge = adjacent
            reverseAtEdge.finishAnalogTouches([shift], lifts: [shift: offsetPickup], now: 4)
            expectEqual(reverseAtEdge.report, .zero, "return from B to offset R requires a fresh rail")

            adjacent.finishAnalogTouches([shift], lifts: [shift: besideReverse], now: 4)
            expectEqual(adjacent.report, .zero, "lifting in B cannot re-latch R")
            adjacent.beginAnalogShift(shift, at: pickup, layout: h)
            adjacent.moveAnalogShift(shift, to: rail(.reverse), now: 4)
            adjacent.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            _ = adjacent.begin(hand, in: bRegion, now: 4)
            adjacent.beginAnalogShift(shift, at: at(.reverse), layout: h)
            expectEqual(adjacent.report, GamepadReport(buttons: [.wf2Handbrake], wf2Gear: .reverse),
                        "R and B are both held before exiting the deck")
            adjacent.neutralize()
            adjacent.moveAnalogShift(shift, to: besideReverse, now: 4)
            adjacent.finishAnalogTouches([shift, hand], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(adjacent.report, .zero, "deck exit clears R and B and stale touches cannot restore them")

            _ = input.begin(hand, in: .handbrake, now: 4)
            _ = input.begin(gasID, in: .throttle, level: 171, now: 4)
            input.beginClutch(clutchID, at: clutchPoint(0.5, h), layout: h, pitchSign: 1)
            input.beginAnalogShift(shift, at: pickup, layout: h)
            input.beginAnalogShift(another, at: pickup, layout: h)
            input.moveAnalogShift(another, to: at(.sixth), now: 4)
            expectEqual(input.gearCandidate, nil, "second finger cannot move the H knob")
            input.moveAnalogShift(shift, to: rail(.fourth), now: 4)
            input.moveAnalogShift(shift, to: at(.fourth), now: 4)
            input.finishAnalogTouches([shift], lifts: [shift: at(.fourth)], now: 4)
            expectEqual(input.report, GamepadReport(buttons: [.wf2Handbrake], ly: 63, rt: 171, wf2Gear: .fourth),
                        "gear, clutch, throttle and handbrake are independent")
            input.beginAnalogShift(shift, at: at(.fourth), layout: h)
            let leaving = h.point(CGPoint(x: 1008, y: 526))
            input.moveAnalogShift(shift, to: leaving, now: 4)
            expectEqual(input.report, GamepadReport(buttons: [.wf2Handbrake], ly: 63, rt: 171),
                        "leave the detent and release only the gear immediately")
            expectClose(Double(input.hKnob?.y ?? 0), 526, 1e-9, "knob follows the finger between detents")
            input.moveAnalogShift(shift, to: at(.reverse), now: 4)
            expectEqual(input.gearCandidate, nil, "lower slot cannot hop straight across to reverse")
            expectEqual(input.hKnob?.x, 1008, "the knob stays in its slot until the rail")
            input.finishAnalogTouches([shift], lifts: [shift: at(.reverse)], now: 4)
            expectEqual(input.report.wf2Gear, nil, "invalid lift after leaving a gear stays neutral")

            input.beginAnalogShift(shift, at: pickup, layout: h)
            input.moveAnalogShift(shift, to: rail(.fifth), now: 4)
            input.moveAnalogShift(shift, to: at(.fifth), now: 4)
            input.finishAnalogTouches([shift], lifts: [shift: at(.fifth)], now: 4)
            input.beginAnalogShift(shift, at: at(.fifth), layout: h)
            input.moveAnalogShift(shift, to: pickup, now: 4)
            input.finishAnalogTouches([shift, clutchID], lifts: [shift: pickup], now: 4)
            expectEqual(input.report, GamepadReport(buttons: [.wf2Handbrake], rt: 171),
                        "rail lift leaves neutral, and simultaneous clutch cancel releases only Y+")

            input.beginAnalogShift(shift, at: pickup, layout: h)
            input.moveAnalogShift(shift, to: rail(.fifth), now: 4)
            input.moveAnalogShift(shift, to: at(.fifth), now: 4)
            input.finishAnalogTouches([shift], lifts: [:], now: 4)
            expectEqual(input.report.wf2Gear, nil, "cancel never commits a preview")
            input.beginAnalogShift(shift, at: pickup, layout: h)
            input.moveAnalogShift(shift, to: rail(.fifth), now: 4)
            input.moveAnalogShift(shift, to: at(.fifth), now: 4)
            input.finishAnalogTouches([shift], lifts: [shift: h.point(CGPoint(x: 1054, y: 600))], now: 4)
            expectEqual(input.report.wf2Gear, nil, "lift beyond gate never latches")
        }

        var pitched = WF2Input()
        let pose = quaternion(0, 0, 1, degrees: 55)
        func tilt(_ degrees: Double) -> RacingQuaternion { multiply(pose, quaternion(0, 1, 0, degrees: degrees)) }
        pitched.updateSteering(pose)
        pitched.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        pitched.moveClutch(clutchID, to: cFull)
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
        pitched.moveClutch(clutchID, to: cFull)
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
                input.moveClutch(clutchID, to: cFull)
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
            rolled.moveClutch(clutchID, to: cFull)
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

        for screen in [pad.size, CGSize(width: 1180, height: 820)] {
            let layout = WF2Layout(size: screen, shifter: .paddles, analog: true)
            let center = layout.sequentialCenter
            func stroke(_ dy: CGFloat) -> CGPoint { layout.point(CGPoint(x: center.x, y: center.y + dy)) }
            for (direction, sign): (GamepadButtons, CGFloat) in [(.wf2ShiftUp, -1), (.wf2ShiftDown, 1)] {
                var input = WF2Input()
                input.beginAnalogShift(shift, at: stroke(0), layout: layout)
                input.moveAnalogShift(shift, to: stroke(19 * sign), now: 12)
                expectEqual(input.report, .zero, "shallow pull is silent")
                expectClose(input.sequentialTravel, 19 * sign, 1e-9, "sequential follows vertical travel")
                input.moveAnalogShift(shift, to: stroke(30 * sign), now: 12)
                expectEqual(input.report, GamepadReport(buttons: direction), "full pull fires with no clutch")
                input.beginClutch(clutchID, at: clutchPoint(0.5, layout), layout: layout, pitchSign: 1)
                expectEqual(input.report, GamepadReport(buttons: direction, ly: 63), "manual pulse does not block clutch acquire")
                input.finishAnalogTouches([clutchID], lifts: [:], now: 12)
                expectEqual(input.report, GamepadReport(buttons: direction), "clutch cancellation leaves the manual pulse alone")
                input.advanceTiming(now: 12.121)
                input.moveAnalogShift(shift, to: stroke(-30 * sign), now: 12.2)
                expectEqual(input.report, .zero, "one shift per pull even if dragged the opposite way")
                input.finishAnalogTouches([shift], lifts: [shift: stroke(-30 * sign)], now: 12.2)
                expectEqual(input.sequentialTravel, 0, "lever returns to center on lift")

                input.beginAnalogShift(shift, at: stroke(0), layout: layout)
                input.moveAnalogShift(shift, to: stroke(30 * sign), now: 13)
                input.finishAnalogTouches([shift], lifts: [shift: stroke(30 * sign)], now: 13)
                expectEqual(input.sequentialTravel, 0, "lever springs back during a live pulse")
                expectEqual(input.report, GamepadReport(buttons: direction), "spring return is silent; only shift is emitted")
                input.advanceTiming(now: 13.121)
                expectEqual(input.report, .zero, "pulse expires cleanly")

                input.beginAnalogShift(shift, at: stroke(0), layout: layout)
                input.finishAnalogTouches([shift], lifts: [shift: stroke(30 * sign)], now: 14)
                expectEqual(input.report, .zero, "lift alone is not a live pull")
            }
        }
        let leverCenter = pad.point(pad.sequentialCenter)
        let pullUp = pad.point(CGPoint(x: pad.sequentialCenter.x, y: pad.sequentialCenter.y - 30))
        let pullDown = pad.point(CGPoint(x: pad.sequentialCenter.x, y: pad.sequentialCenter.y + 30))
        func quickPulls(start: TimeInterval, liftSecond: Bool, toward secondPoint: CGPoint,
                        startingWith initial: WF2Input = WF2Input()) -> WF2Input {
            var input = initial
            input.beginAnalogShift(shift, at: leverCenter, layout: pad)
            input.moveAnalogShift(shift, to: pullUp, now: start)
            input.finishAnalogTouches([shift], lifts: [shift: pullUp], now: start + 0.03)
            input.beginAnalogShift(another, at: leverCenter, layout: pad)
            input.moveAnalogShift(another, to: secondPoint, now: start + 0.08)
            input.moveAnalogShift(another, to: secondPoint == pullUp ? pullDown : pullUp, now: start + 0.09)
            if liftSecond {
                input.finishAnalogTouches([another], lifts: [another: secondPoint], now: start + 0.10)
            }
            return input
        }
        for (secondPoint, direction): (CGPoint, GamepadButtons) in [(pullUp, .wf2ShiftUp), (pullDown, .wf2ShiftDown)] {
            var quick = quickPulls(start: 15, liftSecond: true, toward: secondPoint)
            quick.advanceTiming(now: 15.119)
            expectEqual(quick.report.buttons, [.wf2ShiftUp], "second pull does not truncate or merge with the first pulse")
            quick.advanceTiming(now: 15.121)
            expectEqual(quick.report.buttons, [], "rapid pulls have a distinct HID release frame")
            expect(quick.needsTiming, "timing stays active in the release frame between queued pulls")
            quick.advanceTiming(now: 15.133)
            expectEqual(quick.report.buttons, direction, "the independent pull at 80 ms delivers its own direction")
            quick.advanceTiming(now: 15.252)
            expectEqual(quick.report.buttons, direction, "queued pull receives its full 120 ms pulse")
            quick.advanceTiming(now: 15.254)
            expectEqual(quick.report.buttons, [], "the second pulse releases")
            quick.advanceTiming(now: 15.266)
            expect(!quick.needsTiming && quick.report == .zero, "dragging back during the same queued pull adds no pulse")
        }

        var canceled = quickPulls(start: 16, liftSecond: false, toward: pullDown)
        canceled.finishAnalogTouches([another], lifts: [:], now: 16.1)
        expectEqual(canceled.report.buttons, [.wf2ShiftUp], "canceling the queued owner leaves the first pulse")
        canceled.advanceTiming(now: 16.121)
        canceled.advanceTiming(now: 16.133)
        expect(!canceled.needsTiming && canceled.report == .zero, "a canceled pending pull never fires")

        var reset = WF2Input()
        let resetID = UUID()
        if let deadline = reset.begin(resetID, in: .recovery, now: 17.01) {
            reset = quickPulls(start: 17.6, liftSecond: true, toward: pullDown, startingWith: reset)
            reset.advanceRecovery(resetID, now: deadline)
            reset.advanceTiming(now: 17.8)
            expectEqual(reset.report.buttons, [.wf2Reset], "reset cancels active and pending pulses")
            expect(!reset.needsTiming, "reset leaves no timer work for manual pulses")
        } else {
            expect(false, "reset acquires its recovery target")
        }

        var exited = quickPulls(start: 18, liftSecond: true, toward: pullDown)
        exited.advanceTiming(now: 18.121)
        exited.neutralize()
        exited.advanceTiming(now: 18.133)
        expect(!exited.needsTiming && exited.report == .zero, "deck exit during the release frame drops the queued pull")

        var queuedBehindPitch = WF2Input()
        queuedBehindPitch.updateSteering(pose)
        queuedBehindPitch.beginClutch(clutchID, at: cFull, layout: pad, pitchSign: 1)
        queuedBehindPitch.updateClutchPitch(pose, now: 19)
        queuedBehindPitch.updateClutchPitch(tilt(15), now: 19)
        expectEqual(queuedBehindPitch.report.buttons, [.wf2ShiftUp], "pitch starts before the independent pull")
        queuedBehindPitch.beginAnalogShift(shift, at: leverCenter, layout: pad)
        queuedBehindPitch.moveAnalogShift(shift, to: pullDown, now: 19.08)
        queuedBehindPitch.finishAnalogTouches([shift], lifts: [shift: pullDown], now: 19.09)
        queuedBehindPitch.advanceTiming(now: 19.121)
        queuedBehindPitch.updateClutchPitch(tilt(-15), now: 19.125)
        expectEqual(queuedBehindPitch.report.buttons, [], "held pitch cannot fill the release frame")
        queuedBehindPitch.advanceTiming(now: 19.133)
        expectEqual(queuedBehindPitch.report.buttons, [.wf2ShiftDown], "a manual pull queued behind pitch still fires")
        queuedBehindPitch.advanceTiming(now: 19.254)
        queuedBehindPitch.updateClutchPitch(tilt(15), now: 19.26)
        expect(!queuedBehindPitch.needsTiming && queuedBehindPitch.report.buttons.isEmpty, "the consumed pitch engagement cannot duplicate either pulse")

        var pitchInGap = quickPulls(start: 20, liftSecond: true, toward: pullDown)
        pitchInGap.updateSteering(pose)
        pitchInGap.beginClutch(clutchID, at: cFull, layout: pad, pitchSign: 1)
        pitchInGap.updateClutchPitch(pose, now: 20.11)
        expect(pitchInGap.pitchReady && !pitchInGap.shiftConsumed, "pitch can be armed before the release frame")
        pitchInGap.advanceTiming(now: 20.121)
        pitchInGap.updateClutchPitch(tilt(15), now: 20.125)
        expect(pitchInGap.report.buttons.isEmpty && !pitchInGap.shiftConsumed, "even armed pitch cannot preempt a queued manual shift")
        pitchInGap.advanceTiming(now: 20.133)
        expectEqual(pitchInGap.report.buttons, [.wf2ShiftDown], "manual queue remains ahead of pitch")
        pitchInGap.advanceTiming(now: 20.254)
        pitchInGap.updateClutchPitch(pose, now: 20.26)
        pitchInGap.updateClutchPitch(tilt(15), now: 20.27)
        expectEqual(pitchInGap.report.buttons, [.wf2ShiftUp], "fresh pitch is available after the manual queue drains")
        pitchInGap.advanceTiming(now: 20.391)
        pitchInGap.updateClutchPitch(tilt(-15), now: 20.4)
        expect(pitchInGap.report.buttons.isEmpty && !pitchInGap.needsTiming, "fresh pitch still fires only once per engagement")

        var simultaneous = WF2Input()
        let stick = pad.point(pad.sequentialCenter)
        simultaneous.updateSteering(pose)
        simultaneous.beginClutch(clutchID, at: cFull, layout: pad, pitchSign: 1)
        simultaneous.updateClutchPitch(pose, now: 14)
        simultaneous.beginAnalogShift(shift, at: stick, layout: pad)
        simultaneous.updateSteering(tilt(15))
        simultaneous.updateClutchPitch(tilt(15), now: 14)
        expectEqual(simultaneous.report.buttons, [], "manual ownership suppresses a simultaneous pitch")
        simultaneous.moveAnalogShift(shift, to: CGPoint(x: stick.x, y: stick.y + 28), now: 14)
        expectEqual(simultaneous.report.buttons, [.wf2ShiftDown], "only the independent manual shift fires")
        simultaneous.finishAnalogTouches([shift], lifts: [:], now: 14)
        expectEqual(simultaneous.report, GamepadReport(ly: 127), "lever cancel clears its pulse but not the clutch")
        simultaneous.updateClutchPitch(tilt(15), now: 14)
        expect(simultaneous.pitchReady, "pitch can rearm around the current pose after a manual gesture")
        simultaneous.updateClutchPitch(tilt(30), now: 14)
        expectEqual(simultaneous.report.buttons, [.wf2ShiftUp], "alternative pitch remains available")

        var manualPitch = WF2Input()
        manualPitch.updateSteering(pose)
        manualPitch.beginClutch(clutchID, at: c0, layout: pad, pitchSign: 1)
        manualPitch.moveClutch(clutchID, to: cFull)
        manualPitch.updateClutchPitch(pose, now: 14)
        manualPitch.updateClutchPitch(tilt(15), now: 14)
        manualPitch.updateSteering(pureSteering)
        _ = manualPitch.begin(gasID, in: .throttle, level: 233, now: 14)
        manualPitch.moveClutch(clutchID, to: cMid)
        expectEqual(manualPitch.report, GamepadReport(buttons: [.wf2ShiftUp], lx: -93, ly: 63, rt: 233),
                    "manual return works after pitch without disturbing steering or throttle")
        manualPitch.moveClutch(clutchID, to: c0)
        manualPitch.advanceTiming(now: 14.13)
        expectEqual(manualPitch.report, GamepadReport(lx: -93, rt: 233), "pitch pulse expires at manual zero without a release tail")
        manualPitch.moveClutch(clutchID, to: cFull)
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
