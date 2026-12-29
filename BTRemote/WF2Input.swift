import Foundation

/// §5.3: touch ownership remains with the region where the touch began.
enum WF2Region: Equatable {
    case brake
    case throttle
    case handbrake
    case recovery
}

/// The drawn targets and UIKit hit tests use the same rectangles.
struct WF2Layout {
    let brake: CGRect
    let throttle: CGRect
    let handbrake: CGRect
    let recovery: CGRect

    init(size: CGSize) {
        let pedalTop = size.height * 0.54
        let pedalWidth = size.width * 0.33
        brake = CGRect(x: 0, y: pedalTop, width: pedalWidth, height: size.height - pedalTop)
        throttle = CGRect(x: size.width - pedalWidth, y: pedalTop, width: pedalWidth,
                          height: size.height - pedalTop)
        let stripHeight = min(80, size.height * 0.22)
        handbrake = CGRect(x: throttle.minX, y: pedalTop - stripHeight, width: pedalWidth,
                           height: stripHeight)
        recovery = CGRect(x: size.width / 2 - 54, y: size.height - 50, width: 108, height: 50)
    }

    func region(at point: CGPoint) -> WF2Region? {
        if brake.contains(point) { return .brake }
        if throttle.contains(point) { return .throttle }
        if handbrake.contains(point) { return .handbrake }
        if recovery.contains(point) { return .recovery }
        return nil
    }
}

struct WF2Input {
    static let recoveryHold: TimeInterval = 0.700

    private enum Hold {
        case brake
        case throttle(handbrake: Bool)
        case handbrake
        case recovery
    }

    private var holds: [UUID: Hold] = [:]
    private var recovery: (id: UUID, deadline: TimeInterval, fired: Bool)?
    private var currentPose: RacingQuaternion?
    private var baseline: RacingQuaternion?
    private var steering: Int8 = 0

    var report: GamepadReport {
        var report = GamepadReport(lx: steering)
        for hold in holds.values {
            switch hold {
            case .brake: report.lt = .max
            case let .throttle(handbrake):
                report.rt = .max
                if handbrake { report.buttons.insert(.a) }
            case .handbrake: report.buttons.insert(.a)
            case .recovery: break
            }
        }
        if recovery?.fired == true { report.buttons.insert(.b) }
        return report
    }

    /// Returns a deadline only when the touch acquired the sole recovery target.
    mutating func begin(_ id: UUID, in region: WF2Region, now: TimeInterval) -> TimeInterval? {
        guard holds[id] == nil else { return nil }
        switch region {
        case .brake: holds[id] = .brake
        case .throttle: holds[id] = .throttle(handbrake: false)
        case .handbrake: holds[id] = .handbrake
        case .recovery:
            guard recovery == nil else { return nil }
            let deadline = now + Self.recoveryHold
            recovery = (id, deadline, false)
            holds[id] = .recovery
            return deadline
        }
        return nil
    }

    mutating func move(_ id: UUID, to region: WF2Region?) {
        guard let hold = holds[id] else { return }
        switch hold {
        case .throttle: holds[id] = .throttle(handbrake: region == .handbrake)
        case .recovery where region != .recovery: end(id)
        default: break
        }
    }

    mutating func end(_ id: UUID) {
        holds.removeValue(forKey: id)
        if recovery?.id == id { recovery = nil }
    }

    func recoveryDeadline(for id: UUID) -> TimeInterval? {
        guard let recovery, recovery.id == id, !recovery.fired else { return nil }
        return recovery.deadline
    }

    mutating func advanceRecovery(_ id: UUID, now: TimeInterval) {
        guard let deadline = recoveryDeadline(for: id), now >= deadline else { return }
        recovery?.fired = true
    }

    mutating func updateSteering(_ pose: RacingQuaternion) {
        currentPose = pose
        let reference = baseline ?? pose
        baseline = reference
        steering = RacingMapper.axis(fromAngle: RacingMapper.screenNormalDegrees(from: reference, to: pose))
    }

    mutating func recenter() {
        baseline = currentPose
        steering = 0
    }

    mutating func clearSteering() {
        currentPose = nil
        recenter()
    }

    mutating func neutralize() {
        self = Self()
    }
}
