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
    case gate, sequential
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
    var brake: CGRect { analog ? analogPedal(.brake, centerX: 178, width: 96) : rect(20, 411, 350, 402) }
    var throttle: CGRect { analog ? analogPedal(.throttle, centerX: 1110, width: 140) : rect(830, 411, 350, 402) }
    var clutch: CGRect { analog ? analogPedal(.clutch, centerX: 72, width: 96) : (shifter == .paddles ? leftStrip : leftTop) }
    var gatePanel: CGRect { analog ? rect(900, 412, 226, 168) : rightTop }
    var analogHandbrake: CGRect { rect(1126, 412, 58, 168) }
    var analogRearView: CGRect { rect(900, 613, 144, 70) }
    var sequentialCenter: CGPoint { CGPoint(x: 1039, y: Self.railY) }
    static let sequentialLimit: CGFloat = 32
    static let pickupRadius: CGFloat = 22
    static let gateColumns: [CGFloat] = [962, 1008, 1054, 1100]
    static let gateTopY: CGFloat = 442
    static let gateBottomY: CGFloat = 540
    static let railY: CGFloat = 495
    private var pedalZero: CGFloat { analog ? 374 : 770 }

    func point(_ design: CGPoint) -> CGPoint { CGPoint(x: design.x * scaleX, y: design.y * scaleY) }

    func designPoint(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x / scaleX, y: point.y / scaleY) }

    static func analogDetentCenter(_ gear: WF2Gear) -> CGPoint {
        let (column, lower): (Int, Bool) = switch gear {
        case .first: (0, false)
        case .second: (0, true)
        case .third: (1, false)
        case .fourth: (1, true)
        case .fifth: (2, false)
        case .sixth: (2, true)
        case .neutral: (3, false)
        case .reverse: (3, true)
        }
        return CGPoint(x: gateColumns[column], y: lower ? gateBottomY : gateTopY)
    }

    private func pedalTravel(_ region: WF2Region) -> CGFloat {
        if !analog { return 221 }
        switch region {
        case .clutch: return 96
        case .brake: return 160
        case .throttle: return 224
        default: return 0
        }
    }

    private func analogPedal(_ region: WF2Region, centerX: CGFloat, width: CGFloat) -> CGRect {
        let travel = pedalTravel(region)
        return rect(centerX - width / 2, pedalZero - travel - 38, width, travel + 64)
    }

    var recovery: CGRect { rect(607, 747, 207, 66) }
    var recenter: CGRect { rect(386, 747, 207, 66) }

    func gear(_ gear: WF2Gear) -> CGRect {
        if analog {
            let center = Self.analogDetentCenter(gear)
            return rect(center.x - 14, center.y - 12, 28, 24)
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

    var gateRail: CGRect {
        let columns = Self.gateColumns
        return analog ? rect(columns[0], Self.railY - 9, columns[3] - columns[0], 18) : rect(851, 164, 306, 34)
    }

    func detent(at point: CGPoint) -> WF2Gear? {
        WF2Gear.allCases.first { gear($0).contains(point) }
    }

    func region(at point: CGPoint) -> WF2Region? {
        if brake.contains(point) { return .brake }
        if throttle.contains(point) { return .throttle }
        if (analog ? analogHandbrake : handbrake).contains(point) { return .handbrake }
        if (analog ? analogRearView : rearView).contains(point) { return .rearView }
        if recovery.contains(point) { return .recovery }
        if analog {
            if clutch.contains(point) { return .clutch }
            if gatePanel.contains(point) { return shifter == .hPattern ? .gate : .sequential }
            return nil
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

/// Keyboard fallback: one H-gate finger previews until lift.
private struct WF2GateGesture {
    let id: UUID
    let start: CGPoint
    let layout: WF2Layout
    private(set) var candidate: WF2Gear?
    private var previous: CGPoint
    private var isTap: Bool
    private var crossedRail = false
    private var isInvalid = false
    private var inReverseLane = false

    init(id: UUID, point: CGPoint, layout: WF2Layout) {
        self.id = id
        start = point
        previous = point
        self.layout = layout
        isTap = true
        candidate = layout.detent(at: point)
        crossedRail = layout.gateRail.contains(point)
    }

    mutating func move(to point: CGPoint) {
        if isInvalid || !layout.gatePanel.contains(point) {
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
        }
        previous = point
    }
}

/// Analog H knob. In the rail it can travel horizontally; a vertical branch can
/// only be entered from that rail, and persists until the finger returns to it.
private struct WF2HLever {
    let id: UUID
    let layout: WF2Layout
    let pickupOffset: CGPoint
    private var previous: CGPoint
    private var branch: Int?
    private var lower = false
    private(set) var knob: CGPoint
    private(set) var candidate: WF2Gear?
    private var inReverseBranch: Bool { lower && branch == WF2Layout.gateColumns.count - 1 }

    init(id: UUID, layout: WF2Layout, touch: CGPoint, knob: CGPoint, gear: WF2Gear?) {
        self.id = id
        self.layout = layout
        pickupOffset = CGPoint(x: touch.x - knob.x, y: touch.y - knob.y)
        self.knob = knob
        previous = knob
        candidate = gear
        if gear != nil {
            branch = WF2Layout.gateColumns.firstIndex(of: knob.x)
            lower = knob.y > WF2Layout.railY
        }
    }

    /// Returns whether every sample stayed in the latched detent. Intermediate
    /// samples matter when a fast stroke crosses the rail between UIKit events.
    mutating func move(to touch: CGPoint, latched: WF2Gear?) -> Bool {
        guard touch.x.isFinite, touch.y.isFinite else {
            candidate = nil
            return false
        }
        let target = CGPoint(x: touch.x - pickupOffset.x, y: touch.y - pickupOffset.y)
        let origin = previous
        let dx = target.x - origin.x, dy = target.y - origin.y
        let steps = Int(min(160, max(1, ceil(max(abs(dx), abs(dy)) / 4))))
        var stayedLatched = true
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            sample(CGPoint(x: origin.x + dx * t, y: origin.y + dy * t))
            if candidate != latched { stayedLatched = false }
        }
        previous = target
        // A finger physically outside the plate cannot retain the reverse lane with a pickup offset.
        if !layout.gatePanel.contains(layout.point(touch)) {
            if inReverseBranch { branch = nil }
            candidate = nil
            return false
        }
        return stayedLatched
    }

    private mutating func sample(_ point: CGPoint) {
        let rail = WF2Layout.railY
        let columns = WF2Layout.gateColumns
        let onRail = abs(point.y - rail) <= 9
        // Reverse must be approached from the rail again after drifting sideways out of its slot.
        let leftReverseLane = inReverseBranch && abs(point.x - columns[3]) > 14
        if branch != nil, onRail || (point.y > rail) != lower || leftReverseLane {
            branch = nil
        }
        if branch == nil {
            if onRail {
                knob = CGPoint(x: min(columns[3], max(columns[0], point.x)), y: rail)
            } else if abs(knob.y - rail) < 0.001,
                      abs(previous.y - rail) <= 9,
                      let column = columns.firstIndex(where: { abs($0 - point.x) <= 14 && abs($0 - knob.x) <= 14 }) {
                branch = column
                lower = point.y > rail
            }
        }
        if let branch {
            let y = lower ? min(WF2Layout.gateBottomY, max(rail, point.y))
                          : max(WF2Layout.gateTopY, min(rail, point.y))
            knob = CGPoint(x: columns[branch], y: y)
            candidate = layout.detent(at: layout.point(point)).flatMap { gear in
                WF2Layout.analogDetentCenter(gear).x == columns[branch] && (point.y > rail) == lower ? gear : nil
            }
        } else {
            candidate = nil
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
    private static let shiftPulseDuration: TimeInterval = 0.12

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
        var full = false
        var consumed = false
        var previousPitchPose: RacingQuaternion?
        var pitchAngle = 0.0
        var pitchArmed = false
    }

    private struct Sequential {
        let id: UUID
        let layout: WF2Layout
        let startY: CGFloat
        var travel: CGFloat = 0
        var fired = false
    }

    private var clutch: Clutch?
    private var hLever: WF2HLever?
    private var sequential: Sequential?
    private var pulse: (region: WF2Region, until: TimeInterval, manualOwner: UUID?)?
    private var pendingManualShifts: [(region: WF2Region, owner: UUID)] = []
    private var release: (level: UInt8, start: TimeInterval)?
    private(set) var clutchLevel: UInt8 = 0
    private(set) var pitchDegrees: Int = 0
    var clutchFull: Bool { clutch?.full == true }
    var shiftConsumed: Bool { clutch?.consumed == true }
    var pitchReady: Bool { clutch?.pitchArmed == true && clutch?.consumed == false && sequential == nil }
    var sequentialTravel: CGFloat { sequential?.travel ?? 0 }
    var hKnob: CGPoint? { hLever?.knob ?? gear.map(WF2Layout.analogDetentCenter) }
    var needsTiming: Bool { release != nil || pulse != nil || !pendingManualShifts.isEmpty }

    private(set) var gear: WF2Gear?
    var gearCandidate: WF2Gear? { hLever?.candidate ?? gate?.candidate }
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
        guard gate == nil, !layout.analog, layout.shifter == .hPattern, layout.gatePanel.contains(point) else { return }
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
        guard layout.analog, layout.clutch.contains(point), clutch == nil,
              pulse == nil || pulse?.manualOwner != nil else { return }
        release = nil
        clutch = Clutch(id: id, layout: layout, pitchSign: pitchSign)
        moveClutch(id, to: point)
    }

    mutating func moveClutch(_ id: UUID, to point: CGPoint) {
        guard var held = clutch, held.id == id, point.y.isFinite else { return }
        clutchLevel = held.layout.pedalLevel(at: point.y, for: .clutch)
        if clutchLevel == 255 {
            if !held.full { held.previousPitchPose = currentPose }
            held.full = true
        } else if held.full {
            held.full = false
            held.previousPitchPose = nil
            held.pitchAngle = 0
            held.pitchArmed = false
            pitchDegrees = 0
        }
        // Zero (not a small dip below full) makes the next pitch engagement a fresh cycle.
        if clutchLevel == 0, pulse == nil || pulse?.manualOwner != nil { held.consumed = false }
        clutch = held
    }

    mutating func beginAnalogShift(_ id: UUID, at point: CGPoint, layout: WF2Layout) {
        guard layout.analog, layout.gatePanel.contains(point), hLever == nil, sequential == nil else { return }
        let touch = layout.designPoint(point)
        let knob = (layout.shifter == .hPattern ? hKnob : nil) ?? layout.sequentialCenter
        guard abs(touch.x - knob.x) <= WF2Layout.pickupRadius,
              abs(touch.y - knob.y) <= WF2Layout.pickupRadius else { return }
        if layout.shifter == .hPattern {
            hLever = WF2HLever(id: id, layout: layout, touch: touch, knob: knob, gear: gear)
        } else {
            sequential = Sequential(id: id, layout: layout, startY: touch.y)
        }
    }

    mutating func moveAnalogShift(_ id: UUID, to point: CGPoint, now: TimeInterval) {
        if var lever = hLever, lever.id == id {
            if !lever.move(to: lever.layout.designPoint(point), latched: gear) { gear = nil }
            hLever = lever
        } else if var lever = sequential, lever.id == id, point.y.isFinite {
            let travel = lever.layout.designPoint(point).y - lever.startY
            lever.travel = min(WF2Layout.sequentialLimit, max(-WF2Layout.sequentialLimit, travel))
            if !lever.fired, abs(travel) >= 24 {
                let direction: WF2Region = travel < 0 ? .up : .down
                if pulse == nil, pendingManualShifts.isEmpty {
                    pulse = (direction, now + Self.shiftPulseDuration, id)
                } else {
                    pendingManualShifts.append((direction, id))
                }
                lever.fired = true
            }
            sequential = lever
        }
    }

    mutating func finishAnalogTouches(_ ids: [UUID], lifts: [UUID: CGPoint], now: TimeInterval) {
        if let id = hLever?.id, ids.contains(id) {
            if let point = lifts[id] {
                moveAnalogShift(id, to: point, now: now)
                gear = hLever?.candidate
            }
            hLever = nil
        }
        if let id = sequential?.id, ids.contains(id) {
            if lifts[id] == nil {
                if pulse?.manualOwner == id { pulse = nil }
                pendingManualShifts.removeAll { $0.owner == id }
            }
            // The physical selector returns even while its momentary pulse is still completing.
            sequential = nil
            clutch?.previousPitchPose = currentPose
            clutch?.pitchAngle = 0
            clutch?.pitchArmed = false
            pitchDegrees = 0
        }
        if let id = clutch?.id, ids.contains(id) {
            if let point = lifts[id] {
                moveClutch(id, to: point)
                if (pulse == nil || pulse?.manualOwner != nil), clutchLevel > 0 {
                    release = (clutchLevel, now)
                }
            } else {
                release = nil
                if pulse?.manualOwner == nil { pulse = nil }
                clutchLevel = 0
            }
            clutch = nil
            pitchDegrees = 0
        }
        end(ids)
    }

    private mutating func firePitchShift(_ direction: WF2Region, now: TimeInterval) {
        guard clutchFull, clutch?.consumed == false, pulse == nil, pendingManualShifts.isEmpty else { return }
        pulse = (direction, now + Self.shiftPulseDuration, nil)
        clutch?.consumed = true
    }

    mutating func advanceTiming(now: TimeInterval) {
        if let pulse, now >= pulse.until {
            self.pulse = nil
            if pulse.manualOwner == nil, clutch == nil, clutchLevel > 0 { release = (clutchLevel, now) }
            if clutchLevel == 0 { clutch?.consumed = false }
        } else if pulse == nil, !pendingManualShifts.isEmpty {
            // Start on the next timing tick so the cleared shift bits publish before the next press.
            let next = pendingManualShifts.removeFirst()
            pulse = (next.region, now + Self.shiftPulseDuration, next.owner)
        }
        guard let release else { return }
        let t = min(1, max(0, (now - release.start) / 0.15))
        clutchLevel = UInt8((Double(release.level) * (1 - t * t * (3 - 2 * t))).rounded())
        if t == 1 { self.release = nil }
    }

    mutating func updateClutchPitch(_ pose: RacingQuaternion, now: TimeInterval) {
        guard var held = clutch, held.full, held.layout.shifter == .paddles,
              !held.consumed, sequential == nil else { return }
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
        let pitch = held.pitchSign * held.pitchAngle
        guard pitch.isFinite else { return }
        pitchDegrees = Int(pitch.rounded())
        if abs(pitch) <= 3 { held.pitchArmed = true }
        clutch = held
        if held.pitchArmed, abs(pitch) >= 12 {
            firePitchShift(pitch > 0 ? .up : .down, now: now)
        }
    }

    /// Returns a deadline only when the touch acquired the sole recovery target.
    mutating func begin(_ id: UUID, in region: WF2Region, level: UInt8 = 0, now: TimeInterval) -> TimeInterval? {
        guard region != .gate, region != .sequential, holds[id] == nil else { return nil }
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
        hLever = nil
        sequential = nil
        if pulse != nil, pulse?.manualOwner == nil, clutch == nil { release = (clutchLevel, now) }
        pulse = nil
        pendingManualShifts.removeAll()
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
        pendingManualShifts.removeAll()
        hLever = nil
        sequential = nil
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
