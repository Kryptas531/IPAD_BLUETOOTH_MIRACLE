#!/usr/bin/env bash
# Run the production HIDPeripheral against deterministic Linux SDK substitutes.
# Optional argument: another revision's unmodified HIDPeripheral.swift, for a red run.
set -euo pipefail
cd "$(dirname "$0")/.."
source_file=${1:-BTRemote/LowEnergy/HIDPeripheral.swift}
swiftc=${SWIFTC:-swiftc}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT
cat > "$out/Exports.swift" <<'SWIFT'
@_exported import Foundation
SWIFT
cat > "$out/Combine.swift" <<'SWIFT'
public protocol ObservableObject: AnyObject {}
@propertyWrapper public struct Published<Value> {
    public var wrappedValue: Value
    public init(wrappedValue: Value) { self.wrappedValue = wrappedValue }
}
SWIFT
cat > "$out/QuartzCore.swift" <<'SWIFT'
import Foundation
public func CACurrentMediaTime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
SWIFT
cat > "$out/os.swift" <<'SWIFT'
public struct LogMessage: ExpressibleByStringInterpolation {
    public enum Privacy { case `public` }
    public init(stringLiteral: String) {}
    public init(stringInterpolation: StringInterpolation) {}
    public struct StringInterpolation: StringInterpolationProtocol {
        public init(literalCapacity: Int, interpolationCount: Int) {}
        public func appendLiteral(_ text: String) {}
        public func appendInterpolation<T>(_ value: T, privacy: Privacy) {}
        public func appendInterpolation<T>(_ value: T) {}
    }
}
public struct Logger {
    public init(subsystem: String, category: String) {}
    public func info(_ message: LogMessage) {}
    public func error(_ message: LogMessage) {}
}
SWIFT
cat > "$out/AppSupport.swift" <<'SWIFT'
enum AppSettings {
    static let advertisedNameKey = "HID_TEST_ADVERTISED_NAME"
    static let developerModeKey = "HID_TEST_DEVELOPER_MODE"
    static let useServiceChangedKey = "HID_TEST_USE_SERVICE_CHANGED"
}
enum L10n {
    enum Bluetooth { static let advertisedName = "HID test" }
}
SWIFT
for name in SwiftUI CoreGraphics; do
    "$swiftc" -swift-version 6 -emit-module -module-name "$name" \
        -emit-module-path "$out/$name.swiftmodule" "$out/Exports.swift"
done
"$swiftc" -swift-version 6 -emit-library -emit-module -module-name CoreBluetooth \
    -o "$out/libCoreBluetooth.so" BTRemoteTests/Shims/CoreBluetooth.swift
for name in Combine QuartzCore os; do
    "$swiftc" -swift-version 6 -emit-library -emit-module -module-name "$name" \
        -o "$out/lib$name.so" "$out/$name.swift"
done
"$swiftc" -swift-version 6 -I "$out" -L "$out" -lCoreBluetooth -lCombine -lQuartzCore -los \
    "$source_file" BTRemote/LowEnergy/{HIDReports,HIDProfile}.swift BTRemote/PerformanceMetrics.swift \
    "$out/AppSupport.swift" BTRemoteTests/KeyboardBackpressureTests.swift -o "$out/keyboard-tests"
LD_LIBRARY_PATH="$out${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$out/keyboard-tests"
