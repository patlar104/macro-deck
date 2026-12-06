import Darwin
import Foundation

public enum LANAddressResolver {
    /// Returns the first non-loopback IPv4 LAN address (preferring en0/en1) for the QR fast-path hint.
    public static func primaryIPv4Address() -> String {
        var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddrPointer) }

        var preferred: String?
        var fallback: String?

        var current: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = current {
            let interface = ptr.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && !isLoopback, let addr = interface.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let res = getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                )
                if res == 0 {
                    let ip = hostname.withUnsafeBufferPointer { buf -> String in
                        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
                        return String(decoding: bytes, as: UTF8.self)
                    }
                    let name = String(cString: interface.ifa_name)
                    if name == "en0" || name == "en1" {
                        preferred = ip
                    } else if fallback == nil {
                        fallback = ip
                    }
                }
            }
            current = interface.ifa_next
        }

        return preferred ?? fallback ?? "127.0.0.1"
    }
}
