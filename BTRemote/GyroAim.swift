import Foundation
import CoreGraphics
import SwiftUI
#if os(iOS)
    import CoreMotion
#endif

/// GAME input source (SPEC §5.1 A/I, §5.2 G, §5.3 B). Touch stays the default;
/// gyro, hybrid, racing and wheel are only reachable from the temporary GAME chrome.
/// Neither `racing` nor `wheel` adds a fourth top-level mode, and neither changes the
/// behaviour, labels, sensitivity defaults, persistence or unavailable-status handling
/// of `touch`, `gyro` or `hybrid`.
enum GameInputMode: String {
    case touch
    case gyro
    case hybrid
    case racing
    case wheel
}

/// SPEC §5.2 H/I: compile-time tuning defaults for the Screamer racing mode, scaled to
/// the 16-bit gamepad report upgraded by SPEC §5.3 A (`-32767...32767`).
enum RacingTuning {
    /// Degrees of rotation about the device screen-normal from the recentered baseline
    /// that still produce no steering (SPEC §5.2 H).
    static let gyroDeadzoneDegrees: Double = 2
    /// Degrees of that rotation from the baseline that produce full-scale stick
    /// deflection (SPEC §5.2 H).
    static let gyroFullLockDegrees: Double = 32
    /// Response curve exponent (SPEC §5.2 H: 1.3–1.5, start at 1.4).
    static let expo: Double = 1.4
    /// Points of drag from a touch's own origin that produce no right-stick movement.
    static let touchDeadzonePoints: CGFloat = 8
    /// Points of drag from a touch's origin that produce full-scale right-stick X.
    static let touchFullTravelPoints: CGFloat = 100
    /// Full-scale value of one signed 16-bit axis (`-32767...32767`, SPEC §5.3 A/B).
    static let fullScale: Double = Double(GamepadReport.axisMax)
}

/// SPEC §5.3 C: selectable steering lock half-angle presets (e.g. `deg135` = ±135°,
/// 270° lock-to-lock). Persisted in `AppSettings.wheelLockDegreesKey`.
enum WheelLockPreset: Int, CaseIterable, Sendable, Equatable {
    case deg90 = 90
    case deg135 = 135
    case deg180 = 180
    case deg270 = 270

    static let defaultPreset: WheelLockPreset = .deg135

    var degrees: Double { Double(rawValue) }
    var label: String { "±\(rawValue)°" }

    var next: WheelLockPreset {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .defaultPreset }
        return all[(idx + 1) % all.count]
    }

    init(storedDegrees: Int) {
        self = WheelLockPreset(rawValue: storedDegrees) ?? .defaultPreset
    }
}

/// SPEC §5.3 C: selectable steering response curve presets (`Linear 1.0` default for
/// sim-racing wheels, or `Expo 1.3`). Persisted in `AppSettings.wheelCurveKey`.
enum WheelCurvePreset: String, CaseIterable, Sendable, Equatable {
    case linear = "linear"
    case expo = "expo"

    static let defaultPreset: WheelCurvePreset = .linear

    var exponent: Double {
        switch self {
        case .linear: 1.0
        case .expo: 1.3
        }
    }

    var shortLabel: String {
        switch self {
        case .linear: "LIN"
        case .expo: "EXP"
        }
    }

    var toggled: WheelCurvePreset {
        self == .linear ? .expo : .linear
    }

    init(storedRawValue: String) {
        self = WheelCurvePreset(rawValue: storedRawValue) ?? .defaultPreset
    }
}

/// SPEC §5.3 C: compile-time constants for the rally steering wheel pipeline.
enum WheelTuning {
    /// Center deadzone in degrees around the recentered baseline.
    static let deadzoneDegrees: Double = 1.0
    /// Full-scale signed 16-bit steering axis magnitude (`-32767...32767`).
    static let fullScale: Double = Double(GamepadReport.axisMax)
    /// Full-scale unsigned 16-bit pedal / handbrake axis magnitude (`0...32767`).
    static let triggerFullScale: Double = Double(GamepadReport.triggerMax)
    /// `CMMotionManager.deviceMotionUpdateInterval` = 100 Hz (SPEC §5.3 C).
    static let motionUpdateInterval: TimeInterval = 1.0 / 100.0
}

/// SPEC §5.2 H / §5.3 C: one device attitude sample as a unit quaternion. Declared outside
/// the iOS guard and not `private` so the dependency-free Swift harness can construct
/// quaternion inputs without CoreMotion or UIKit.
struct RacingQuaternion: Sendable, Equatable {
    var w: Double
    var x: Double
    var y: Double
    var z: Double
}

/// SPEC §5.2 H/I: pure angle/distance -> signed 16-bit axis mapping for Screamer racing.
/// Deliberately free of UIKit, CoreMotion and CoreBluetooth so the mapping can be compiled
/// and tested by a dependency-free Swift harness (SPEC §5.2 N).
enum RacingMapper {
    /// SPEC §5.2 H: the signed rotation, in degrees, about the device screen-normal
    /// (the device's own Z axis) between the recentered `baseline` attitude and the
    /// `current` attitude — the motion of turning a steering wheel while facing the
    /// screen. Clockwise as the user faces the screen is positive.
    static func screenNormalDegrees(from baseline: RacingQuaternion,
                                    to current: RacingQuaternion) -> Double
    {
        // Shortest q/-q representation of the increment.
        var c = current
        if baseline.w * c.w + baseline.x * c.x
            + baseline.y * c.y + baseline.z * c.z < 0
        {
            c = RacingQuaternion(w: -c.w, x: -c.x, y: -c.y, z: -c.z)
        }
        // Incremental rotation from the baseline: q_baseline⁻¹ ⊗ q_current.
        let w = baseline.w * c.w + baseline.x * c.x
            + baseline.y * c.y + baseline.z * c.z
        let x = baseline.w * c.x - baseline.x * c.w
            - baseline.y * c.z + baseline.z * c.y
        let y = baseline.w * c.y - baseline.y * c.w
            + baseline.x * c.z - baseline.z * c.x
        let z = baseline.w * c.z - baseline.z * c.w
            - baseline.x * c.y + baseline.y * c.x
        let norm = sqrt(x * x + y * y + z * z)
        guard norm > 1e-9 else { return 0 }
        let radians = 2.0 * atan2(norm, w) / norm
        return -z * radians * 180.0 / Double.pi
    }

    /// Steering: signed 16-bit left-stick X from a screen-normal rotation angle in degrees
    /// measured from the recentered baseline.
    static func axis(fromAngle degrees: Double,
                     deadzone: Double = RacingTuning.gyroDeadzoneDegrees,
                     fullLock: Double = RacingTuning.gyroFullLockDegrees,
                     expo: Double = RacingTuning.expo) -> Int16
    {
        guard abs(degrees) > deadzone else { return 0 }
        let travel = max(fullLock - deadzone, 1)
        let fraction = min(1, max(0, (abs(degrees) - deadzone) / travel))
        let deflection = pow(fraction, expo) * RacingTuning.fullScale
        let value = (degrees > 0 ? deflection : -deflection).rounded()
        return Int16(max(-Double(GamepadReport.axisMax), min(Double(GamepadReport.axisMax), value)))
    }

    /// Floating touch: signed 16-bit right-stick X from the horizontal displacement of one
    /// touch, measured from that touch's own `touchesBegan` point.
    static func axis(fromDrag displacement: CGFloat,
                     deadzone: CGFloat = RacingTuning.touchDeadzonePoints,
                     fullTravel: CGFloat = RacingTuning.touchFullTravelPoints) -> Int16
    {
        guard abs(displacement) > deadzone else { return 0 }
        let travel = max(fullTravel - deadzone, 1)
        let fraction = min(1, max(0, (abs(displacement) - deadzone) / travel))
        let deflection = fraction * CGFloat(RacingTuning.fullScale)
        let value = (displacement > 0 ? deflection : -deflection).rounded()
        return Int16(max(-Double(GamepadReport.axisMax), min(Double(GamepadReport.axisMax), Double(value))))
    }
}

/// SPEC §5.3 C: pure swing-twist decomposition and phase-unwrapped steering axis mapping
/// for the rally steering wheel. Free of UIKit, CoreMotion and CoreBluetooth so the
/// dependency-free Swift 6 test suite exercises the exact production math.
enum WheelSteeringMapper {
    /// Extract the pure screen-normal (local Z) twist angle in `[-180°, 180°]` from
    /// `q_rel = baseline⁻¹ ⊗ current` using swing-twist decomposition (`q_twist = (w, 0, 0, z)`).
    ///
    /// Because `q_swing ⊗ q_twist` and `q_twist ⊗ q_swing` both scale `(w, z)` by the same
    /// positive swing factor `cos(swingAngle / 2)`, `2 * atan2(-z, w)` isolates exact Z-twist
    /// independent of wrist pitch/roll wobble, and normalizing `q_rel.w >= 0` makes `q` and `-q`
    /// produce identical results. Clockwise facing the screen is positive.
    ///
    /// Returns `nil` only at the degenerate 180° pure-swing singularity (`hypot(w, z) <= 1e-9`).
    static func swingTwistDegrees(from baseline: RacingQuaternion,
                                  to current: RacingQuaternion) -> Double?
    {
        // Relative rotation q_rel = baseline⁻¹ ⊗ current (only w and z are needed for Z-twist).
        var w = baseline.w * current.w + baseline.x * current.x
            + baseline.y * current.y + baseline.z * current.z
        var z = baseline.w * current.z - baseline.z * current.w
            - baseline.x * current.y + baseline.y * current.x
        // Shortest-arc normalization so q and -q are identical and rawDeg stays in [-180, 180].
        if w < 0 {
            w = -w
            z = -z
        }
        let twistNorm = hypot(w, z)
        guard twistNorm > 1e-9 else { return nil }
        if abs(z) <= 1e-12 { return 0 }
        // Right-hand rotation about +Z is CCW when facing the screen; negate Z so CW is positive.
        return 2.0 * atan2(-z, w) * 180.0 / Double.pi
    }

    /// Wrap an angular delta into `(-180°, 180°]` for phase unwrapping across the ±180° seam.
    static func wrapTo180(_ angle: Double) -> Double {
        var wrapped = angle.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped <= -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// Map a continuous (phase-unwrapped) steering angle in degrees to signed 16-bit `lx`
    /// (`-32767...32767`) with deadzone, configurable lock half-angle, and linear/expo curve.
    static func axis(fromAngle degrees: Double,
                     lockDegrees: Double = WheelLockPreset.defaultPreset.degrees,
                     deadzone: Double = WheelTuning.deadzoneDegrees,
                     curve: WheelCurvePreset = .defaultPreset) -> Int16
    {
        guard abs(degrees) > deadzone else { return 0 }
        let travel = max(lockDegrees - deadzone, 1.0)
        let fraction = min(1.0, max(0.0, (abs(degrees) - deadzone) / travel))
        let shaped = curve == .linear ? fraction : pow(fraction, curve.exponent)
        let scaled = (degrees > 0 ? shaped : -shaped) * WheelTuning.fullScale
        let clamped = max(-Double(GamepadReport.axisMax), min(Double(GamepadReport.axisMax), scaled.rounded()))
        return Int16(clamped)
    }

    /// Map a normalized pedal or handbrake position (`0.0...1.0`) to `0...32767`.
    static func triggerValue(from normalized: Double) -> UInt16 {
        let clamped = min(1.0, max(0.0, normalized))
        return UInt16((clamped * WheelTuning.triggerFullScale).rounded())
    }
}

/// SPEC §5.2 E/I/J/L: pure bookkeeping behind the Screamer racing sources, updated to the
/// 16-bit `GamepadReport` (SPEC §5.3 B).
struct RacingSourceState: Sendable {
    var gamepad = GamepadReport.neutral
    var touchOrigin: CGPoint?
    var heldButtons: GamepadButtons = []

    mutating func beginTouch(at point: CGPoint) {
        guard touchOrigin == nil else { return }
        touchOrigin = point
    }

    mutating func moveTouch(to point: CGPoint) {
        guard let origin = touchOrigin else { return }
        gamepad.rx = RacingMapper.axis(fromDrag: point.x - origin.x)
    }

    mutating func endTouch() {
        guard touchOrigin != nil else { return }
        touchOrigin = nil
        gamepad.rx = 0
    }

    mutating func setButton(_ button: GamepadButtons, pressed: Bool) {
        if pressed { heldButtons.insert(button) } else { heldButtons.subtract(button) }
        gamepad.buttons = heldButtons
    }

    mutating func setTrigger(_ trigger: GamepadTrigger, pressed: Bool) {
        switch trigger {
        case .brake: gamepad.lt = pressed ? GamepadReport.triggerMax : 0
        case .gas: gamepad.rt = pressed ? GamepadReport.triggerMax : 0
        }
    }

    mutating func recenterSteering() {
        gamepad.lx = 0
    }

    mutating func neutralize() {
        touchOrigin = nil
        heldButtons = []
        gamepad = .neutral
    }
}

/// SPEC §5.3 C/D/E: pure state machine behind the rally steering wheel.
/// Manages the recentered baseline quaternion, continuous phase-unwrapped steering angle
/// (zero drift modulo 360°), analog brake/gas/handbrake (`0...1` -> `0...32767`), and 16-bit
/// rally buttons while isolating each control's release and RECENTER behavior.
struct WheelSourceState: Sendable {
    var gamepad = GamepadReport.neutral
    var lockPreset: WheelLockPreset = .defaultPreset
    var curvePreset: WheelCurvePreset = .defaultPreset
    var heldButtons: GamepadButtons = []
    private(set) var brakeFraction: Double = 0
    private(set) var gasFraction: Double = 0
    private(set) var handbrakeFraction: Double = 0
    private(set) var baseline: RacingQuaternion?
    private(set) var lastRawDegrees: Double?
    private(set) var continuousDegrees: Double = 0

    /// Process one raw `CMMotionManager` attitude quaternion with zero artificial smoothing.
    /// First sample after activation or RECENTER establishes the baseline at `0°` without
    /// emitting steering deflection. Subsequent samples unwrap continuously past ±180° while
    /// snapping full-turn counts to exact multiples of `360°` so returning to baseline yields
    /// exact `0°` with zero drift.
    mutating func updateAttitude(_ current: RacingQuaternion) {
        guard let base = baseline else {
            baseline = current
            lastRawDegrees = 0
            continuousDegrees = 0
            gamepad.lx = 0
            return
        }
        guard let rawDeg = WheelSteeringMapper.swingTwistDegrees(from: base, to: current) else {
            return
        }
        if let prevRaw = lastRawDegrees {
            let step = WheelSteeringMapper.wrapTo180(rawDeg - prevRaw)
            let candidate = continuousDegrees + step
            let turns = ((candidate - rawDeg) / 360.0).rounded()
            continuousDegrees = rawDeg + turns * 360.0
        } else {
            continuousDegrees = rawDeg
        }
        lastRawDegrees = rawDeg
        gamepad.lx = WheelSteeringMapper.axis(
            fromAngle: continuousDegrees,
            lockDegrees: lockPreset.degrees,
            curve: curvePreset
        )
    }

    /// Update lock preset or curve without losing the active baseline or unwrapped angle.
    mutating func applySteeringSettings(lock: WheelLockPreset, curve: WheelCurvePreset) {
        lockPreset = lock
        curvePreset = curve
        gamepad.lx = WheelSteeringMapper.axis(
            fromAngle: continuousDegrees,
            lockDegrees: lockPreset.degrees,
            curve: curvePreset
        )
    }

    mutating func setBrake(_ normalized: Double) {
        brakeFraction = min(1.0, max(0.0, normalized))
        gamepad.lt = WheelSteeringMapper.triggerValue(from: brakeFraction)
    }

    mutating func setGas(_ normalized: Double) {
        gasFraction = min(1.0, max(0.0, normalized))
        gamepad.rt = WheelSteeringMapper.triggerValue(from: gasFraction)
    }

    mutating func setHandbrake(_ normalized: Double) {
        handbrakeFraction = min(1.0, max(0.0, normalized))
        gamepad.slider = WheelSteeringMapper.triggerValue(from: handbrakeFraction)
    }

    mutating func setButton(_ button: GamepadButtons, pressed: Bool) {
        if pressed { heldButtons.insert(button) } else { heldButtons.subtract(button) }
        gamepad.buttons = heldButtons
    }

    /// SPEC §5.3 C: instant RECENTER clears the baseline, unwrapped turn count and `lx = 0`
    /// while preserving all held pedals, handbrake and buttons.
    mutating func recenterSteering() {
        baseline = nil
        lastRawDegrees = nil
        continuousDegrees = 0
        gamepad.lx = 0
    }

    /// SPEC §5.3 E: clear every steering, pedal, handbrake and button field to neutral.
    mutating func neutralize() {
        baseline = nil
        lastRawDegrees = nil
        continuousDegrees = 0
        brakeFraction = 0
        gasFraction = 0
        handbrakeFraction = 0
        heldButtons = []
        gamepad = .neutral
    }
}

#if os(iOS)
    /// Maps device-motion attitude increments to relative HID mouse movement (SPEC §5.1),
    /// Screamer racing steering (SPEC §5.2), or phase-unwrapped rally steering wheel (SPEC §5.3)
    /// through one shared `CMMotionManager` pipeline at 100 Hz with zero artificial smoothing.
    @MainActor
    final class GyroAimController: ObservableObject {
        /// `false` when device motion cannot be used (SPEC §5.1 H, §5.3 C).
        @Published private(set) var isAvailable = false

        /// Live rally steering wheel telemetry for the center cockpit gauge (SPEC §5.3 D).
        @Published private(set) var wheelAngleDegrees: Double = 0
        @Published private(set) var wheelSteeringNormalized: Double = 0
        @Published private(set) var wheelBrakeNormalized: Double = 0
        @Published private(set) var wheelGasNormalized: Double = 0
        @Published private(set) var wheelHandbrakeNormalized: Double = 0

        /// HID mouse counts per radian of device rotation (SPEC §5.1 C).
        var sensitivity: Double = AppSettings.defaultGyroSensitivity

        /// Which GAME input source this pipeline feeds.
        var mode: GameInputMode = .touch

        /// Rally wheel persisted settings, applied live without resetting baseline.
        var wheelLockPreset: WheelLockPreset = .defaultPreset
        var wheelCurvePreset: WheelCurvePreset = .defaultPreset

        private var hid: HIDInput = .unavailable
        private let manager = CMMotionManager()
        private var previous: RacingQuaternion?

        private var carryX: Double = 0
        private var carryY: Double = 0

        /// Start gyro input through `hid`. The current attitude becomes the baseline,
        /// so stale deltas are never replayed (SPEC §5.1 G, §5.2 H, §5.3 C).
        func start(_ hid: HIDInput) {
            // Bind routing first so pedals/handbrake/buttons stay usable even when motion
            // hardware is unavailable (SPEC §5.2 H/J, §5.3 C).
            self.hid = hid
            wheel.applySteeringSettings(lock: wheelLockPreset, curve: wheelCurvePreset)
            guard manager.isDeviceMotionAvailable else {
                isRunning = false
                manager.stopDeviceMotionUpdates()
                previous = nil
                carryX = 0
                carryY = 0
                isAvailable = false
                if mode == .wheel {
                    let held = wheel.gamepad
                    wheel.recenterSteering()
                    wheelAngleDegrees = 0
                    wheelSteeringNormalized = 0
                    if wheel.gamepad != held {
                        hid.sendGamepad(wheel.gamepad)
                    }
                } else {
                    neutralizeRacing()
                }
                return
            }
            previous = nil
            carryX = 0
            carryY = 0
            racing = RacingSourceState()
            wheel.neutralize()
            wheel.applySteeringSettings(lock: wheelLockPreset, curve: wheelCurvePreset)
            publishWheelTelemetry()
            isRunning = true
            // SPEC §5.3 C: 100 Hz raw CoreMotion polling, zero artificial smoothing.
            manager.deviceMotionUpdateInterval = WheelTuning.motionUpdateInterval
            manager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: .main) { [weak self] motion, _ in
                guard let motion = motion else { return }
                let attitude = motion.attitude.quaternion
                let sample = RacingQuaternion(
                    w: Double(attitude.w), x: Double(attitude.x),
                    y: Double(attitude.y), z: Double(attitude.z)
                )
                Task { @MainActor in
                    self?.handle(sample)
                }
            }
            isAvailable = true
        }

        /// Stop producing gyro deltas and neutralize all racing/wheel gamepad state.
        func stop() {
            isRunning = false
            manager.stopDeviceMotionUpdates()
            previous = nil
            carryX = 0
            carryY = 0
            isAvailable = false
            neutralizeRacing()
            neutralizeWheel()
        }

        /// Re-baseline steering/aim immediately. In `.racing` and `.wheel`, clears `lx = 0`
        /// immediately while preserving all currently held pedals, handbrake, drag and buttons.
        func recenter() {
            previous = nil
            carryX = 0
            carryY = 0
            if mode == .racing {
                let held = racing.gamepad
                racing.recenterSteering()
                guard racing.gamepad != held else { return }
                hid.sendGamepad(racing.gamepad)
            } else if mode == .wheel {
                let held = wheel.gamepad
                wheel.recenterSteering()
                wheelAngleDegrees = 0
                wheelSteeringNormalized = 0
                guard wheel.gamepad != held else { return }
                hid.sendGamepad(wheel.gamepad)
            }
        }

        // MARK: Screamer racing sources (SPEC §5.2 E/I/J/L)

        private var racing = RacingSourceState()
        private var wheel = WheelSourceState()
        private var isRunning = false

        func beginRacingTouch(at point: CGPoint) {
            racing.beginTouch(at: point)
        }

        func moveRacingTouch(to point: CGPoint) {
            let held = racing.gamepad
            racing.moveTouch(to: point)
            guard racing.gamepad != held else { return }
            hid.sendGamepad(racing.gamepad)
        }

        func endRacingTouch() {
            let held = racing.gamepad
            racing.endTouch()
            guard racing.gamepad != held else { return }
            hid.sendGamepad(racing.gamepad)
        }

        func setRacingButton(_ button: GamepadButtons, pressed: Bool) {
            let held = racing.gamepad
            racing.setButton(button, pressed: pressed)
            guard racing.gamepad != held else { return }
            hid.sendGamepad(racing.gamepad)
        }

        func setRacingTrigger(_ trigger: GamepadTrigger, pressed: Bool) {
            let held = racing.gamepad
            racing.setTrigger(trigger, pressed: pressed)
            guard racing.gamepad != held else { return }
            hid.sendGamepad(racing.gamepad)
        }

        func neutralizeRacing() {
            let wasHolding = racing.gamepad != .neutral
            racing.neutralize()
            guard wasHolding else { return }
            hid.sendGamepad(.neutral)
        }

        // MARK: Rally steering wheel sources (SPEC §5.3 C/D/E)

        func updateWheelSettings(lock: WheelLockPreset, curve: WheelCurvePreset) {
            wheelLockPreset = lock
            wheelCurvePreset = curve
            let held = wheel.gamepad
            wheel.applySteeringSettings(lock: lock, curve: curve)
            wheelSteeringNormalized = Double(wheel.gamepad.lx) / WheelTuning.fullScale
            guard mode == .wheel, wheel.gamepad != held else { return }
            hid.sendGamepad(wheel.gamepad)
        }

        func setWheelBrake(_ normalized: Double) {
            let held = wheel.gamepad
            wheel.setBrake(normalized)
            wheelBrakeNormalized = wheel.brakeFraction
            guard wheel.gamepad != held else { return }
            hid.sendGamepad(wheel.gamepad)
        }

        func setWheelGas(_ normalized: Double) {
            let held = wheel.gamepad
            wheel.setGas(normalized)
            wheelGasNormalized = wheel.gasFraction
            guard wheel.gamepad != held else { return }
            hid.sendGamepad(wheel.gamepad)
        }

        func setWheelHandbrake(_ normalized: Double) {
            let held = wheel.gamepad
            wheel.setHandbrake(normalized)
            wheelHandbrakeNormalized = wheel.handbrakeFraction
            guard wheel.gamepad != held else { return }
            hid.sendGamepad(wheel.gamepad)
        }

        func setWheelButton(_ button: GamepadButtons, pressed: Bool) {
            let held = wheel.gamepad
            wheel.setButton(button, pressed: pressed)
            guard wheel.gamepad != held else { return }
            hid.sendGamepad(wheel.gamepad)
        }

        func neutralizeWheel() {
            let wasHolding = wheel.gamepad != .neutral
            wheel.neutralize()
            publishWheelTelemetry()
            guard wasHolding else { return }
            hid.sendGamepad(.neutral)
        }

        private func publishWheelTelemetry() {
            wheelAngleDegrees = wheel.continuousDegrees
            wheelSteeringNormalized = Double(wheel.gamepad.lx) / WheelTuning.fullScale
            wheelBrakeNormalized = wheel.brakeFraction
            wheelGasNormalized = wheel.gasFraction
            wheelHandbrakeNormalized = wheel.handbrakeFraction
        }

        private func handle(_ current: RacingQuaternion) {
            if mode == .wheel {
                guard isRunning else { return }
                let held = wheel.gamepad
                wheel.updateAttitude(current)
                wheelAngleDegrees = wheel.continuousDegrees
                wheelSteeringNormalized = Double(wheel.gamepad.lx) / WheelTuning.fullScale
                guard wheel.gamepad != held else { return }
                hid.sendGamepad(wheel.gamepad)
                return
            }
            guard let p = previous else {
                previous = current
                carryX = 0
                carryY = 0
                return
            }
            if mode == .racing {
                guard isRunning else { return }
                let degrees = RacingMapper.screenNormalDegrees(from: p, to: current)
                let axis = RacingMapper.axis(fromAngle: degrees)
                guard racing.gamepad.lx != axis else { return }
                racing.gamepad.lx = axis
                hid.sendGamepad(racing.gamepad)
                return
            }
            // Incremental rotation from the previously used attitude: q_previous⁻¹ ⊗ q_current.
            let w = p.w * current.w + p.x * current.x + p.y * current.y + p.z * current.z
            let rx = p.w * current.x - p.x * current.w - p.y * current.z + p.z * current.y
            let ry = p.w * current.y - p.y * current.w + p.x * current.z - p.z * current.x
            let rz = p.w * current.z - p.z * current.w - p.x * current.y + p.y * current.x
            let norm = sqrt(rx * rx + ry * ry + rz * rz)
            guard norm > 1e-9 else { return }
            let radians = 2.0 * atan2(norm, w) / norm
            previous = current
            let scale = radians * sensitivity
            var dx = rx * scale + carryX
            var dy = ry * scale + carryY
            carryX = 0
            carryY = 0
            while abs(dx) > 127 || abs(dy) > 127 {
                let chunkX = dx > 0 ? min(127, dx) : max(-127, dx)
                let chunkY = dy > 0 ? min(127, dy) : max(-127, dy)
                let emitX = HIDInput.clamp(CGFloat(chunkX))
                let emitY = HIDInput.clamp(CGFloat(chunkY))
                hid.move(dx: emitX, dy: emitY)
                dx -= Double(emitX)
                dy -= Double(emitY)
            }
            let wholeX = dx.rounded(.towardZero)
            let wholeY = dy.rounded(.towardZero)
            carryX = dx - wholeX
            carryY = dy - wholeY
            if wholeX != 0 || wholeY != 0 {
                hid.move(dx: HIDInput.clamp(CGFloat(wholeX)), dy: HIDInput.clamp(CGFloat(wholeY)))
            }
        }
    }
#endif
