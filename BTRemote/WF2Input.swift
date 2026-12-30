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
    let analog: Bool

    init(size: CGSize, shifter: WF2Shifter, analog: Bool = false) {
        self.size = size
        self.shifter = shifter
        self.analog = analog
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x * scaleX, y: y * scaleY, width: w * scaleX, height: h * scaleY)
    }

    var leftTop: CGRect { rect(20, 84, 350, 193) }
    var rightTop: CGRect { rect(830, 84, 350, 193) }
    var leftStrip: CGRect { rect(20, 293, 350, 102) }
    var handbrake: CGRect { rect(830, 293, 230, 102) }
    var rearView: CGRect { rect(1074, 293, 106, 102) }
    var brake: CGRect { analog ? analogPedal(.brake, x: 196, width: 136) : rect(20, 411, 350, 402) }
    var throttle: CGRect { analog ? analogPedal(.throttle, x: 958, width: 222) : rect(830, 411, 350, 402) }
    var clutch: CGRect { analog ? analogPedal(.clutch, x: 74, width: 110) : (shifter == .paddles ? leftStrip : leftTop) }
    var gatePanel: CGRect { analog ? rect(20, 294, 350, 135) : rightTop }
    var shiftDown: CGRect { analog ? rect(20, 313, 169, 116) : leftTop }
    var shiftUp: CGRect { analog ? rect(201, 313, 169, 116) : rightTop }
    var analogHandbrake: CGRect { rect(830, 213, 230, 102) }
    var analogRearView: CGRect { rect(1074, 213, 106, 102) }
    private var pedalZero: CGFloat { analog ? 650 : 770 }

    private func pedalTravel(_ region: WF2Region) -> CGFloat {
        if !analog { return 221 }
        switch region {
        case .clutch: return 96
        case .brake: return 160
        case .throttle: return 224
        default: return 0
        }
    }

    private func analogPedal(_ region: WF2Region, x: CGFloat, width: CGFloat) -> CGRect {
        let travel = pedalTravel(region)
        return rect(x, pedalZero - travel - 54, width, travel + 98)
    }

    var shiftLane: CGRect {
        rect(20, pedalZero - pedalTravel(.clutch) - 56, 46, 112)
    }

    func entersShiftLane(from previous: CGPoint, to point: CGPoint) -> Bool {
        let full = pedalMark(1, for: .clutch)
        let launch = (full - 8 * scaleY)...full
        let threshold = shiftLane.maxX - 7 * scaleX
        return previous.x > threshold && point.x <= threshold && shiftLane.contains(point)
            && launch.contains(previous.y) && launch.contains(point.y)
    }

    func returnsToClutch(at point: CGPoint) -> Bool {
        (clutch.minX...clutch.maxX).contains(point.x) && point.y > pedalMark(1, for: .clutch)
    }

    var recovery: CGRect { rect(607, 747, 207, 66) }
    var recenter: CGRect { rect(386, 747, 207, 66) }

    func gear(_ gear: WF2Gear) -> CGRect {
        if analog {
            let (column, y): (CGFloat, CGFloat) = switch gear {
            case .first: (0, 301)
            case .second: (0, 380)
            case .third: (1, 301)
            case .fourth: (1, 380)
            case .fifth: (2, 301)
            case .sixth: (2, 380)
            case .neutral: (3, 337)
            case .reverse: (3, 380)
            }
            return rect(41 + 82 * column, y, 60, 43)
        }
        return switch gear {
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

    var gateRail: CGRect { analog ? rect(41, 346, 306, 32) : rect(851, 164, 306, 34) }

    func detent(at point: CGPoint) -> WF2Gear? {
        WF2Gear.allCases.first { gear($0).contains(point) }
    }

    func shiftRegion(at point: CGPoint) -> WF2Region? {
        if shifter == .hPattern { return gatePanel.contains(point) ? .gate : nil }
        if shiftDown.contains(point) { return .down }
        if shiftUp.contains(point) { return .up }
        return nil
    }

    func region(at point: CGPoint, shifterOpen: Bool = false) -> WF2Region? {
        if brake.contains(point) { return .brake }
        if throttle.contains(point) { return .throttle }
        if (analog ? analogHandbrake : handbrake).contains(point) { return .handbrake }
        if (analog ? analogRearView : rearView).contains(point) { return .rearView }
        if recovery.contains(point) { return .recovery }
        if analog {
            if clutch.contains(point) { return .clutch }
            return shifterOpen ? shiftRegion(at: point) : nil
        }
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

    func pedalLevel(at y: CGFloat, for region: WF2Region) -> UInt8 {
        let travel = pedalTravel(region) * scaleY
        guard travel > 0, y.isFinite else { return 0 }
        if y <= pedalMark(1, for: region) { return 255 }
        let fraction = max(0, min(1, (pedalMark(0, for: region) - y) / travel))
        let level = (analog && region != .clutch ? fraction * fraction : fraction) * 255
        if !analog { return UInt8(level.rounded()) }
        // A rounded intermediate value must not look (or shift) like the actual full detent.
        return UInt8(min(254, region == .clutch ? level.rounded(.down) : level.rounded()))
    }

    func pedalMark(_ percent: CGFloat, for region: WF2Region) -> CGFloat {
        let fraction = analog && region != .clutch ? sqrt(percent) : percent
        return (pedalZero - pedalTravel(region) * fraction) * scaleY
    }
}

/// Tracks one H-gate finger. Movement previews until the owner lifts or returns the clutch.
private struct WF2GateGesture {
    let id: UUID
    let start: CGPoint
    let layout: WF2Layout
    private(set) var candidate: WF2Gear?
    private(set) var returnCandidate: WF2Gear?
    private var previous: CGPoint
    private var isTap: Bool
    private var crossedRail = false
    private var isInvalid = false
    private var inReverseLane = false

    init(id: UUID, point: CGPoint, layout: WF2Layout, allowTap: Bool = true) {
        self.id = id
        start = point
        previous = point
        self.layout = layout
        isTap = allowTap
        candidate = allowTap ? layout.detent(at: point) : nil
        crossedRail = layout.gateRail.contains(point)
    }

    mutating func move(to point: CGPoint) {
        let panel = layout.gatePanel
        if isInvalid || !panel.contains(point) {
            // For a clutch return, keep the last valid detent through the blank
            // space below/left of the gate, but never after re-entry or another exit.
            if panel.contains(point) || point.y < panel.minY || point.x >= panel.maxX {
                returnCandidate = nil
            }
            candidate = nil
            isInvalid = true
            return
        }
        let rail = layout.gateRail
        let reverse = layout.gear(.reverse)
        let delta = hypot((point.x - start.x) / layout.scaleX, (point.y - start.y) / layout.scaleY)
        isTap = isTap && delta <= 12

        func crossingX(at y: CGFloat) -> CGFloat? {
            guard previous.y != point.y,
                  (min(previous.y, point.y)...max(previous.y, point.y)).contains(y) else { return nil }
            return previous.x + (point.x - previous.x) * (y - previous.y) / (point.y - previous.y)
        }

        let railX = rail.minX...rail.maxX
        let onRail = rail.contains(point) || crossingX(at: rail.midY).map(railX.contains) == true
        crossedRail = crossedRail || onRail
        let reverseX = reverse.minX..<reverse.maxX
        if point.y < rail.maxY || !reverseX.contains(point.x) {
            inReverseLane = false
        } else if crossedRail, previous.y <= rail.maxY,
                  let x = crossingX(at: rail.maxY), reverseX.contains(x) {
            inReverseLane = true
        }

        candidate = nil
        let detent = layout.detent(at: point)
        if let gear = detent,
           (isTap && gear == layout.detent(at: start)) || (crossedRail && (gear != .reverse || inReverseLane)) {
            candidate = gear
            returnCandidate = gear
        } else if detent != nil || onRail {
            returnCandidate = nil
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
    private struct Clutch {
        let id: UUID
        let layout: WF2Layout
        let pitchSign: Double
        var previous: CGPoint
        var full = false
        var shiftLaneActive = false
        var laneSwipeOrigin: CGPoint?
        var consumed = false
        var previousPitchPose: RacingQuaternion?
        var pitchAngle = 0.0
        var pitchArmed = false
    }

    private var clutch: Clutch?
    private var paddle: (id: UUID, region: WF2Region?)?
    private var pulse: (region: WF2Region, until: TimeInterval)?
    private var release: (level: UInt8, start: TimeInterval)?
    private(set) var clutchLevel: UInt8 = 0
    private(set) var pitchDegrees: Int = 0
    var shifterOpen: Bool { clutch?.full == true }
    var shiftLaneActive: Bool { clutch?.shiftLaneActive == true }
    var shiftConsumed: Bool { clutch?.consumed == true }
    var pitchReady: Bool { clutch?.pitchArmed == true && clutch?.consumed == false && paddle == nil && !shiftLaneActive }
    var paddleCandidate: WF2Region? { paddle?.region }
    var needsTiming: Bool { release != nil || pulse != nil }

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
        // The existing neutral-centered Y field stays at zero when this deck releases it.
        report.ly = Int8(Int(clutchLevel) * 127 / 255)
        if let pulse { report.buttons.insert(pulse.region == .up ? .wf2ShiftUp : .wf2ShiftDown) }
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
        guard gate == nil, layout.shifter == .hPattern, layout.gatePanel.contains(point) else { return }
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

    mutating func beginClutch(_ id: UUID, at point: CGPoint, layout: WF2Layout, pitchSign: Double) {
        guard layout.analog, layout.clutch.contains(point), clutch == nil, !needsTiming else { return }
        clutch = Clutch(id: id, layout: layout, pitchSign: pitchSign, previous: point)
        moveClutch(id, to: point, now: 0)
    }

    mutating func moveClutch(_ id: UUID, to point: CGPoint, now: TimeInterval) {
        trackClutch(id, to: point, now: now, isLift: false)
    }

    private mutating func trackClutch(_ id: UUID, to point: CGPoint, now: TimeInterval, isLift: Bool) {
        guard var held = clutch, held.id == id, point.x.isFinite, point.y.isFinite else { return }
        let layout = held.layout
        let previous = held.previous
        held.previous = point

        if !isLift, held.full, !held.shiftLaneActive, !held.consumed, gate == nil, paddle == nil,
           layout.entersShiftLane(from: previous, to: point) {
            held.shiftLaneActive = true
            if layout.shifter == .paddles { held.laneSwipeOrigin = point }
        }

        if held.shiftLaneActive, !held.consumed {
            let selection = layout.shiftRegion(at: point)
            if layout.shifter == .hPattern {
                if gate?.id == id { moveGate(id, to: point) }
                else if selection == .gate, gate == nil {
                    gate = WF2GateGesture(id: id, point: point, layout: layout, allowTap: false)
                }
            } else {
                if !isLift, var origin = held.laneSwipeOrigin {
                    // Both paddles are above and to the right. Reserve that trajectory for
                    // a lift as soon as it turns right, even while still inside the lane.
                    if !layout.shiftLane.contains(point) || point.x - origin.x > 4 * layout.scaleX {
                        held.laneSwipeOrigin = nil
                    } else {
                        // The lateral entry can continue left before the finger swipes.
                        origin.x = min(origin.x, point.x)
                        held.laneSwipeOrigin = origin
                        let dy = (point.y - origin.y) / layout.scaleY
                        if abs(dy) >= 24, paddle == nil {
                            clutch = held
                            fireShift(dy < 0 ? .up : .down, now: now)
                            return
                        }
                    }
                }
                if paddle == nil || paddle?.id == id {
                    if selection == .up || selection == .down { paddle = (id, selection) }
                    else if paddle?.id == id { paddle = nil }
                }
            }
        }

        if held.shiftLaneActive, layout.returnsToClutch(at: point) {
            if !isLift, !held.consumed, gate?.id == id, let selected = gate?.returnCandidate {
                gear = selected
                held.consumed = true
            }
            held.shiftLaneActive = false
            held.laneSwipeOrigin = nil
        }

        if !held.shiftLaneActive {
            clutchLevel = layout.pedalLevel(at: point.y, for: .clutch)
            if clutchLevel == 255 {
                if !held.full { held.previousPitchPose = currentPose }
                held.full = true
            } else {
                if held.full {
                    gate = nil
                    paddle = nil
                    held.full = false
                    held.previousPitchPose = nil
                    held.pitchAngle = 0
                    held.pitchArmed = false
                    pitchDegrees = 0
                }
                // Zero (not a small dip below full) makes the next engagement a fresh cycle.
                if clutchLevel == 0, pulse == nil { held.consumed = false }
            }
        }
        clutch = held
    }

    mutating func beginAnalogShift(_ id: UUID, at point: CGPoint, layout: WF2Layout) {
        guard shifterOpen, clutch?.consumed == false, paddle == nil, gate == nil else { return }
        switch layout.shiftRegion(at: point) {
        case .gate: beginGate(id, at: point, layout: layout)
        case .up: paddle = (id, .up)
        case .down: paddle = (id, .down)
        default: break
        }
    }

    mutating func moveAnalogShift(_ id: UUID, to point: CGPoint) {
        if gate?.id == id { moveGate(id, to: point) }
        if paddle?.id == id, let layout = clutch?.layout {
            let region = layout.shiftRegion(at: point)
            paddle?.region = (region == .up || region == .down) ? region : nil
        }
    }

    mutating func finishAnalogTouches(_ ids: [UUID], lifts: [UUID: CGPoint], now: TimeInterval) {
        let clutchEnded = clutch.map { ids.contains($0.id) } ?? false
        let clutchCancelled = clutchEnded && clutch.flatMap { lifts[$0.id] } == nil
        if clutchEnded, let id = clutch?.id, let point = lifts[id] {
            // The final coordinate can choose a spatial target for lift, not a live swipe/return.
            trackClutch(id, to: point, now: now, isLift: true)
        }
        // Commit a lift before processing same-event release of the clutch. Cancel never commits.
        if !clutchCancelled, shifterOpen, clutch?.consumed == false {
            if let id = gate?.id, let point = lifts[id] {
                gate?.move(to: point)
                if let selected = gate?.candidate {
                    gear = selected
                    clutch?.consumed = true
                }
            } else if let id = paddle?.id, let point = lifts[id] {
                moveAnalogShift(id, to: point)
                if let region = paddle?.region { fireShift(region, now: now) }
            }
        }
        if let id = paddle?.id, ids.contains(id) { paddle = nil }
        end(ids)
        if clutchEnded {
            clutch = nil
            gate = nil
            paddle = nil
            pitchDegrees = 0
            if clutchCancelled {
                release = nil
                pulse = nil
                clutchLevel = 0
            } else if pulse == nil, clutchLevel > 0 {
                release = (clutchLevel, now)
            }
        }
    }

    private mutating func fireShift(_ direction: WF2Region, now: TimeInterval) {
        guard shifterOpen, clutch?.consumed == false else { return }
        pulse = (direction, now + 0.12)
        clutch?.consumed = true
    }

    mutating func advanceTiming(now: TimeInterval) {
        if let pulse, now >= pulse.until {
            self.pulse = nil
            if clutch == nil, clutchLevel > 0 { release = (clutchLevel, now) }
            if clutchLevel == 0 { clutch?.consumed = false }
        }
        guard let release else { return }
        let t = min(1, max(0, (now - release.start) / 0.15))
        clutchLevel = UInt8((Double(release.level) * (1 - t * t * (3 - 2 * t))).rounded())
        if t == 1 { self.release = nil }
    }

    mutating func updateClutchPitch(_ pose: RacingQuaternion, now: TimeInterval) {
        guard var held = clutch, held.full, held.layout.shifter == .paddles,
              !held.consumed else { return }
        let previous = held.previousPitchPose ?? pose

        // Accumulate the body-Y twist of previous⁻¹ × pose, not the swing relative
        // to the engagement pose: steering rotates the device axes between samples.
        let w = previous.w * pose.w + previous.x * pose.x + previous.y * pose.y + previous.z * pose.z
        let y = previous.w * pose.y - previous.y * pose.w - previous.z * pose.x + previous.x * pose.z
        let twist = hypot(w, y)
        guard twist.isFinite else { return }
        held.previousPitchPose = pose
        // A 180° turn about X or Z has no resolvable Y twist. Advance the
        // reference without adding pitch so the next sample uses the new axes.
        if twist > 1e-9 {
            let delta = (2 * atan2(y, w) * 180 / .pi).remainder(dividingBy: 360)
            held.pitchAngle += delta
        }
        // Keep tracking while a spatial paddle is selected, but don't arm or fire.
        guard paddle == nil, !held.shiftLaneActive else {
            clutch = held
            return
        }
        let pitch = held.pitchSign * held.pitchAngle
        guard pitch.isFinite else { return }
        pitchDegrees = Int(pitch.rounded())
        if abs(pitch) <= 3 { held.pitchArmed = true }
        clutch = held
        if held.pitchArmed, abs(pitch) >= 12 {
            fireShift(pitch > 0 ? .up : .down, now: now)
        }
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
        paddle = nil
        if pulse != nil, clutch == nil { release = (clutchLevel, now) }
        pulse = nil
        // A reset cancels the selection; it does not drop an independently held clutch.
        clutch?.consumed = true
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
        clutch?.previousPitchPose = currentPose
        clutch?.pitchAngle = 0
        clutch?.pitchArmed = false
        pitchDegrees = 0
        wrappedAngle = 0
        physicalAngle = 0
    }

    mutating func clearSteering() {
        currentPose = nil
        recenter()
    }

    mutating func neutralize() {
        holds.removeAll()
        clutch = nil
        pulse = nil
        paddle = nil
        release = nil
        clutchLevel = 0
        recovery = nil
        gear = nil
        gate = nil
        clearSteering()
    }
}

/// Wreckfest 2 Pino Main. Field layout corroborated by WF2_DSX PinoMainDecoder
/// and moza-rev's packed Main/Engine and rpm_offsets_match_legacy_constants test.
struct WF2RPM: Equatable {
    static let port: UInt16 = 23123
    static let packetSize = 1218

    let rpm: Int32
    let limiter: Int32
    let redline: Int32

    var fraction: Double? { limiter > 0 ? min(1, Double(rpm) / Double(limiter)) : nil }
    var redlineFraction: Double? {
        limiter > 0 && redline > 0 && redline <= limiter ? Double(redline) / Double(limiter) : nil
    }

    static func decode(_ bytes: [UInt8]) -> Self? {
        guard bytes.count == packetSize, bytes[4] == 0 else { return nil }
        func word(_ index: Int) -> UInt32 {
            UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
                | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
        }
        guard word(0) == 1_869_769_584 else { return nil }
        let rpm = Int32(bitPattern: word(435))
        let limiter = Int32(bitPattern: word(439))
        let redline = Int32(bitPattern: word(443))
        guard rpm >= 0, limiter >= 0, redline >= 0 else { return nil }
        return Self(rpm: rpm, limiter: limiter, redline: redline)
    }
}

struct WF2Telemetry {
    static let freshness: TimeInterval = 1
    private var last: (value: WF2RPM, time: TimeInterval)?

    mutating func receive(_ bytes: [UInt8], now: TimeInterval) {
        last = WF2RPM.decode(bytes).map { ($0, now) }
    }

    func rpm(at now: TimeInterval) -> WF2RPM? {
        guard let last, now >= last.time, now - last.time < Self.freshness else { return nil }
        return last.value
    }
}
