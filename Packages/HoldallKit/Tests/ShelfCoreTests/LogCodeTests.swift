import Foundation
import Testing

@testable import ShelfCore

@Suite("LogCode")
struct LogCodeTests {
    private struct Named: LocalizedError {
        var errorDescription: String? { "“Holiday.jpg” couldn’t be copied" }
    }

    private enum Reason: Error {
        case first
        case second(String)
    }

    @Test func givesDomainAndCodeNeverTheDescription() {
        let cocoa = CocoaError(.fileWriteNoPermission, userInfo: [NSFilePathErrorKey: "/Users/someone/Holiday.jpg"])
        #expect(cocoa.logCode == "NSCocoaErrorDomain 513")
        #expect(POSIXError(.ENOENT).logCode == "NSPOSIXErrorDomain 2")
        #expect(!Named().logCode.contains("Holiday"))
        #expect(!Reason.second("Holiday.jpg").logCode.contains("Holiday"))
        #expect(Reason.first.logCode != Reason.second("x").logCode)
    }
}
