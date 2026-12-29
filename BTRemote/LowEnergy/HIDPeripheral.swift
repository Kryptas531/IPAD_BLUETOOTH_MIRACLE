import Combine
import CoreBluetooth
import os
import SwiftUI

/// HID-over-GATT peripheral engine
@MainActor
final class HIDPeripheral: NSObject, ObservableObject {
    @Published private(set) var state: CBManagerState = .unknown
    @Published private(set) var isAdvertising = false
    @Published private(set) var isHIDServiceAdded = false
    /// central identifier: the set of characteristic UUIDs it is currently subscribed to
    @Published private(set) var subscribedCentrals: [UUID: Set<CBUUID>] = [:]
    /// broadcasts skip inactive hosts
    @Published private(set) var inactiveCentrals: Set<UUID> = []
    @Published private(set) var connectedCentrals: Set<UUID> = []
    /// SPEC §5.2 L: the central IDs that are subscribed to the *gamepad* Report
    /// characteristic (Report ID 7). `subscribedCentrals` cannot answer that question,
    /// because every report characteristic shares the same 0x2A4D `HIDProfile.report`
    /// UUID and is only distinguished by its Report Reference descriptor, so the racing
    /// destination is tracked on its own.
    @Published private(set) var gamepadSubscribedCentrals: Set<UUID> = []
    @Published private(set) var keyboardSubscribedCentrals: Set<UUID> = []
    @Published private(set) var keyboardLEDs: KeyboardLEDs = []
    @Published private(set) var lastError: String?
    @Published private(set) var batteryLevel: UInt8 = 100
    let performanceMetrics = PerformanceMetrics()

    private var subscriptions = HIDSubscriptionLedger<CBUUID>()
    private var centralObjects: [UUID: CBCentral] = [:]

    var advertiseLocalName: String = UserDefaults.standard.string(forKey: AppSettings.advertisedNameKey) ?? L10n.Bluetooth.advertisedName

    private let log = Logger(subsystem: "io.github.jqssun.btremote", category: "HIDPeripheral")
    private var pManager: CBPeripheralManager?
    private var batteryServiceObj: CBMutableService?
    private var deviceInfoServiceObj: CBMutableService?
    private var hidServiceObj: CBMutableService?
    private var isHIDServiceAllowed = false
    private var isReadyToSendNotification = true

    private var charsByReportID: [UInt8: CBMutableCharacteristic] = [:]
    private var bootMouseInputChar: CBMutableCharacteristic?
    private var bootKeyboardInputChar: CBMutableCharacteristic?
    private var bootKeyboardOutputChar: CBMutableCharacteristic?
    private var batteryLevelChar: CBMutableCharacteristic?
    private var serviceChangedObj: CBMutableService?
    private var serviceChangedArmed = false
    private static let serviceChangedGrace: UInt64 = 2_000_000_000

    /// last-sent payloads for reads and new subscriptions
    private var cachedReports: [UInt8: Data] = [
        ReportID.mouse.rawValue: MouseReport.zero.data,
        ReportID.systemControl.rawValue: SystemControlReport.zero.data,
        ReportID.consumerControl.rawValue: ConsumerReport.zero.data,
        // SPEC §5.2 F: a host that reads the gamepad before the first send reads neutral.
        ReportID.gamepad.rawValue: GamepadReport.zero.data
    ]

    private enum KeyboardPath { case report, boot }

    private struct KeyboardDelivery {
        let data: Data
        var pending = true
    }

    // Only keyboard subscribers have state here. Report and Boot can be subscribed,
    // backpressured or unsubscribed independently, even for the same central.
    private var keyboardStates: [KeyboardPath: [UUID: KeyboardDelivery]] = [:]
    private var keyboardRetryPath: KeyboardPath = .report
    private var pendingBroadcast: (Data, CBMutableCharacteristic)?
    /// SPEC §5.2 E: one latest-wins gamepad state, deliberately separate from the
    /// relative `pendingMouse*` accumulators and from `pendingBroadcast`, so a mouse
    /// or keyboard report can never overwrite a pending gamepad state (and back).
    private var pendingGamepad = GamepadPendingState()
    private var pendingMouseDX: Int32 = 0
    private var pendingMouseDY: Int32 = 0
    private var pendingMouseWheel: Int32 = 0
    private var pendingMouseButtons: MouseButtons = []
    private var hasPendingMouse = false

    func start() {
        isHIDServiceAllowed = true
        if pManager == nil {
            pManager = CBPeripheralManager(
                delegate: self,
                queue: nil,
                options: [CBPeripheralManagerOptionShowPowerAlertKey: true]
            )
        } else if state == .poweredOn {
            if isHIDServiceAdded {
                startAdvertisingNow()
            } else {
                installServices()
            }
        }
    }

    func stop() {
        isHIDServiceAllowed = false
        pManager?.stopAdvertising()
        isAdvertising = false
    }

    func promptPowerAlert() {
        guard state != .poweredOn else { return }
        _resetForRestart()
        start()
    }

    private func _resetForRestart() {
        pManager?.stopAdvertising()
        pManager = nil
        isAdvertising = false
        isHIDServiceAdded = false
        isReadyToSendNotification = true
        pendingBroadcast = nil
        keyboardStates.removeAll()
        keyboardRetryPath = .report
        pendingGamepad = GamepadPendingState()
        // SPEC §5.2 F/L: after a radio reset the gamepad starts from neutral again, and a
        // host has to subscribe again before any racing state may be sent to it.
        gamepadSubscribedCentrals.removeAll()
        keyboardSubscribedCentrals.removeAll()
        subscriptions = HIDSubscriptionLedger()
        cachedReports[ReportID.gamepad.rawValue] = GamepadReport.zero.data
        pendingMouseDX = 0
        pendingMouseDY = 0
        pendingMouseWheel = 0
        pendingMouseButtons = []
        hasPendingMouse = false
        batteryServiceObj = nil
        deviceInfoServiceObj = nil
        hidServiceObj = nil
        serviceChangedObj = nil
        serviceChangedArmed = false
        batteryLevelChar = nil
        bootMouseInputChar = nil
        bootKeyboardInputChar = nil
        bootKeyboardOutputChar = nil
        charsByReportID.removeAll()
        subscribedCentrals.removeAll()
        inactiveCentrals.removeAll()
        connectedCentrals.removeAll()
        centralObjects.removeAll()
    }

    func sendMouse(_ report: MouseReport) {
        performanceMetrics.recordGeneratedReport()
        cachedReports[ReportID.mouse.rawValue] = report.data
        pendingMouseDX += Int32(report.dX)
        pendingMouseDY += Int32(report.dY)
        pendingMouseWheel += Int32(report.wheel)
        pendingMouseButtons = report.buttons
        if hasPendingMouse { performanceMetrics.recordCoalescedMouse() }
        hasPendingMouse = true
        performanceMetrics.setPendingMouseCount(1)
        drainPendingMouse()
    }

    func sendKeyboard(_ report: KeyboardReport) {
        guard state == .poweredOn else { return }
        let delivery = KeyboardDelivery(data: report.data)
        for path in [KeyboardPath.report, .boot] {
            guard let hosts = keyboardStates[path]?.keys else { continue }
            for host in hosts where !inactiveCentrals.contains(host) {
                keyboardStates[path]?[host] = delivery
            }
        }
        drainPendingKeyboard()
    }

    func sendConsumer(_ report: ConsumerReport) {
        broadcast(report.data, reportID: .consumerControl)
    }

    func sendSystemControl(_ report: SystemControlReport) {
        broadcast(report.data, reportID: .systemControl)
    }

    /// SPEC §5.2 E/F: the racing gamepad goes through the same `broadcast` /
    /// `updateValue` notify path as every other report, but its backpressure is
    /// latest-state-wins instead of delta accumulation.
    func sendGamepad(_ report: GamepadReport) {
        performanceMetrics.recordGeneratedReport()
        let data = report.data
        // SPEC §5.2 L: a gamepad state may only be cached when there is somebody to send it
        // to. `cachedReports` is the payload a host *reads* back, so caching a non-neutral
        // state while no central is subscribed to the gamepad characteristic would hand a
        // still-held brake/gas, ability button or RX to the next session. A central that is
        // still subscribed to keyboard/mouse is not a gamepad recipient, so nothing is
        // cached or sent in that case.
        let recipients = gamepadRecipients()
        guard let char = charsByReportID[ReportID.gamepad.rawValue] else { return }
        guard !recipients.isEmpty else { return }
        cachedReports[ReportID.gamepad.rawValue] = data
        _ = updateGamepadValue(data, for: char, recipients: recipients)
    }

    func toggleActive(_ uuid: UUID) {
        if inactiveCentrals.contains(uuid) {
            inactiveCentrals.remove(uuid)
        } else {
            inactiveCentrals.insert(uuid)
        }
    }

    func updateBatteryLevel(_ level: UInt8) {
        let clamped = min(level, 100)
        batteryLevel = clamped
        let asHIDReport = Data([clamped])
        cachedReports[ReportID.battery.rawValue] = asHIDReport
        if let batteryLevelChar { _ = updateValue(asHIDReport, for: batteryLevelChar) }
    }

    /// if host connects but never subscribes (stale GATT cache), cycle a temp service to fire Service Changed so it re-discovers
    func scheduleServiceChanged() {
        guard UserDefaults.standard.bool(forKey: AppSettings.useServiceChangedKey), !serviceChangedArmed else { return }
        serviceChangedArmed = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.serviceChangedGrace)
            self?._cycleServiceChangedIfUnsubscribed()
        }
    }

    private func _cycleServiceChangedIfUnsubscribed() {
        guard subscribedCentrals.isEmpty else { return }
        _cycleServiceChanged()
    }

    private func _cycleServiceChanged() {
        guard let pManager else { return }
        if let svc = serviceChangedObj {
            pManager.remove(svc)
            pManager.add(svc)
        } else {
            let svc = buildServiceChangedTrigger()
            serviceChangedObj = svc
            pManager.add(svc)
        }
        _trace("Service Changed cycled")
    }

    /// temp service used to perturb the GATT to trigger Service Changed
    private func buildServiceChangedTrigger() -> CBMutableService {
        let service = CBMutableService(type: CBUUID(nsuuid: UUID()), primary: true)
        service.characteristics = [
            CBMutableCharacteristic(
                type: CBUUID(nsuuid: UUID()),
                properties: [.read, .notifyEncryptionRequired],
                value: nil,
                permissions: .readEncryptionRequired
            )
        ]
        return service
    }

    private func installServices() {
        guard let pManager, !isHIDServiceAdded, batteryServiceObj == nil else { return }
        let battery = buildBatteryService()
        batteryServiceObj = battery
        pManager.add(battery)
    }

    private func buildDeviceInfoService() -> CBMutableService {
        let service = CBMutableService(type: HIDProfile.deviceInformationService, primary: true)
        service.characteristics = [
            CBMutableCharacteristic(
                type: HIDProfile.manufacturerName,
                properties: .read,
                value: HIDProfile.manufacturerNameValue,
                permissions: .readable
            ),
            CBMutableCharacteristic(
                type: HIDProfile.modelNumber,
                properties: .read,
                value: HIDProfile.modelNumberValue,
                permissions: .readable
            ),
            CBMutableCharacteristic(
                type: HIDProfile.pnpID,
                properties: .read,
                value: HIDProfile.pnpIDValue,
                permissions: .readable
            )
        ]
        return service
    }

    private func buildBatteryService() -> CBMutableService {
        let service = CBMutableService(type: HIDProfile.batteryService, primary: true)
        let level = CBMutableCharacteristic(
            type: HIDProfile.batteryLevel,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: .readEncryptionRequired
        )
        // expose battery as HID Report ID 4 too
        let reportRef = CBMutableDescriptor(
            type: HIDProfile.reportReference,
            value: NSData(data: ReportID.battery.descriptor(.input))
        )
        level.descriptors = [reportRef]
        service.characteristics = [level]
        batteryLevelChar = level
        return service
    }

    private func buildHIDService(includingBattery battery: CBMutableService?) -> CBMutableService {
        let service = CBMutableService(type: HIDProfile.hidService, primary: true)
        if let battery { service.includedServices = [battery] }

        let controlPoint = CBMutableCharacteristic(
            type: HIDProfile.hidControlPoint,
            properties: .read,
            value: nil,
            permissions: .readEncryptionRequired
        )

        let protocolMode = CBMutableCharacteristic(
            type: HIDProfile.protocolMode,
            properties: [.read, .writeWithoutResponse],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )

        let hidInfo = CBMutableCharacteristic(
            type: HIDProfile.hidInformation,
            properties: .read,
            value: HIDProfile.hidInformationValue,
            permissions: .readEncryptionRequired
        )

        let bootMouseInput = CBMutableCharacteristic(
            type: HIDProfile.bootMouseInputReport,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        let bootKbdInput = CBMutableCharacteristic(
            type: HIDProfile.bootKeyboardInputReport,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        let bootKbdOutput = CBMutableCharacteristic(
            type: HIDProfile.bootKeyboardOutputReport,
            properties: [.read, .writeWithoutResponse, .write],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )

        // links the HID report map to battery level
        let reportMap = CBMutableCharacteristic(
            type: HIDProfile.reportMap,
            properties: .read,
            value: HIDProfile.reportMapData,
            permissions: .readEncryptionRequired
        )
        reportMap.descriptors = [
            CBMutableDescriptor(
                type: HIDProfile.externalReportReference,
                value: NSData(data: HIDProfile.externalReportReferenceValue)
            )
        ]

        // report characteristic order matters
        let systemReportChar = makeReportChar(.systemControl, type: .input)
        let consumerReportChar = makeReportChar(.consumerControl, type: .input)
        let mouseReportChar = makeReportChar(.mouse, type: .input)
        let keyboardReportChar = makeReportChar(.keyboard, type: .input)
        // SPEC §5.2 F: created here, not once at launch, so the §5 "BLE advertising
        // recovery" rebuild (PR #22) reinstalls the gamepad characteristic too.
        let gamepadReportChar = makeReportChar(.gamepad, type: .input)
        let outputReportChar = CBMutableCharacteristic(
            type: HIDProfile.report,
            properties: [.read, .writeWithoutResponse, .write],
            value: nil,
            permissions: [.readEncryptionRequired, .writeEncryptionRequired]
        )
        outputReportChar.descriptors = [
            CBMutableDescriptor(
                type: HIDProfile.reportReference,
                value: NSData(data: ReportID.keyboardLEDs.descriptor(.output))
            )
        ]

        service.characteristics = [
            controlPoint,
            protocolMode,
            hidInfo,
            bootMouseInput,
            bootKbdInput,
            bootKbdOutput,
            reportMap,
            systemReportChar,
            consumerReportChar,
            mouseReportChar,
            keyboardReportChar,
            gamepadReportChar,
            outputReportChar
        ]

        bootMouseInputChar = bootMouseInput
        bootKeyboardInputChar = bootKbdInput
        bootKeyboardOutputChar = bootKbdOutput
        charsByReportID[ReportID.systemControl.rawValue] = systemReportChar
        charsByReportID[ReportID.consumerControl.rawValue] = consumerReportChar
        charsByReportID[ReportID.mouse.rawValue] = mouseReportChar
        charsByReportID[ReportID.keyboard.rawValue] = keyboardReportChar
        charsByReportID[ReportID.gamepad.rawValue] = gamepadReportChar
        charsByReportID[ReportID.keyboardLEDs.rawValue] = outputReportChar

        return service
    }

    private func makeReportChar(_ id: ReportID, type: ReportType) -> CBMutableCharacteristic {
        let char = CBMutableCharacteristic(
            type: HIDProfile.report,
            properties: [.read, .notifyEncryptionRequired],
            value: nil,
            permissions: .readEncryptionRequired
        )
        char.descriptors = [
            CBMutableDescriptor(type: HIDProfile.reportReference, value: NSData(data: id.descriptor(type)))
        ]
        return char
    }

    private func startAdvertisingNow() {
        guard let pManager, !isAdvertising else { return }
        pManager.startAdvertising([
            CBAdvertisementDataLocalNameKey: advertiseLocalName,
            // hidService must stay first if more than one service is being advertised
            CBAdvertisementDataServiceUUIDsKey: [HIDProfile.hidService]
        ])
    }

    private func broadcast(_ data: Data, reportID: ReportID) {
        cachedReports[reportID.rawValue] = data
        guard let char = charsByReportID[reportID.rawValue] else { return }
        _ = updateValue(data, for: char)
    }

    private func drainPendingMouse() {
        guard let pManager else { return }
        let recipients = activeRecipients()
        guard !recipients.isEmpty else {
            if pendingMouseDX != 0 || pendingMouseDY != 0 {
                performanceMetrics.recordLostDelta(abs(pendingMouseDX) + abs(pendingMouseDY))
            }
            hasPendingMouse = false
            pendingMouseDX = 0
            pendingMouseDY = 0
            pendingMouseWheel = 0
            performanceMetrics.setPendingMouseCount(0)
            return
        }
        guard isReadyToSendNotification else { return }
        guard let char = charsByReportID[ReportID.mouse.rawValue] ?? bootMouseInputChar else { return }

        while hasPendingMouse && isReadyToSendNotification {
            let dx = mouseChunk(pendingMouseDX)
            let dy = mouseChunk(pendingMouseDY)
            let wheel = mouseChunk(pendingMouseWheel)
            let data = MouseReport(buttons: pendingMouseButtons, dX: dx, dY: dy, wheel: wheel).data
            performanceMetrics.recordAttemptedReport()
            if pManager.updateValue(data, for: char, onSubscribedCentrals: recipients) {
                performanceMetrics.recordAcceptedReport()
                pendingMouseDX -= Int32(dx)
                pendingMouseDY -= Int32(dy)
                pendingMouseWheel -= Int32(wheel)
                if pendingMouseDX == 0, pendingMouseDY == 0, pendingMouseWheel == 0 {
                    hasPendingMouse = false
                    performanceMetrics.setPendingMouseCount(0)
                }
            } else {
                isReadyToSendNotification = false
                performanceMetrics.recordBackpressure()
            }
        }
    }

    private func mouseChunk(_ value: Int32) -> Int8 {
        Int8(max(-127, min(127, value)))
    }

    @discardableResult
    private func updateValue(_ data: Data, for char: CBMutableCharacteristic) -> Bool {
        guard let pManager else { return false }
        let recipients = activeRecipients()
        guard !recipients.isEmpty else { return false }
        if !isReadyToSendNotification {
            pendingBroadcast = (data, char)
            return false
        }
        let accepted = pManager.updateValue(data, for: char, onSubscribedCentrals: recipients)
        if !accepted {
            isReadyToSendNotification = false
            pendingBroadcast = (data, char)
        }
        return accepted
    }

    /// SPEC §5.2 E: same notify path as `updateValue`, but the rejected/backpressured
    /// state is held in its own single `pendingGamepad` slot.
    @discardableResult
    private func updateGamepadValue(_ data: Data, for char: CBMutableCharacteristic,
                                    recipients: [CBCentral]) -> Bool {
        guard let pManager else { return false }
        guard !recipients.isEmpty else { return false }
        if !isReadyToSendNotification {
            pendingGamepad.replace(data)
            return false
        }
        let accepted = pManager.updateValue(data, for: char, onSubscribedCentrals: recipients)
        if !accepted {
            isReadyToSendNotification = false
            pendingGamepad.replace(data)
        }
        return accepted
    }

    private func drainPendingKeyboard() {
        guard let pManager, state == .poweredOn, isReadyToSendNotification else { return }
        let otherPath: KeyboardPath = keyboardRetryPath == .report ? .boot : .report
        for path in [keyboardRetryPath, otherPath] {
            let char = path == .report ? charsByReportID[ReportID.keyboard.rawValue] : bootKeyboardInputChar
            guard let char, let states = keyboardStates[path] else { continue }
            let pending = states.filter { $0.value.pending && !inactiveCentrals.contains($0.key) }
            for (data, targets) in Dictionary(grouping: pending, by: { $0.value.data }) {
                let recipients = targets.compactMap { centralObjects[$0.key] }
                guard !recipients.isEmpty else { continue }
                guard pManager.updateValue(data, for: char, onSubscribedCentrals: recipients) else {
                    isReadyToSendNotification = false
                    // Resume with the rejected path, even if the other path gets new input.
                    keyboardRetryPath = path
                    return
                }
                for central in recipients {
                    keyboardStates[path]?[central.identifier]?.pending = false
                }
            }
        }
    }

    private func keyboardPath(for characteristic: CBCharacteristic, report: UInt8?) -> KeyboardPath? {
        if report == ReportID.keyboard.rawValue { return .report }
        if characteristic.uuid == HIDProfile.bootKeyboardInputReport { return .boot }
        return nil
    }

    private func drainPendingBroadcast() {
        guard let (data, char) = pendingBroadcast, let pManager else { return }
        pendingBroadcast = nil
        let recipients = activeRecipients()
        guard !recipients.isEmpty else { return }
        let accepted = pManager.updateValue(data, for: char, onSubscribedCentrals: recipients)
        if !accepted {
            isReadyToSendNotification = false
            pendingBroadcast = (data, char)
        }
    }

    private func drainPendingGamepad() {
        // SPEC §5.2 E: other pending reports drain first.
        // If any of them was rejected again, `isReadyToSendNotification` is
        // already cleared, so the gamepad must not call updateValue and must not consume its
        // one latest-wins state: the newest state stays pending for the next ready callback.
        guard let data = pendingGamepad.take(ifReady: isReadyToSendNotification) else { return }
        guard let char = charsByReportID[ReportID.gamepad.rawValue], let pManager else { return }
        let recipients = gamepadRecipients()
        guard !recipients.isEmpty else { return }
        let accepted = pManager.updateValue(data, for: char, onSubscribedCentrals: recipients)
        if !accepted {
            isReadyToSendNotification = false
            pendingGamepad.replace(data)
        }
    }

    private func _trace(_ message: @autoclosure () -> String) {
        guard UserDefaults.standard.bool(forKey: AppSettings.developerModeKey) else { return }
        let text = message()
        log.info("\(text, privacy: .public)")
    }

    private func _trackInteraction(from central: CBCentral) {
        centralObjects[central.identifier] = central
        guard !connectedCentrals.contains(central.identifier) else { return }
        connectedCentrals.insert(central.identifier)
        _trace("central tracked: \(central.identifier)")
    }

    private func activeRecipients() -> [CBCentral] {
        subscribedCentrals.keys
            .filter { !inactiveCentrals.contains($0) }
            .compactMap { centralObjects[$0] }
    }

    /// SPEC §5.2 L: the recipients of the racing report only. A central that is connected
    /// and subscribed to keyboard/mouse is deliberately not a gamepad recipient, so its
    /// presence cannot re-populate the gamepad cache.
    private func gamepadRecipients() -> [CBCentral] {
        gamepadSubscribedCentrals
            .filter { !inactiveCentrals.contains($0) }
            .compactMap { centralObjects[$0] }
    }

    private func reportID(forCharacteristic char: CBCharacteristic) -> UInt8? {
        for (id, c) in charsByReportID where c.uuid == char.uuid && c === char as AnyObject {
            return id
        }
        // fallback for restored characteristics
        if char.uuid == HIDProfile.report,
           let descriptor = (char as? CBMutableCharacteristic)?
           .descriptors?
           .first(where: { $0.uuid == HIDProfile.reportReference }),
           let value = descriptor.value as? Data,
           let id = value.first
        {
            return id
        }
        return nil
    }
}

extension HIDPeripheral: @preconcurrency CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        state = peripheral.state
        _trace("CB state -> \(peripheral.state.rawValue)")
        if peripheral.state == .poweredOn, isHIDServiceAllowed {
            if isHIDServiceAdded || batteryServiceObj != nil {
                // Bluetooth power cycle invalidates the previous GATT registration (including a
                // partially installed service chain): rebuild the peripheral manager and reinstall
                // the service chain before advertising again.
                _resetForRestart()
                start()
            } else {
                installServices()
            }
        }
        if peripheral.state != .poweredOn {
            isAdvertising = false
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?) {
        if let error {
            log.error("didAddService(\(service.uuid)) error: \(error.localizedDescription, privacy: .public)")
            lastError = error.localizedDescription
        }
        switch service.uuid {
        case HIDProfile.batteryService:
            let dis = buildDeviceInfoService()
            deviceInfoServiceObj = dis
            peripheral.add(dis)
        case HIDProfile.deviceInformationService:
            let hid = buildHIDService(includingBattery: batteryServiceObj)
            hidServiceObj = hid
            peripheral.add(hid)
        case HIDProfile.hidService:
            isHIDServiceAdded = true
            startAdvertisingNow()
        default:
            break
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error {
            isAdvertising = false
            lastError = error.localizedDescription
            log.error("startAdvertising error: \(error.localizedDescription, privacy: .public)")
        } else {
            isAdvertising = true
            _trace("advertising as \(advertiseLocalName)")
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didSubscribeTo characteristic: CBCharacteristic
    ) {
        guard peripheral === pManager else { return }
        _trackInteraction(from: central)
        peripheral.setDesiredConnectionLatency(.low, for: central)
        _trace("requested low connection latency for \(central.identifier)")
        let host = central.identifier
        let report = reportID(forCharacteristic: characteristic)
        subscriptions.subscribe(host, characteristic.uuid, report: report)
        subscribedCentrals[host] = subscriptions.uuids(for: host)
        _trace("subscribe: \(central.identifier) -> \(characteristic.uuid)")
        if let path = keyboardPath(for: characteristic, report: report) {
            if keyboardStates[path]?[host] == nil {
                keyboardStates[path, default: [:]][host] = KeyboardDelivery(data: KeyboardReport.zero.data)
                drainPendingKeyboard()
            }
            keyboardSubscribedCentrals.insert(host)
            return
        }
        // SPEC §5.2 L: track the gamepad subscription by report ID, which is the only
        // thing that distinguishes the gamepad characteristic from keyboard/mouse.
        if report == ReportID.gamepad.rawValue {
            gamepadSubscribedCentrals.insert(central.identifier)
        }
        if let id = report,
           let cached = cachedReports[id],
           let char = charsByReportID[id]
        {
            if id == ReportID.gamepad.rawValue {
                // SPEC §5.2 E: the bootstrap payload a just-subscribed host receives is a
                // gamepad state like any other, so it must go through the single latest-wins
                // slot. Sending it through generic `updateValue` would park it in the shared
                // `pendingBroadcast` slot, which a later button release or unsubscribe cannot
                // clear, and `drainPendingBroadcast()` would then replay a stale non-neutral
                // state (held pedal / ability button / RX) into the next session.
                _ = updateGamepadValue(cached, for: char, recipients: gamepadRecipients())
            } else {
                _ = updateValue(cached, for: char)
            }
        } else if characteristic.uuid == HIDProfile.bootMouseInputReport, let bootMouseInputChar {
            _ = updateValue(MouseReport.zero.data, for: bootMouseInputChar)
        } else if characteristic.uuid == HIDProfile.batteryLevel, let batteryLevelChar {
            _ = updateValue(Data([batteryLevel]), for: batteryLevelChar)
        }
    }

    func peripheralManager(
        _ peripheral: CBPeripheralManager,
        central: CBCentral,
        didUnsubscribeFrom characteristic: CBCharacteristic
    ) {
        guard peripheral === pManager else { return }
        _trace("unsubscribe: \(central.identifier) <- \(characteristic.uuid)")
        let host = central.identifier
        let report = reportID(forCharacteristic: characteristic)
        // SPEC §5.2 L: a host that stops subscribing to the gamepad must not be left
        // holding a stick, pedal or button: drop the pending state and re-seed neutral.
        // CoreBluetooth gives the peripheral role no disconnect callback at all, so this
        // unsubscribe and `_resetForRestart` are the only real link-loss signals there are.
        if report == ReportID.gamepad.rawValue {
            gamepadSubscribedCentrals.remove(central.identifier)
            pendingGamepad = GamepadPendingState()
            cachedReports[ReportID.gamepad.rawValue] = GamepadReport.zero.data
        }
        guard subscriptions.contains(host, characteristic.uuid, report: report) else { return }
        subscriptions.unsubscribe(host, characteristic.uuid, report: report)
        if let path = keyboardPath(for: characteristic, report: report) {
            keyboardStates[path]?.removeValue(forKey: host)
            if !subscriptions.contains(host, HIDProfile.report, report: ReportID.keyboard.rawValue),
               !subscriptions.contains(host, HIDProfile.bootKeyboardInputReport, report: nil)
            {
                keyboardSubscribedCentrals.remove(host)
            }
        }
        let chars = subscriptions.uuids(for: host)
        if chars.isEmpty {
            subscribedCentrals.removeValue(forKey: central.identifier)
            centralObjects.removeValue(forKey: central.identifier)
            inactiveCentrals.remove(central.identifier)
            connectedCentrals.remove(central.identifier)
            serviceChangedArmed = false
        } else {
            subscribedCentrals[central.identifier] = chars
        }
    }

    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager) {
        guard peripheral === pManager else { return }
        isReadyToSendNotification = true
        drainPendingKeyboard()
        if isReadyToSendNotification { drainPendingBroadcast() }
        drainPendingMouse()
        drainPendingGamepad()
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest) {
        _trace("read: \(request.central.identifier) -> \(request.characteristic.uuid)")
        _trackInteraction(from: request.central)
        scheduleServiceChanged()
        let value = readValue(forRequest: request)
        guard let value else {
            peripheral.respond(to: request, withResult: .invalidAttributeValueLength)
            return
        }
        guard request.offset <= value.count else {
            peripheral.respond(to: request, withResult: .invalidOffset)
            return
        }
        request.value = value.subdata(in: request.offset ..< value.count)
        peripheral.respond(to: request, withResult: .success)
    }

    private func readValue(forRequest request: CBATTRequest) -> Data? {
        switch request.characteristic.uuid {
        case HIDProfile.batteryLevel: return Data([batteryLevel])
        case HIDProfile.hidInformation: return HIDProfile.hidInformationValue
        case HIDProfile.reportMap: return HIDProfile.reportMapData
        case HIDProfile.protocolMode: return Data([0x01]) // report protocol
        case HIDProfile.manufacturerName: return HIDProfile.manufacturerNameValue
        case HIDProfile.modelNumber: return HIDProfile.modelNumberValue
        case HIDProfile.pnpID: return HIDProfile.pnpIDValue
        case HIDProfile.report:
            if let id = reportID(forCharacteristic: request.characteristic) {
                if id == ReportID.keyboard.rawValue {
                    return keyboardStates[.report]?[request.central.identifier]?.data ?? KeyboardReport.zero.data
                }
                return cachedReports[id] ?? Data()
            }
            return Data()
        case HIDProfile.bootMouseInputReport: return cachedReports[ReportID.mouse.rawValue]
        case HIDProfile.bootKeyboardInputReport:
            return keyboardStates[.boot]?[request.central.identifier]?.data ?? KeyboardReport.zero.data
        default: return Data()
        }
    }

    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveWrite requests: [CBATTRequest]) {
        for request in requests {
            _trace("write: \(request.central.identifier) -> \(request.characteristic.uuid)")
            _trackInteraction(from: request.central)
            handleWriteRequest(request)
        }
        if let first = requests.first {
            peripheral.respond(to: first, withResult: .success)
        }
    }

    private func handleWriteRequest(_ request: CBATTRequest) {
        guard let value = request.value else { return }
        switch request.characteristic.uuid {
        case HIDProfile.bootKeyboardOutputReport:
            if let byte = value.first { keyboardLEDs = KeyboardLEDs(byte: byte) }
        case HIDProfile.report:
            if reportID(forCharacteristic: request.characteristic) == ReportID.keyboardLEDs.rawValue,
               let byte = value.first
            {
                keyboardLEDs = KeyboardLEDs(byte: byte)
            }
        case HIDProfile.protocolMode, HIDProfile.hidControlPoint:
            break
        default:
            break
        }
    }
}
