// Execute with run-keyboard-backpressure.sh; HIDPeripheral is production code.
import CoreBluetooth
import Foundation
import Glibc

@MainActor
private final class Link {
    struct Delivery {
        let characteristic: CBMutableCharacteristic
        let data: Data
        let hosts: Set<UUID>
    }

    let hid = HIDPeripheral()
    private(set) var attempts: [Delivery] = []
    private(set) var accepted: [Delivery] = []
    var capacity = Int.max

    var radio: CBPeripheralManager { CBPeripheralManager.latest! }
    var report: CBMutableCharacteristic {
        characteristics.first {
            $0.descriptors?.contains {
                $0.uuid == HIDProfile.reportReference && ($0.value as? Data)?.first == ReportID.keyboard.rawValue
            } == true
        }!
    }
    var boot: CBMutableCharacteristic {
        characteristics.first { $0.uuid == HIDProfile.bootKeyboardInputReport }!
    }
    private var characteristics: [CBMutableCharacteristic] {
        radio.services.first { $0.uuid == HIDProfile.hidService }!.characteristics!
    }
    var keyboardAttempts: [Delivery] { attempts.filter { $0.characteristic === report || $0.characteristic === boot } }
    var keyboardAccepted: [Delivery] { accepted.filter { $0.characteristic === report || $0.characteristic === boot } }

    init() {
        hid.start()
        attachRadio()
    }

    func attachRadio() {
        radio.transmit = { [unowned self] data, characteristic, centrals in
            let delivery = Delivery(characteristic: characteristic, data: data, hosts: Set(centrals.map(\.identifier)))
            attempts.append(delivery)
            guard capacity > 0 else { return false }
            capacity -= 1
            accepted.append(delivery)
            return true
        }
        hid.peripheralManagerDidUpdateState(radio)
    }

    func subscribe(_ host: CBCentral, _ path: CBMutableCharacteristic) {
        hid.peripheralManager(radio, central: host, didSubscribeTo: path)
    }

    func unsubscribe(_ host: CBCentral, _ path: CBMutableCharacteristic) {
        hid.peripheralManager(radio, central: host, didUnsubscribeFrom: path)
    }

    func ready(_ capacity: Int = .max) {
        self.capacity = capacity
        hid.peripheralManagerIsReady(toUpdateSubscribers: radio)
    }

    func read(_ host: CBCentral, _ path: CBMutableCharacteristic) -> Data? {
        let request = CBATTRequest(central: host, characteristic: path)
        hid.peripheralManager(radio, didReceiveRead: request)
        return request.value
    }

    func clearTrace() {
        attempts.removeAll()
        accepted.removeAll()
    }
}

@main @MainActor
private struct KeyboardBackpressureTests {
    private static var checks = 0
    private static var failures = 0
    private static let held = KeyboardReport(keys: [.q])
    private static let released = KeyboardReport.zero.data

    private static func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        guard !condition() else { return }
        failures += 1
        print("FAIL: \(message)")
    }

    static func main() {
        releaseSurvivesBothPathsWithoutUnrelatedTraffic()
        releaseSurvivesOverload()
        unsubscribeOnlyAffectsThatPathAndHost()
        resetDiscardsOldSession()
        if failures > 0 {
            print("KeyboardBackpressureTests: \(failures) of \(checks) checks failed")
            exit(EXIT_FAILURE)
        }
        print("KeyboardBackpressureTests: all \(checks) checks passed")
    }

    private static func releaseSurvivesBothPathsWithoutUnrelatedTraffic() {
        let link = Link()
        let host = CBCentral()
        link.subscribe(host, link.report)
        link.subscribe(host, link.boot)
        link.hid.sendKeyboard(held)
        link.clearTrace()

        link.capacity = 0
        link.hid.sendKeyboard(.zero)
        link.ready()
        expect(link.keyboardAccepted.count == 2 && link.keyboardAccepted.allSatisfy { $0.data == released },
               "Report and Boot each retain the release even without unrelated traffic")
    }

    private static func releaseSurvivesOverload() {
        let link = Link()
        let reportHost = CBCentral()
        let bootHost = CBCentral()
        link.subscribe(reportHost, link.report)
        link.subscribe(bootHost, link.boot)
        link.clearTrace()
        link.hid.sendKeyboard(held)
        expect(link.keyboardAccepted.count == 2 && link.keyboardAccepted.allSatisfy { $0.data == held.data },
               "precondition: a held key was delivered on both paths")
        link.clearTrace()

        link.capacity = 0
        link.hid.sendKeyboard(.zero)
        link.hid.sendConsumer(ConsumerReport(key: .playPause))
        link.ready(0)
        link.hid.updateBatteryLevel(73)
        link.ready(0)
        expect(link.keyboardAttempts.filter { $0.data == released }.count == 3,
               "keyboard release is attempted on each of two consecutive rejected readiness callbacks")
        expect(link.accepted.isEmpty, "nothing was accepted during repeated overload")

        link.ready(1)
        expect(link.keyboardAccepted.count == 1, "one keyboard path can succeed while the other is still blocked")
        link.ready(0)
        link.hid.sendSystemControl(.zero)
        link.ready()
        let reports = link.keyboardAccepted.filter { $0.characteristic === link.report }
        let boots = link.keyboardAccepted.filter { $0.characteristic === link.boot }
        expect(reports.count == 1 && reports.first?.data == released && reports.first?.hosts == [reportHost.identifier],
               "Report release survives other traffic and reaches only the Report subscriber once")
        expect(boots.count == 1 && boots.first?.data == released && boots.first?.hosts == [bootHost.identifier],
               "Boot release survives other traffic and reaches only the Boot subscriber once")
        expect(link.accepted.count > link.keyboardAccepted.count, "unrelated notifications can still drain")
        link.ready()
        expect(link.keyboardAccepted.count == 2, "an empty readiness callback does not replay either release")
    }

    private static func unsubscribeOnlyAffectsThatPathAndHost() {
        let link = Link()
        let reconnecting = CBCentral()
        let remaining = CBCentral()
        link.subscribe(reconnecting, link.report)
        link.subscribe(reconnecting, link.boot)
        link.subscribe(remaining, link.report)

        link.capacity = 0
        link.hid.sendKeyboard(KeyboardReport(keys: [.e]))
        link.hid.sendKeyboard(held)
        link.unsubscribe(reconnecting, link.report)
        link.subscribe(reconnecting, link.report)
        link.clearTrace()
        link.ready()

        let reports = link.keyboardAccepted.filter { $0.characteristic === link.report }
        let boots = link.keyboardAccepted.filter { $0.characteristic === link.boot }
        expect(reports.contains { $0.data == released && $0.hosts == [reconnecting.identifier] },
               "re-subscribed Report receives neutral, not its previous held key")
        expect(reports.contains { $0.data == held.data && $0.hosts == [remaining.identifier] },
               "other Report subscriber retains its latest pending key")
        expect(boots.count == 1 && boots.first?.data == held.data && boots.first?.hosts == [reconnecting.identifier],
               "Report unsubscribe does not clear that host's pending Boot state")
        expect(link.keyboardAccepted.count == 3, "obsolete keyboard state does not replay")
        expect(link.read(reconnecting, link.report) == released && link.read(remaining, link.report) == held.data
            && link.read(reconnecting, link.boot) == held.data,
               "fresh Report read is neutral without clearing other active keyboard state")

        link.capacity = 0
        link.hid.sendKeyboard(KeyboardReport(keys: [.e]))
        link.unsubscribe(reconnecting, link.boot)
        link.clearTrace()
        link.ready()
        expect(link.keyboardAccepted.count == 1 && link.keyboardAccepted.first?.characteristic === link.report
            && link.keyboardAccepted.first?.hosts == [reconnecting.identifier, remaining.identifier],
               "unsubscribed Boot state is discarded even while the same host remains on Report")
    }

    private static func resetDiscardsOldSession() {
        let link = Link()
        let host = CBCentral()
        link.subscribe(host, link.report)
        link.subscribe(host, link.boot)
        link.capacity = 0
        link.hid.sendKeyboard(held)

        let oldRadio = link.radio
        oldRadio.state = .poweredOff
        link.hid.peripheralManagerDidUpdateState(oldRadio)
        oldRadio.state = .poweredOn
        link.hid.peripheralManagerDidUpdateState(oldRadio)
        expect(link.radio !== oldRadio, "precondition: power cycle rebuilds the GATT service on a new manager")
        link.attachRadio()

        link.capacity = 1
        link.clearTrace()
        link.subscribe(host, link.report)
        link.subscribe(host, link.boot)
        expect(link.read(host, link.report) == released && link.read(host, link.boot) == released,
               "Report and Boot reads start neutral after reset")
        link.capacity = 3
        link.hid.peripheralManagerIsReady(toUpdateSubscribers: oldRadio)
        expect(link.keyboardAccepted.count == 1, "old manager cannot drain the new manager's pending state")
        link.ready()
        expect(link.keyboardAccepted.count == 2 && link.keyboardAccepted.allSatisfy { $0.data == released },
               "new manager drains only fresh neutral bootstraps, never the old held key")
    }
}
