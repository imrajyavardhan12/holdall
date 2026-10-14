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
