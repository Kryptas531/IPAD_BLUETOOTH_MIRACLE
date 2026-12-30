import Foundation

enum WF2Shifter: String, CaseIterable {
    case paddles = "PADDLES"
    case hPattern = "H-PATTERN"
}

enum WF2Route: String {
    case analog = "Analog"
    case keyboard = "Keyboard (digital)"

    func accepts(_ region: WF2Region) -> Bool {
        region != .rearView || self == .analog
    }
}

extension WF2Gear {
    var label: String {
        switch self {
        case .first: "1"
        case .second: "2"
        case .third: "3"
        case .fourth: "4"
        case .fifth: "5"
        case .sixth: "6"
        case .reverse: "R"
        case .neutral: "N"
        }
    }

    var key: Keycode {
        switch self {
        case .first: .digit1
        case .second: .digit2
        case .third: .digit3
        case .fourth: .digit4
        case .fifth: .digit5
        case .sixth: .digit6
        case .neutral: .n
        case .reverse: .v
        }
    }
}

enum WF2Region: Equatable {
    case brake, throttle, handbrake, clutch, recovery, rearView, down, up
    case gate
}

struct WF2Link: Equatable {
    let service: Bool
    let hosts: Set<UUID>
    let gamepads: Set<UUID>
    let keyboards: Set<UUID>

    func recipients(for route: WF2Route) -> Set<UUID> {
        guard service else { return [] }
        return route == .analog ? gamepads : keyboards
    }

    func canDrive(_ route: WF2Route) -> Bool { !recipients(for: route).isEmpty }
}

/// Design-space rectangles are shared by SwiftUI drawing and the multi-touch hit test.
struct WF2Layout: Equatable {
    static let designWidth: CGFloat = 1200
    static let designHeight: CGFloat = 834

    let size: CGSize
    var scaleX: CGFloat { size.width / Self.designWidth }
    var scaleY: CGFloat { size.height / Self.designHeight }
    var scale: CGFloat { min(scaleX, scaleY) }
    let shifter: WF2Shifter

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * scaleX, y: y * scaleY, width: w * scaleX, height: h * scaleY)
    }

    var leftTop: CGRect { rect(20, 84, 350, 193) }
    var rightTop: CGRect { rect(830, 84, 350, 193) }
    var leftStrip: CGRect { rect(20, 293, 350, 102) }
    var handbrake: CGRect { rect(830, 293, 230, 102) }
    var rearView: CGRect { rect(1074, 293, 106, 102) }
    var brake: CGRect { rect(20, 411, 350, 402) }
    var throttle: CGRect { rect(830, 411, 350, 402) }
    var recovery: CGRect { rect(607, 747, 207, 66) }
    var recenter: CGRect { rect(386, 747, 207, 66) }

    func gear(_ gear: WF2Gear) -> CGRect {
        switch gear {
        case .first: rect(851, 94, 60, 60)
        case .second: rect(851, 207, 60, 60)
        case .third: rect(933, 94, 60, 60)
        case .fourth: rect(933, 207, 60, 60)
        case .fifth: rect(1015, 94, 60, 60)
        case .sixth: rect(1015, 207, 60, 60)
        case .neutral: rect(1097, 128, 60, 60)
        case .reverse: rect(1097, 207, 60, 60)
        }
    }

    var gateRail: CGRect { rect(851, 164, 306, 34) }

    func detent(at point: CGPoint) -> WF2Gear? {
        WF2Gear.allCases.first { gear($0).contains(point) }
    }

    func region(at point: CGPoint) -> WF2Region? {
        if brake.contains(point) { return .brake }
        if throttle.contains(point) { return .throttle }
        if handbrake.contains(point) { return .handbrake }
        if rearView.contains(point) { return .rearView }
        if recovery.contains(point) { return .recovery }
        switch shifter {
        case .paddles:
            if leftTop.contains(point) { return .down }
            if rightTop.contains(point) { return .up }
            if leftStrip.contains(point) { return .clutch }
        case .hPattern:
            if leftTop.contains(point) { return .clutch }
            if rightTop.contains(point) { return .gate }
        }
        return nil
    }

    func pedalLevel(at y: CGFloat) -> UInt8 {
        let travel = 221 * scaleY
        guard travel > 0, y.isFinite else { return 0 }
        let normalized = max(0, min(1, (770 * scaleY - y) / travel))
        return UInt8((normalized * 255).rounded())
    }
}

/// Tracks one H-gate finger. Movement only previews; lifting commits.
private struct WF2GateGesture {
    let id: UUID
    let start: CGPoint
    let layout: WF2Layout
    private(set) var candidate: WF2Gear?
    private var previous: CGPoint
    private var isTap = true
    private var crossedRail = false
    private var isInvalid = false
    private var inReverseLane = false

    init(id: UUID, point: CGPoint, layout: WF2Layout) {
        self.id = id
        start = point
        previous = point
        self.layout = layout
        candidate = layout.detent(at: point)
        crossedRail = layout.gateRail.contains(point)
    }

    mutating func move(to point: CGPoint) {
        guard !isInvalid else { return }
        let rail = layout.gateRail
        let reverse = layout.gear(.reverse)
        let delta = hypot((point.x - start.x) / layout.scaleX, (point.y - start.y) / layout.scaleY)
        isTap = isTap && delta <= 12

        func crossingX(at y: CGFloat) -> CGFloat? {
            guard previous.y != point.y,
                  (min(previous.y, point.y)...max(previous.y, point.y)).contains(y) else { return nil }
            return previous.x + (point.x - previous.x) * (y - previous.y) / (point.y - previous.y)
        }

        if !layout.rightTop.contains(point) {
            // Leaving the panel invalidates the entire gesture; a new touch can try again.
            candidate = nil
            isInvalid = true
            return
        }
        let railX = rail.minX...rail.maxX
        crossedRail = crossedRail || rail.contains(point) || crossingX(at: rail.midY).map(railX.contains) == true
        let reverseX = reverse.minX..<reverse.maxX
        if point.y < rail.maxY || !reverseX.contains(point.x) {
            inReverseLane = false
        } else if crossedRail, previous.y <= rail.maxY,
                  let x = crossingX(at: rail.maxY), reverseX.contains(x) {
            inReverseLane = true
        }

        candidate = nil
        if let gear = layout.detent(at: point),
           (isTap && gear == layout.detent(at: start)) || (crossedRail && (gear != .reverse || inReverseLane)) {
            candidate = gear
        }
        previous = point
    }
}

enum WF2Output: Equatable {
    case joystick(GamepadReport)
    case keyboard(KeyboardReport)
}

struct WF2Input {
    static let recoveryHold: TimeInterval = 0.700
    static let limits = [90, 120, 150, 180]

    private struct Hold {
        let region: WF2Region
        var level: UInt8
    }

    private var holds: [UUID: Hold] = [:]
    private var recovery: (id: UUID, deadline: TimeInterval, fired: Bool)?
    private var currentPose: RacingQuaternion?
    private var baseline: RacingQuaternion?
    private var wrappedAngle = 0.0
    private var physicalAngle = 0.0
    private(set) var limit = 120
    private var gate: WF2GateGesture?
    private(set) var gear: WF2Gear?
    var gearCandidate: WF2Gear? { gate?.candidate }
    var angle: Double { max(-Double(limit), min(Double(limit), physicalAngle)) }
    var holdingRecovery: Bool { recovery != nil }

    var report: GamepadReport {
        var report = GamepadReport(lx: Int8((angle / Double(limit) * 127).rounded()), wf2Gear: gear)
        for hold in holds.values {
            switch hold.region {
            case .brake: report.lt = max(report.lt, hold.level)
            case .throttle: report.rt = max(report.rt, hold.level)
            case .handbrake: report.buttons.insert(.wf2Handbrake)
            case .clutch: report.buttons.insert(.wf2Clutch)
            case .rearView: report.buttons.insert(.wf2RearView)
            case .down: report.buttons.insert(.wf2ShiftDown)
            case .up: report.buttons.insert(.wf2ShiftUp)
            default: break
            }
        }
        if recovery?.fired == true { report.buttons.insert(.wf2Reset) }
        return report
    }

    func output(for route: WF2Route) -> WF2Output {
        let gamepad = report
        guard route == .keyboard else { return .joystick(gamepad) }
        var keys: [Keycode] = gear.map { [$0.key] } ?? []
        if gamepad.buttons.contains(.wf2ShiftDown) { keys.append(.q) }
        if gamepad.buttons.contains(.wf2ShiftUp) { keys.append(.e) }
        if angle <= -0.12 * Double(limit) { keys.append(.a) }
        if angle >= 0.12 * Double(limit) { keys.append(.d) }
        if gamepad.lt >= 64 { keys.append(.s) }
        if gamepad.rt >= 64 { keys.append(.w) }
        if gamepad.buttons.contains(.wf2Handbrake) { keys.append(.space) }
        if gamepad.buttons.contains(.wf2Clutch) { keys.append(.c) }
        if gamepad.buttons.contains(.wf2Reset) { keys.append(.r) }
        return .keyboard(KeyboardReport(keys: Array(keys.prefix(6))))
    }

    mutating func beginGate(_ id: UUID, at point: CGPoint, layout: WF2Layout) {
        guard gate == nil, layout.shifter == .hPattern, layout.rightTop.contains(point) else { return }
        gate = WF2GateGesture(id: id, point: point, layout: layout)
    }

    mutating func moveGate(_ id: UUID, to point: CGPoint) {
        guard gate?.id == id else { return }
        gate?.move(to: point)
    }

    mutating func endGate(_ id: UUID, at point: CGPoint) {
        guard gate?.id == id else { return }
        gate?.move(to: point)
        if let selected = gate?.candidate { gear = selected }
        gate = nil
    }

    /// Returns a deadline only when the touch acquired the sole recovery target.
    mutating func begin(_ id: UUID, in region: WF2Region, level: UInt8 = 0, now: TimeInterval) -> TimeInterval? {
        guard region != .gate, holds[id] == nil else { return nil }
        if region == .recovery, recovery != nil { return nil }
        holds[id] = Hold(region: region, level: level)
        guard region == .recovery else { return nil }
        let deadline = now + Self.recoveryHold
        recovery = (id, deadline, false)
        return deadline
    }

    mutating func move(_ id: UUID, to region: WF2Region?, level: UInt8 = 0) {
        switch holds[id]?.region {
        case .brake, .throttle: holds[id]?.level = level
        case .recovery where region != .recovery: end(id)
        default: break
        }
    }

    mutating func end(_ id: UUID) {
        holds.removeValue(forKey: id)
        if recovery?.id == id { recovery = nil }
        if gate?.id == id { gate = nil }
    }

    /// Apply one UIKit end/cancel batch before publishing its resulting state.
    mutating func end(_ ids: [UUID]) {
        for id in ids { end(id) }
    }

    func recoveryDeadline(for id: UUID) -> TimeInterval? {
        guard let recovery, recovery.id == id, !recovery.fired else { return nil }
        return recovery.deadline
    }

    mutating func advanceRecovery(_ id: UUID, now: TimeInterval) {
        guard let deadline = recoveryDeadline(for: id), now >= deadline else { return }
        recovery?.fired = true
        gate = nil
        gear = nil
    }

    mutating func setLimit(_ limit: Int) {
        guard Self.limits.contains(limit) else { return }
        self.limit = limit
    }

    @discardableResult
    mutating func updateSteering(_ pose: RacingQuaternion) -> Bool {
        let reference = baseline ?? pose
        // Screen-normal twist of reference⁻¹ × pose; q and −q describe the same twist.
        let w = reference.w * pose.w + reference.x * pose.x + reference.y * pose.y + reference.z * pose.z
        let z = reference.w * pose.z - reference.z * pose.w - reference.x * pose.y + reference.y * pose.x
        // Pure 180° inversion about an in-plane axis is ambiguous; keep the last valid pose.
        guard w.isFinite, z.isFinite, hypot(w, z) > 1e-9 else { return false }
        currentPose = pose
        baseline = reference
        let wrapped = (-2 * atan2(z, w) * 180 / Double.pi).remainder(dividingBy: 360)
        physicalAngle += (wrapped - wrappedAngle).remainder(dividingBy: 360)
        wrappedAngle = wrapped
        return true
    }

    mutating func recenter() {
        baseline = currentPose
        wrappedAngle = 0
        physicalAngle = 0
    }

    mutating func clearSteering() {
        currentPose = nil
        recenter()
    }

    mutating func neutralize() {
        holds.removeAll()
        recovery = nil
        gear = nil
        gate = nil
        clearSteering()
    }
}
