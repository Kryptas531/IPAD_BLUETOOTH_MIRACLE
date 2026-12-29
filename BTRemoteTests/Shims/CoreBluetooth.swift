// Linux test double for the public API used by HIDPeripheral. No retry logic lives here.
@_exported import Foundation

public final class CBUUID: Hashable {
    private let value: String
    public init(string: String) { value = string }
    public init(nsuuid: UUID) { value = nsuuid.uuidString }
    public static func == (lhs: CBUUID, rhs: CBUUID) -> Bool { lhs.value == rhs.value }
    public func hash(into hasher: inout Hasher) { hasher.combine(value) }
}

public let CBPeripheralManagerOptionShowPowerAlertKey = "ShowPowerAlert"
public let CBAdvertisementDataLocalNameKey = "LocalName"
public let CBAdvertisementDataServiceUUIDsKey = "ServiceUUIDs"

public enum CBManagerState: Int { case unknown, poweredOff, poweredOn }
public enum CBConnectionLatency { case low }
public enum CBATTError { case success, invalidOffset, invalidAttributeValueLength }

public struct CBAttributeOptions: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let read = Self(rawValue: 1)
    public static let readable = Self(rawValue: 2)
    public static let readEncryptionRequired = Self(rawValue: 4)
    public static let writeEncryptionRequired = Self(rawValue: 8)
    public static let writeWithoutResponse = Self(rawValue: 16)
    public static let write = Self(rawValue: 32)
    public static let notifyEncryptionRequired = Self(rawValue: 64)
}

public final class CBCentral {
    public let identifier = UUID()
    public init() {}
}

public class CBCharacteristic {
    public let uuid: CBUUID
    init(_ uuid: CBUUID) { self.uuid = uuid }
}

public final class CBMutableCharacteristic: CBCharacteristic {
    public var descriptors: [CBMutableDescriptor]?
    public init(type: CBUUID, properties: CBAttributeOptions, value: Data?, permissions: CBAttributeOptions) {
        super.init(type)
    }
}

public final class CBMutableDescriptor {
    public let uuid: CBUUID
    public let value: Any?
    public init(type: CBUUID, value: Any?) { (uuid, self.value) = (type, value) }
}

public class CBService {
    public let uuid: CBUUID
    init(_ uuid: CBUUID) { self.uuid = uuid }
}

public final class CBMutableService: CBService {
    public var characteristics: [CBMutableCharacteristic]?
    public var includedServices: [CBMutableService]?
    public init(type: CBUUID, primary: Bool) { super.init(type) }
}

public final class CBATTRequest {
    public let central: CBCentral
    public let characteristic: CBCharacteristic
    public let offset = 0
    public var value: Data?
    public init(central: CBCentral, characteristic: CBCharacteristic) {
        (self.central, self.characteristic) = (central, characteristic)
    }
}

public protocol CBPeripheralManagerDelegate: AnyObject {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager)
    func peripheralManager(_ peripheral: CBPeripheralManager, didAdd service: CBService, error: Error?)
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didSubscribeTo characteristic: CBCharacteristic)
    func peripheralManager(_ peripheral: CBPeripheralManager, central: CBCentral, didUnsubscribeFrom characteristic: CBCharacteristic)
    func peripheralManagerIsReady(toUpdateSubscribers peripheral: CBPeripheralManager)
    func peripheralManager(_ peripheral: CBPeripheralManager, didReceiveRead request: CBATTRequest)
}

@MainActor
public final class CBPeripheralManager {
    public static private(set) var latest: CBPeripheralManager?
    public weak var delegate: CBPeripheralManagerDelegate?
    public var state: CBManagerState = .poweredOn
    public private(set) var services: [CBMutableService] = []
    public var transmit: (Data, CBMutableCharacteristic, [CBCentral]) -> Bool = { _, _, _ in true }

    public init(delegate: CBPeripheralManagerDelegate?, queue: DispatchQueue?, options: [String: Any]?) {
        self.delegate = delegate
        Self.latest = self
    }
    public func add(_ service: CBMutableService) {
        services.append(service)
        delegate?.peripheralManager(self, didAdd: service, error: nil)
    }
    public func remove(_ service: CBMutableService) { services.removeAll { $0 === service } }
    public func startAdvertising(_ fields: [String: Any]?) {}
    public func stopAdvertising() {}
    public func setDesiredConnectionLatency(_ latency: CBConnectionLatency, for central: CBCentral) {}
    public func respond(to request: CBATTRequest, withResult result: CBATTError) {}
    public func updateValue(_ value: Data, for characteristic: CBMutableCharacteristic,
                            onSubscribedCentrals centrals: [CBCentral]?) -> Bool {
        transmit(value, characteristic, centrals ?? [])
    }
}
