import Foundation
import Testing

@testable import ShelfCore

@Suite("NetworkPolicy")
struct NetworkPolicyTests {
    @Test(arguments: [
        "https://www.youtube.com/watch?v=1",
        "http://example.com/a.png",
        "https://8.8.8.8/icon.png",
        "https://[2606:4700:4700::1111]/x",
        "https://sub.domain.example.co.uk/x",
    ])
    func publicWebURLsAreAllowed(_ string: String) throws {
        #expect(NetworkPolicy.isAllowedPreviewURL(try #require(URL(string: string))))
    }

    @Test(arguments: [
        // Loopback, private, link-local, CGNAT, multicast, unspecified, broadcast
        "http://127.0.0.1/", "http://127.1.2.3:8080/", "http://10.0.0.1/", "http://172.16.0.1/",
        "http://172.31.255.255/", "http://192.168.1.1/admin", "http://169.254.169.254/latest/meta-data",
        "http://100.64.0.1/", "http://224.0.0.1/", "http://0.0.0.0/", "http://255.255.255.255/",
        // IPv6 loopback, unique local, link-local, IPv4-mapped private
        "http://[::1]/", "http://[fd00::1]/", "http://[fe80::1]/", "http://[::ffff:192.168.0.1]/",
        // Local names and single-label hosts, including numeric host tricks
        "http://localhost:3000/", "http://LOCALHOST/", "http://printer.local/", "http://app.localhost/",
        "http://router/", "http://2130706433/", "http://nas.lan/", "http://box.home.arpa/",
        // Non-web schemes and missing hosts
        "file:///etc/passwd", "ftp://example.com/x", "javascript:alert(1)", "https:///nohost",
    ])
    func localOrNonWebURLsAreRejected(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(!NetworkPolicy.isAllowedPreviewURL(url))
    }

    @Test func publicIPv4BoundariesAreExact() {
        #expect(!NetworkPolicy.isAllowedPreviewURL(URL(string: "http://172.16.0.0/")!))
        #expect(NetworkPolicy.isAllowedPreviewURL(URL(string: "http://172.15.255.255/")!))
        #expect(NetworkPolicy.isAllowedPreviewURL(URL(string: "http://172.32.0.0/")!))
        #expect(!NetworkPolicy.isAllowedPreviewURL(URL(string: "http://100.127.255.255/")!))
        #expect(NetworkPolicy.isAllowedPreviewURL(URL(string: "http://100.128.0.0/")!))
    }

    @Test(arguments: [
        // IPv4 special-purpose ranges beyond RFC 1918: deprecated 6to4 relay anycast
        "http://192.88.99.1/",
        // IPv6 deprecated site-local, discard-only, documentation (both prefixes), local-use NAT64
        "http://[fec0::1]/", "http://[100::1]/", "http://[2001:db8::1]/", "http://[3fff::1]/",
        "http://[64:ff9b:1::a00:1]/",
        // IPv6 forms that embed or tunnel to an IPv4 address: 6to4 (here 192.168.1.1), Teredo,
        // IPv4-compatible (deprecated), IPv4-translated
        "http://[2002:c0a8:101::1]/", "http://[2001:0:4136:e378::1]/", "http://[::192.168.1.1]/",
        "http://[::8.8.8.8]/", "http://[::ffff:0:a00:1]/",
        // Edge of the IETF protocol-assignment block 2001::/23, and space outside global unicast 2000::/3
        "http://[2001:1ff::1]/", "http://[4000::1]/", "http://[1fff::1]/",
    ])
    func specialPurposeAddressesAreRejected(_ string: String) throws {
        let url = try #require(URL(string: string))
        #expect(!NetworkPolicy.isAllowedPreviewURL(url))
    }

    @Test(arguments: [
        // Ordinary global unicast, including just past the 2001::/23 protocol-assignment block
        "https://[2001:4860:4860::8888]/", "https://[2001:200::1]/", "https://[2a00:1450:4001::1]/",
        // Public IPv4 reached through NAT64 (DNS64 networks) or written as IPv4-mapped
        "https://[64:ff9b::808:808]/", "https://[::ffff:8.8.8.8]/",
        // Neighbours of 192.88.99.0/24
        "https://192.88.98.255/", "https://192.88.100.0/",
    ])
    func publicAddressesNearSpecialRangesAreAllowed(_ string: String) throws {
        #expect(NetworkPolicy.isAllowedPreviewURL(try #require(URL(string: string))))
    }

    @Test(arguments: [
        ("8.8.8.8", true), ("2606:4700:4700::1111", true), ("64:ff9b::808:808", true),
        ("192.168.1.1", false), ("127.0.0.1", false), ("::1", false), ("fe80::1%en0", false),
        ("2002:c0a8:101::1", false), ("::ffff:10.0.0.1", false),
        // Not an address literal: fail closed
        ("", false), ("example.com", false), ("8.8.8", false), ("[2606:4700:4700::1111]", false),
    ])
    func connectedPeerAddressesAreJudgedAsLiterals(_ address: String, isPublic: Bool) {
        #expect(NetworkPolicy.isPublicAddress(address) == isPublic)
    }

    @Test func localNamesResolveToNonPublicAddresses() {
        #expect(!NetworkPolicy.hostResolvesToPublicAddresses("localhost"))
        #expect(!NetworkPolicy.hostResolvesToPublicAddresses("127.0.0.1"))
        // Legacy numeric forms that getaddrinfo accepts must still be caught after resolution.
        #expect(!NetworkPolicy.hostResolvesToPublicAddresses("0x7f.1"))
        #expect(!NetworkPolicy.hostResolvesToPublicAddresses("this-host-does-not-exist.invalid"))
    }

    @Test func publicAddressLiteralsResolveAsPublic() {
        // Literals resolve without network access.
        #expect(NetworkPolicy.hostResolvesToPublicAddresses("8.8.8.8"))
        #expect(NetworkPolicy.hostResolvesToPublicAddresses("2606:4700:4700::1111"))
    }
}
