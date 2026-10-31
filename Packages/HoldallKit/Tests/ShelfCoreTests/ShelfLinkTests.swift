import Foundation
import Testing

@testable import ShelfCore

@Suite("ShelfLink")
struct ShelfLinkTests {
    private func parse(_ string: String, scheme: String = "holdall") -> Result<ShelfCommand, ShelfLink.Refusal> {
        guard let url = URL(string: string) else {
            Issue.record("Not a URL: \(string)")
            return .failure(.malformed)
        }
        return ShelfLink.parse(url, scheme: scheme)
    }

    private let shelfID = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    // MARK: Commands

    @Test func newAndReopen() {
        #expect(parse("holdall://new") == .success(.newShelf))
        #expect(parse("holdall://new/") == .success(.newShelf))
        #expect(parse("holdall://reopen") == .success(.reopenLastShelf))
    }

    @Test func commandsAndSchemeIgnoreCase() {
        #expect(parse("holdall://NEW") == .success(.newShelf))
        #expect(parse("HOLDALL://Reopen") == .success(.reopenLastShelf))
    }

    @Test func showByNameOrID() {
        #expect(parse("holdall://show?name=Invoices") == .success(.showPinned(ShelfReference(name: "Invoices"))))
        #expect(
            parse("holdall://show?id=\(shelfID.uuidString)") == .success(.showPinned(ShelfReference(id: shelfID))))
        #expect(
            parse("holdall://show?id=\(shelfID.uuidString.lowercased())&name=Invoices")
                == .success(.showPinned(ShelfReference(id: shelfID, name: "Invoices"))))
    }

    @Test func namesAreDecodedAndTidiedAsShelfNamesAre() {
        #expect(
            parse("holdall://show?name=%20Tax%0A2026%20") == .success(.showPinned(ShelfReference(name: "Tax 2026"))))
        // `+` is a plus sign, not a space.
        #expect(parse("holdall://show?name=A+B") == .success(.showPinned(ShelfReference(name: "A+B"))))
    }

    @Test func showNeedsAShelf() {
        #expect(parse("holdall://show") == .failure(.missing("name or id")))
        #expect(parse("holdall://show?name=%20%20") == .failure(.emptyName))
        #expect(parse("holdall://show?id=not-a-uuid") == .failure(.invalidID))
    }

    @Test func addText() {
        #expect(parse("holdall://add?text=Hello%2C%20world") == .success(.add(.text("Hello, world"), toPinned: nil)))
    }

    @Test func textIsKeptAsSent() {
        // Leading spaces and line breaks are the sender's: only the check for emptiness trims.
        #expect(parse("holdall://add?text=%20a%0Ab") == .success(.add(.text(" a\nb"), toPinned: nil)))
    }

    @Test func addLinks() {
        let one = URL(string: "https://example.com/a?b=c")!
        let two = URL(string: "http://example.org")!
        #expect(
            parse("holdall://add?url=https%3A%2F%2Fexample.com%2Fa%3Fb%3Dc&url=http://example.org")
                == .success(.add(.webLinks([one, two]), toPinned: nil)))
    }

    @Test func addToAPinnedShelfByItsID() {
        #expect(
            parse("holdall://add?text=x&id=\(shelfID.uuidString)")
                == .success(.add(.text("x"), toPinned: shelfID)))
        #expect(parse("holdall://add?text=x&id=42") == .failure(.invalidID))
    }

    @Test func addingToAPinnedShelfByNameIsRefused() {
        // A name is easy to guess; the id only Copy Link gives out. Refused rather than ignored, which would open a
        // new shelf instead of the one meant.
        #expect(parse("holdall://add?text=x&shelf=Invoices") == .failure(.addingByName))
        #expect(parse("holdall://add?text=x&name=Invoices") == .failure(.addingByName))
        #expect(parse("holdall://add?text=x&id=\(shelfID.uuidString)&shelf=Invoices") == .failure(.addingByName))
        #expect(parse("holdall://add?text=x&shelf=") == .failure(.addingByName))
    }

    // MARK: Refusals

    @Test func onlyItsOwnScheme() {
        #expect(parse("holdall://new", scheme: "holdall-debug") == .failure(.wrongScheme))
        #expect(parse("https://new") == .failure(.wrongScheme))
        #expect(parse("holdall-debug://new", scheme: "holdall-debug") == .success(.newShelf))
    }

    @Test func unknownOrMissingCommandsAreRefused() {
        #expect(parse("holdall://close") == .failure(.unknownCommand))
        #expect(parse("holdall://") == .failure(.unknownCommand))
        #expect(parse("holdall:new") == .failure(.unknownCommand))
        #expect(parse("holdall://new%20shelf") == .failure(.unknownCommand))
    }

    @Test func pathsUsersAndPortsAreRefused() {
        #expect(parse("holdall://add/Users/me/secret.txt") == .failure(.malformed))
        #expect(parse("holdall:///new") == .failure(.unknownCommand))
        #expect(parse("holdall://me@new") == .failure(.malformed))
        #expect(parse("holdall://new:80") == .failure(.malformed))
    }

    @Test func aParameterGivenTwiceIsRefused() {
        #expect(parse("holdall://add?text=a&text=b") == .failure(.repeated("text")))
        #expect(parse("holdall://show?name=a&name=b") == .failure(.repeated("name")))
        #expect(parse("holdall://show?id=\(shelfID)&id=\(shelfID)") == .failure(.repeated("id")))
        #expect(parse("holdall://add?text=a&id=\(shelfID)&id=\(shelfID)") == .failure(.repeated("id")))
    }

    @Test func escapesThatArentTextAreRefused() {
        // Bytes that aren't UTF-8, in a value or in a parameter's name (even one this version doesn't know).
        #expect(parse("holdall://add?text=x&shelf=%E2%28") == .failure(.malformed))
        #expect(parse("holdall://add?text=%FF") == .failure(.malformed))
        #expect(parse("holdall://new?%C3=1") == .failure(.malformed))
        // An escaped percent sign is fine.
        #expect(parse("holdall://add?text=100%25") == .success(.add(.text("100%"), toPinned: nil)))
    }

    @Test func foundationRepairsMalformedEscapesBeforeTheyArrive() {
        // No URL holds a broken escape: Swift's parser reads a stray `%` as a percent sign, and Core Foundation's
        // (as Launch Services may use) makes no URL at all. Either way the link means what it now says.
        #expect(URL(string: "holdall://add?text=%ZZ")?.absoluteString == "holdall://add?text=%25ZZ")
        #expect(CFURLCreateWithString(nil, "holdall://add?text=%ZZ" as CFString, nil) == nil)
        #expect(parse("holdall://add?text=%ZZ") == .success(.add(.text("%ZZ"), toPinned: nil)))
    }

    @Test func unknownParametersAreIgnored() {
        #expect(parse("holdall://new?color=red") == .success(.newShelf))
        #expect(parse("holdall://add?text=a&Text=b") == .success(.add(.text("a"), toPinned: nil)))
    }

    @Test func addTakesOneKindOfContent() {
        #expect(parse("holdall://add") == .failure(.missing("text or url")))
        #expect(parse("holdall://add?text=a&url=https://example.com") == .failure(.textAndLinks))
    }

    @Test func emptyTextIsRefused() {
        #expect(parse("holdall://add?text") == .failure(.emptyText))
        #expect(parse("holdall://add?text=") == .failure(.emptyText))
        #expect(parse("holdall://add?text=%20%0A%09") == .failure(.emptyText))
    }

    @Test func textIsBounded() {
        let longest = String(repeating: "a", count: ShelfLink.maximumTextLength)
        #expect(parse("holdall://add?text=\(longest)") == .success(.add(.text(longest), toPinned: nil)))
        #expect(parse("holdall://add?text=\(longest)a") == .failure(.textTooLong))
    }

    @Test func textIsCountedInCharacters() {
        // "é" as `e` and a combining accent is one character, three bytes.
        let accented = String(repeating: "e%CC%81", count: ShelfLink.maximumTextLength)
        guard case .success(.add(.text(let text), toPinned: nil)) = parse("holdall://add?text=\(accented)") else {
            Issue.record("Refused")
            return
        }
        #expect(text.count == ShelfLink.maximumTextLength)
    }

    @Test func onlyWebLinks() {
        #expect(parse("holdall://add?url=file:///Users/me/secret.txt") == .failure(.invalidLink))
        #expect(parse("holdall://add?url=javascript:alert(1)") == .failure(.invalidLink))
        #expect(parse("holdall://add?url=https://") == .failure(.invalidLink))
        #expect(parse("holdall://add?url=example.com") == .failure(.invalidLink))
        #expect(parse("holdall://add?url=") == .failure(.invalidLink))
        #expect(parse("holdall://add?url=holdall://new") == .failure(.invalidLink))
        // One bad link refuses the lot, rather than adding some of what was sent.
        #expect(parse("holdall://add?url=https://example.com&url=file:///etc/hosts") == .failure(.invalidLink))
    }

    @Test func linksAreBounded() {
        let many = (0..<ShelfLink.maximumLinkCount).map { "url=https://example.com/\($0)" }
        guard
            case .success(.add(.webLinks(let urls), toPinned: nil)) = parse(
                "holdall://add?\(many.joined(separator: "&"))")
        else {
            Issue.record("Refused")
            return
        }
        #expect(urls.count == ShelfLink.maximumLinkCount)
        let tooMany = many + ["url=https://example.com/more"]
        #expect(parse("holdall://add?\(tooMany.joined(separator: "&"))") == .failure(.tooManyLinks))

        let prefix = "https://example.com/"
        let longest = prefix + String(repeating: "a", count: ShelfLink.maximumLinkLength - prefix.count)
        #expect(
            parse("holdall://add?url=\(longest)") == .success(.add(.webLinks([URL(string: longest)!]), toPinned: nil)))
        #expect(parse("holdall://add?url=\(longest)a") == .failure(.invalidLink))
    }

    @Test func overlongLinksAreRefusedBeforeParsing() {
        let filler = String(repeating: "a", count: ShelfLink.maximumLength)
        #expect(parse("holdall://new?x=\(filler)") == .failure(.tooLong))
    }

    @Test func refusalsDescribeThemselvesWithoutContent() {
        #expect(ShelfLink.Refusal.repeated("text").description == "parameter text given more than once")
        #expect(ShelfLink.Refusal.unknownCommand.description == "unknown command")
    }

    // MARK: Copy Link

    @Test func linkToAPinnedShelfParsesBack() {
        let link = ShelfLink.showing(shelfID, scheme: "holdall")
        #expect(link.absoluteString == "holdall://show?id=\(shelfID.uuidString)")
        #expect(ShelfLink.parse(link, scheme: "holdall") == .success(.showPinned(ShelfReference(id: shelfID))))
    }
}

@Suite("ShelfReference")
struct ShelfReferenceTests {
    private let first = UUID()
    private let second = UUID()
    private let third = UUID()

    private var pinned: [(id: UUID, name: String?)] {
        [(first, "Invoices"), (second, nil), (third, "invoices")]
    }

    @Test func findsByID() {
        #expect(ShelfReference(id: second).match(in: pinned) == second)
    }

    @Test func findsByNameIgnoringCaseTheFirstPinned() {
        #expect(ShelfReference(name: "INVOICES").match(in: pinned) == first)
        #expect(ShelfReference(name: "Receipts").match(in: pinned) == nil)
    }

    @Test func idComesBeforeName() {
        #expect(ShelfReference(id: third, name: "Invoices").match(in: pinned) == third)
        // An unpinned (or unknown) id falls back to the name.
        #expect(ShelfReference(id: UUID(), name: "Invoices").match(in: pinned) == first)
        #expect(ShelfReference(id: UUID()).match(in: pinned) == nil)
    }

    @Test func namesCompareAsTidied() {
        #expect(ShelfReference(name: "  invoices ").match(in: pinned) == first)
    }
}

@Suite("LinkRateLimiter")
struct LinkRateLimiterTests {
    @Test func admitsUpToTheLimitInAWindow() {
        var limiter = LinkRateLimiter(limit: 3, window: 10)
        let admitted = (0..<5).map { limiter.admit(at: 100 + Double($0)) }
        #expect(admitted == [true, true, true, false, false])
    }

    @Test func admitsAgainOnceTheWindowHasPassed() {
        var limiter = LinkRateLimiter(limit: 2, window: 10)
        _ = limiter.admit(at: 0)
        _ = limiter.admit(at: 5)
        let early = limiter.admit(at: 9.9)
        #expect(!early)
        // The first left the window; the second hasn't.
        let afterFirst = limiter.admit(at: 10)
        #expect(afterFirst)
        let stillFull = limiter.admit(at: 14.9)
        #expect(!stillFull)
        let afterSecond = limiter.admit(at: 15)
        #expect(afterSecond)
    }

    @Test func refusedCommandsDontExtendTheWait() {
        // A flood that keeps going must not lock links out for good.
        var limiter = LinkRateLimiter(limit: 1, window: 10)
        _ = limiter.admit(at: 0)
        for time in stride(from: 1.0, to: 10, by: 1) {
            let admitted = limiter.admit(at: time)
            #expect(!admitted)
        }
        let later = limiter.admit(at: 10)
        #expect(later)
    }

    @Test func defaultsAreFiveInTenSeconds() {
        var limiter = LinkRateLimiter()
        let admitted = (0..<6).map { _ in limiter.admit(at: 0) }
        #expect(admitted == [true, true, true, true, true, false])
    }
}
