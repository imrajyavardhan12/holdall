import Foundation
import Network

/// Decides which URLs Holdall may fetch on its own initiative (link previews).
///
/// Preview fetching follows URLs chosen by web pages (`og:image`, icons, redirects), so it must never
/// reach the user's local network or machine: routers, NAS admin pages, services on `localhost`.
/// Only public `http`/`https` hosts pass. Host names are checked twice: syntactically here, and by
/// resolving them with ``hostResolvesToPublicAddresses(_:)`` before connecting.
public enum NetworkPolicy {
    /// Whether `url` may be fetched, judging by its scheme and host alone.
    public static func isAllowedPreviewURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
            let rawHost = url.host(percentEncoded: false), !rawHost.isEmpty
        else { return false }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]")).lowercased()

        if let address = IPv4Address(host) {
            return isPublic(address)
        }
        if let address = IPv6Address(host) {
            return isPublic(address)
        }
        return !isBlockedHostName(host)
    }

    /// Resolves `host` and reports whether every address it maps to is public.
    ///
    /// Blocks until resolution finishes; call it off the main thread. A host that fails to resolve
    /// is reported as not public.
    public static func hostResolvesToPublicAddresses(_ host: String) -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        var results: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, nil, &hints, &results) == 0, let first = results else { return false }
        defer { freeaddrinfo(results) }

        var sawAddress = false
        var cursor: UnsafeMutablePointer<addrinfo>? = first
        while let entry = cursor {
            defer { cursor = entry.pointee.ai_next }
            guard let socketAddress = entry.pointee.ai_addr else { continue }
            switch Int32(socketAddress.pointee.sa_family) {
            case AF_INET:
                let address = socketAddress.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                guard let ipv4 = IPv4Address(withUnsafeBytes(of: address) { Data($0) }), isPublic(ipv4) else {
                    return false
                }
                sawAddress = true
            case AF_INET6:
                let address = socketAddress.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
                    $0.pointee.sin6_addr
                }
                guard let ipv6 = IPv6Address(withUnsafeBytes(of: address) { Data($0) }), isPublic(ipv6) else {
                    return false
                }
                sawAddress = true
            default:
                continue
            }
        }
        return sawAddress
    }

    /// Whether `address`, an IPv4 or IPv6 literal such as a connection's peer, is public.
    /// Anything that is not an address literal is reported as not public, including legacy IPv4
    /// shorthand such as `8.8.8`, which `IPv4Address` would otherwise expand.
    public static func isPublicAddress(_ address: String) -> Bool {
        let isDottedQuad = address.split(separator: ".", omittingEmptySubsequences: false).count == 4
        if isDottedQuad, let ipv4 = IPv4Address(address) { return isPublic(ipv4) }
        if let ipv6 = IPv6Address(address) { return isPublic(ipv6) }
        return false
    }

    // MARK: Rules

    /// Names that only make sense on a local network or this machine.
    static func isBlockedHostName(_ host: String) -> Bool {
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        // Single-label names ("router", "nas", "2130706433") are local by definition.
        guard name.contains(".") else { return true }
        let localSuffixes = [".localhost", ".local", ".internal", ".lan", ".home", ".home.arpa", ".corp", ".intranet"]
        return name == "localhost" || localSuffixes.contains { name.hasSuffix($0) }
    }

    static func isPublic(_ address: IPv4Address) -> Bool {
        let b = [UInt8](address.rawValue)
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (0, _), (10, _), (127, _): return false  // "this network", private, loopback
        case (100, 64...127): return false  // carrier-grade NAT
        case (169, 254): return false  // link-local
        case (172, 16...31): return false  // private
        case (192, 88) where b[2] == 99: return false  // deprecated 6to4 relay anycast
        case (192, 168): return false  // private
        case (192, 0) where b[2] == 0 || b[2] == 2: return false  // IETF protocol assignments, TEST-NET-1
        case (198, 18...19): return false  // benchmarking
        case (198, 51) where b[2] == 100: return false  // TEST-NET-2
        case (203, 0) where b[2] == 113: return false  // TEST-NET-3
        case (224...255, _): return false  // multicast, reserved, broadcast
        default: return true
        }
    }

    /// IPv6 is judged by allow-list: only global unicast (`2000::/3`) can be public, minus the
    /// special-purpose blocks inside it. Ranges outside `2000::/3` (unspecified, loopback, discard
    /// `100::/64`, IPv4-compatible, unique local, link-local, deprecated site-local `fec0::/10`,
    /// multicast, unallocated space) are rejected without being listed. Two forms outside it carry a
    /// routable IPv4 address and are judged by that address instead: IPv4-mapped and well-known NAT64,
    /// which DNS64 networks return for IPv4-only sites.
    static func isPublic(_ address: IPv6Address) -> Bool {
        let b = [UInt8](address.rawValue)
        guard b.count == 16 else { return false }

        let isMapped = b[0..<10].allSatisfy { $0 == 0 } && b[10] == 0xFF && b[11] == 0xFF
        let isNAT64 = b[0] == 0x00 && b[1] == 0x64 && b[2] == 0xFF && b[3] == 0x9B && b[4..<12].allSatisfy { $0 == 0 }
        if isMapped || isNAT64 {
            guard let embedded = IPv4Address(Data(b[12..<16])) else { return false }
            return isPublic(embedded)
        }

        guard b[0] & 0xE0 == 0x20 else { return false }  // outside global unicast 2000::/3
        return !blockedGlobalIPv6.contains { matches(b, prefix: $0.prefix, length: $0.length) }
    }

    /// Special-purpose blocks inside `2000::/3` that never host public web pages.
    private static let blockedGlobalIPv6: [(prefix: [UInt8], length: Int)] = [
        ([0x20, 0x01, 0x00], 23),  // IETF protocol assignments 2001::/23, including Teredo 2001::/32
        ([0x20, 0x01, 0x0D, 0xB8], 32),  // documentation 2001:db8::/32
        ([0x20, 0x02], 16),  // 6to4 2002::/16, which tunnels to an embedded IPv4 address
        ([0x3F, 0xFF, 0x00], 20),  // documentation 3fff::/20
    ]

    /// Whether the first `length` bits of `bytes` equal those of `prefix`.
    private static func matches(_ bytes: [UInt8], prefix: [UInt8], length: Int) -> Bool {
        (0..<length).allSatisfy { bit in
            let mask = UInt8(0x80) >> (bit % 8)
            return bytes[bit / 8] & mask == prefix[bit / 8] & mask
        }
    }
}
