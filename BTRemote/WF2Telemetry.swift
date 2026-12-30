import Foundation

#if os(iOS)
    import Darwin

    /// One unicast receive socket, only while the WF2 deck is visible and foreground.
    /// Polls without blocking; the extra byte detects oversized/truncated datagrams.
    @MainActor
    final class WF2TelemetrySocket {
        private let fd: Int32
        private var telemetry = WF2Telemetry()
        private var bytes = [UInt8](repeating: 0, count: WF2RPM.packetSize + 1)

        init?() {
            let socketFD = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard socketFD >= 0 else { return nil }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = WF2RPM.port.bigEndian
            let result = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard result == 0 else {
                Darwin.close(socketFD)
                return nil
            }
            fd = socketFD
        }

        deinit { Darwin.close(fd) }

        func sample() -> WF2RPM? {
            let now = ProcessInfo.processInfo.systemUptime
            for _ in 0..<64 {
                let count = bytes.withUnsafeMutableBytes {
                    Darwin.recv(fd, $0.baseAddress, $0.count, MSG_DONTWAIT)
                }
                if count < 0 {
                    if errno == EINTR { continue }
                    break
                }
                telemetry.receive(Array(bytes.prefix(count)), now: now)
            }
            return telemetry.rpm(at: now)
        }
    }
#endif
