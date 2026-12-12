import Foundation
import Network

enum NetworkInfo {
    /// 이 Mac의 (루프백이 아닌) IPv4 주소 목록
    static func localIPv4Addresses() -> [(interface: String, address: String)] {
        var result: [(String, String)] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(ptr.pointee.ifa_flags)
            guard let addr = ptr.pointee.ifa_addr,
                  addr.pointee.sa_family == UInt8(AF_INET),
                  (flags & IFF_UP) != 0,
                  (flags & IFF_LOOPBACK) == 0 else { continue }

            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            let rc = getnameinfo(addr, socklen_t(addr.pointee.sa_len),
                                 &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
            guard rc == 0 else { continue }
            let ip = host.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            let name = String(cString: ptr.pointee.ifa_name)
            result.append((name, ip))
        }
        return result
    }

    /// NWEndpoint.Host를 사람이 읽을 수 있는 IP 문자열로 변환 (IPv4-mapped IPv6는 IPv4로)
    static func hostString(_ host: NWEndpoint.Host) -> String {
        switch host {
        case .ipv4(let a):
            return stripInterface("\(a)")
        case .ipv6(let a):
            if let v4 = a.asIPv4 { return stripInterface("\(v4)") }
            return stripInterface("\(a)")
        case .name(let name, _):
            return name
        @unknown default:
            return "\(host)"
        }
    }

    static func hostString(_ endpoint: NWEndpoint) -> String {
        if case let .hostPort(host, _) = endpoint { return hostString(host) }
        return "\(endpoint)"
    }

    private static func stripInterface(_ s: String) -> String {
        String(s.split(separator: "%", maxSplits: 1).first ?? Substring(s))
    }
}
