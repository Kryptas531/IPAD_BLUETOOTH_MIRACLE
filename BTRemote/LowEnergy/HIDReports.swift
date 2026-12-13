import Foundation

struct MouseReport: Sendable, Equatable {
    var buttons: MouseButtons = []
    var dX: Int8 = 0
    var dY: Int8 = 0
    var wheel: Int8 = 0

    static let zero = MouseReport()

    var data: Data {
        Data([
            buttons.rawValue,
            UInt8(bitPattern: dX),
            UInt8(bitPattern: dY),
            UInt8(bitPattern: wheel)
        ])
    }
}

struct MouseButtons: OptionSet, Sendable, Equatable {
    let rawValue: UInt8
    static let left = MouseButtons(rawValue: 1 << 0)
    static let right = MouseButtons(rawValue: 1 << 1)
    static let middle = MouseButtons(rawValue: 1 << 2)
}

struct KeyboardReport: Sendable, Equatable {
    var modifiers: KeyboardModifiers = []
    var keys: [Keycode] = []

    static let zero = KeyboardReport()

    var data: Data {
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes[0] = modifiers.rawValue
        // bytes[1] reserved
        for (i, key) in keys.prefix(6).enumerated() {
            bytes[2 + i] = key.rawValue
        }
        return Data(bytes)
    }
}

struct KeyboardModifiers: OptionSet, Sendable, Equatable {
    let rawValue: UInt8
    static let leftCtrl = KeyboardModifiers(rawValue: 1 << 0)
    static let leftShift = KeyboardModifiers(rawValue: 1 << 1)
    static let leftAlt = KeyboardModifiers(rawValue: 1 << 2)
    static let leftGUI = KeyboardModifiers(rawValue: 1 << 3)
    static let rightCtrl = KeyboardModifiers(rawValue: 1 << 4)
    static let rightShift = KeyboardModifiers(rawValue: 1 << 5)
    static let rightAlt = KeyboardModifiers(rawValue: 1 << 6)
    static let rightGUI = KeyboardModifiers(rawValue: 1 << 7)
}

struct KeyboardLEDs: OptionSet, Sendable, Equatable {
    let rawValue: UInt8
    static let numLock = KeyboardLEDs(rawValue: 1 << 0)
    static let capsLock = KeyboardLEDs(rawValue: 1 << 1)
    static let scrollLock = KeyboardLEDs(rawValue: 1 << 2)
    static let compose = KeyboardLEDs(rawValue: 1 << 3)
    static let kana = KeyboardLEDs(rawValue: 1 << 4)

    init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    init(byte: UInt8) {
        rawValue = byte & 0x1F
    }
}

/// USB HID usage page 0x07
enum Keycode: UInt8, Sendable, Equatable, Hashable {
    case a = 0x04, b, c, d, e, f, g, h, i, j, k, l, m
    case n, o, p, q, r, s, t, u, v, w, x, y, z
    case digit1 = 0x1E, digit2, digit3, digit4, digit5, digit6, digit7, digit8, digit9, digit0
    case `return` = 0x28
    case escape = 0x29
    case backspace = 0x2A
    case tab = 0x2B
    case space = 0x2C
    case minus = 0x2D
    case equal = 0x2E
    case leftBracket = 0x2F
    case rightBracket = 0x30
    case backslash = 0x31
    case semicolon = 0x33
    case quote = 0x34
    case grave = 0x35
    case comma = 0x36
    case period = 0x37
    case slash = 0x38
    case capsLock = 0x39
    case f1 = 0x3A, f2, f3, f4, f5, f6, f7, f8, f9, f10, f11, f12
    case printScreen = 0x46
    case insert = 0x49
    case home = 0x4A
    case pageUp = 0x4B
    case delete = 0x4C
    case end = 0x4D
    case pageDown = 0x4E
    case rightArrow = 0x4F
    case leftArrow = 0x50
    case downArrow = 0x51
    case upArrow = 0x52
}

struct SystemControlReport: Sendable, Equatable {
    var actions: SystemActions = []

    static let zero = SystemControlReport()

    var data: Data {
        Data([actions.rawValue])
    }
}

struct SystemActions: OptionSet, Sendable, Equatable {
    let rawValue: UInt8
    static let powerDown = SystemActions(rawValue: 1 << 0)
    static let sleep = SystemActions(rawValue: 1 << 1)
    static let coldRestart = SystemActions(rawValue: 1 << 2)
    static let displayToggle = SystemActions(rawValue: 1 << 3)
    static let displayLCDAutoscale = SystemActions(rawValue: 1 << 4)
    static let mainMenu = SystemActions(rawValue: 1 << 5)
    static let appMenu = SystemActions(rawValue: 1 << 6)
    static let displayBrightnessDecrement = SystemActions(rawValue: 1 << 7)
}

/// consumer report (5 bytes)
struct ConsumerReport: Sendable, Equatable {
    var key: ConsumerKey = .none
    var acUsageA: UInt8 = 0
    var acUsageB: UInt8 = 0
    var sub: UInt8 = 0

    static let zero = ConsumerReport()

    var data: Data {
        let raw = key.rawValue
        return Data([
            UInt8(raw & 0xFF),
            UInt8(raw >> 8),
            acUsageA,
            acUsageB,
            sub
        ])
    }
}

/// USB HID usage page 0x0C
enum ConsumerKey: UInt16, Sendable, Equatable {
    case none = 0x0000
    case playPause = 0x00CD
    case scanNext = 0x00B5
    case scanPrev = 0x00B6
    case stop = 0x00B7
    case rewind = 0x00B4
    case fastForward = 0x00B3
    case mute = 0x00E2
    case volumeUp = 0x00E9
    case volumeDown = 0x00EA
    case channelUp = 0x009C
    case channelDown = 0x009D
    case closedCaption = 0x0061
    case menu = 0x0040
    case menuPick = 0x0041
    case menuUp = 0x0042
    case menuDown = 0x0043
    case menuLeft = 0x0044
    case menuRight = 0x0045
    case power = 0x0030
}

extension ConsumerReport {
    static let acHome = ConsumerReport(acUsageB: 0x23)
    static let acBack = ConsumerReport(acUsageB: 0x24)
}

// MARK: - Racing & rally wheel gamepad (SPEC §5.2 & §5.3)

/// One fixed-length 16-byte gamepad/joystick input report: the whole controller state
/// travels in a single BLE notification (within the 20-byte default ATT MTU), so
/// 16-bit steering, analog brake/gas/handbrake, and 16 buttons can be asserted at the
/// same time (SPEC §5.2 C, §5.3 A).
///
/// Field order and widths match the appended Report ID 7 block of
/// `HIDProfile.reportMapData`: `buttons` (`UInt16`, 2 bytes, Button 1..16) +
/// four signed 16-bit axes (`lx`, `ly`, `rx`, `ry` in `-32767...32767`, 8 bytes) +
/// three unsigned 16-bit triggers/slider (`lt`, `rt`, `slider` in `0...32767`, 6 bytes) =
/// exactly 16 bytes, little-endian, byte-aligned.
///
/// `data` carries NO leading Report ID byte: every HOGP path sends the bare report
/// payload on its own Report characteristic and the Report ID is carried by that
/// characteristic's Report Reference descriptor (`HIDProfile.reportReference`,
/// value `id.descriptor(.input)` = `[7, 1]`), exactly like the existing reports.
struct GamepadReport: Sendable, Equatable {
    static let byteCount = 16
    static let axisMin: Int16 = -32767
    static let axisMax: Int16 = 32767
    static let triggerMax: UInt16 = 32767

    var buttons: GamepadButtons = []
    /// Left stick X (`X 0x30`): steering, derived from the recentered gyro baseline.
    var lx: Int16 = 0
    /// Left stick Y (`Y 0x31`): unused, stays neutral 0.
    var ly: Int16 = 0
    /// Right stick X (`Rx 0x33`): Screamer floating free-surface drag (SPEC §5.2 I).
    var rx: Int16 = 0
    /// Right stick Y (`Ry 0x34`): unused, stays neutral 0.
    var ry: Int16 = 0
    /// Analog brake (`Z 0x32`): LT, `0...32767`.
    var lt: UInt16 = 0
    /// Analog gas (`Rz 0x35`): RT, `0...32767`.
    var rt: UInt16 = 0
    /// Analog handbrake (`Slider 0x36`): `0...32767` (SPEC §5.3 A).
    var slider: UInt16 = 0

    static let zero = GamepadReport()
    static let neutral = GamepadReport()

    var data: Data {
        var bytes = [UInt8]()
        bytes.reserveCapacity(Self.byteCount)
        Self.appendLE(buttons.rawValue, to: &bytes)
        Self.appendLE(UInt16(bitPattern: Self.clampSigned(lx)), to: &bytes)
        Self.appendLE(UInt16(bitPattern: Self.clampSigned(ly)), to: &bytes)
        Self.appendLE(UInt16(bitPattern: Self.clampSigned(rx)), to: &bytes)
        Self.appendLE(UInt16(bitPattern: Self.clampSigned(ry)), to: &bytes)
        Self.appendLE(Self.clampUnsigned(lt), to: &bytes)
        Self.appendLE(Self.clampUnsigned(rt), to: &bytes)
        Self.appendLE(Self.clampUnsigned(slider), to: &bytes)
        return Data(bytes)
    }

    private static func appendLE(_ value: UInt16, to bytes: inout [UInt8]) {
        bytes.append(UInt8(value & 0xFF))
        bytes.append(UInt8((value >> 8) & 0xFF))
    }

    /// Signed axes use the `-32767 ... 32767` logical range declared by the report map
    /// (symmetric around 0 and HID 1.11 compliant): every value is clamped before send.
    static func clampSigned(_ value: Int16) -> Int16 {
        max(axisMin, min(axisMax, value))
    }

    /// Unsigned triggers and slider use the `0 ... 32767` logical range declared by the
    /// report map (`0x15 0x00, 0x26 0xFF 0x7F`): every value is clamped before send.
    static func clampUnsigned(_ value: UInt16) -> UInt16 {
        min(triggerMax, value)
    }
}

/// Gamepad buttons, 16 independent bits (`Button 1..16`, SPEC §5.2 J & §5.3 A/D).
/// Bits 0–2 remain Screamer's A/B/X; bits 3–10 carry the 1-to-1 rally wheel controls.
struct GamepadButtons: OptionSet, Sendable, Equatable {
    let rawValue: UInt16
    // Screamer racing ability buttons (SPEC §5.2 J)
    static let a = GamepadButtons(rawValue: 1 << 0)          // Button 1
    static let b = GamepadButtons(rawValue: 1 << 1)          // Button 2
    static let x = GamepadButtons(rawValue: 1 << 2)          // Button 3
    // Rally steering wheel controls (SPEC §5.3 D)
    static let shiftDown = GamepadButtons(rawValue: 1 << 3)  // Button 4
    static let shiftUp = GamepadButtons(rawValue: 1 << 4)    // Button 5
    static let resetCar = GamepadButtons(rawValue: 1 << 5)   // Button 6
    static let camera = GamepadButtons(rawValue: 1 << 6)     // Button 7
    static let wipers = GamepadButtons(rawValue: 1 << 7)     // Button 8
    static let lights = GamepadButtons(rawValue: 1 << 8)     // Button 9
    static let menu = GamepadButtons(rawValue: 1 << 9)       // Button 10
    static let clutch = GamepadButtons(rawValue: 1 << 10)    // Button 11
}

/// Which analog trigger a control drives: brake → LT (`Z`), gas → RT (`Rz`) (SPEC §5.2 J).
enum GamepadTrigger: String, Sendable {
    case brake
    case gas
}

/// SPEC §5.2 E: the gamepad is one latest-current-state-wins channel, kept
/// deliberately separate from the relative `pendingMouse*` accumulators (replaying
/// queued absolute stick positions would move Windows backwards). A state produced
/// while the stack cannot accept a notification *replaces* the older pending state;
/// exactly one newest state is ever held, never a queue and never a replay.
struct GamepadPendingState: Sendable, Equatable {
    var data: Data?

    /// Record the newest state that could not be sent right now.
    mutating func replace(_ newest: Data) {
        data = newest
    }

    /// Take the pending state for one re-send attempt on `peripheralManagerIsReady`.
    mutating func take() -> Data? {
        defer { data = nil }
        return data
    }

    /// SPEC §5.2 E: take only while the transport is still ready. Another report's drain
    /// inside the same `peripheralManagerIsReadyToUpdateSubscribers` callback can already have
    /// cleared readiness, so consuming the state then would silently drop the newest state.
    mutating func take(ifReady ready: Bool) -> Data? {
        guard ready else { return nil }
        return take()
    }
}
