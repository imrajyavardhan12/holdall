import ShelfCore
import Testing

@Suite("ItemFilter")
struct ItemFilterTests {
    private let names = [
        "Invoice 2026 Q1.pdf",
        "Café Menu.png",
        "Screenshot 2026-03-01.png",
        "Quarterly Report.docx",
        "invoice-notes.txt",
    ]

    @Test func emptyOrWhitespaceQueryReturnsAllItemsInOrder() {
        #expect(!ItemFilter.isActive(""))
        #expect(!ItemFilter.isActive("   \t\n "))
        #expect(ItemFilter.filter(names, query: "", name: \.self) == names)
        #expect(ItemFilter.filter(names, query: "   ", name: \.self) == names)
    }

    @Test func singleTermMatchesCaseAndDiacriticInsensitively() {
        #expect(ItemFilter.isActive("cafe"))
        #expect(ItemFilter.filter(names, query: "cafe", name: \.self) == ["Café Menu.png"])
        #expect(
            ItemFilter.filter(names, query: "INVOICE", name: \.self) == [
                "Invoice 2026 Q1.pdf", "invoice-notes.txt",
            ])
    }

    @Test func multipleTermsRequireEveryTermInAnyOrder() {
        #expect(ItemFilter.filter(names, query: "pdf inv", name: \.self) == ["Invoice 2026 Q1.pdf"])
        #expect(ItemFilter.filter(names, query: "2026 png", name: \.self) == ["Screenshot 2026-03-01.png"])
        #expect(ItemFilter.filter(names, query: "2026 docx", name: \.self).isEmpty)
    }

    @Test func preservesCallerSortOrder() {
        let reversed = Array(names.reversed())
        #expect(
            ItemFilter.filter(reversed, query: "2026", name: \.self) == [
                "Screenshot 2026-03-01.png", "Invoice 2026 Q1.pdf",
            ])
    }
}
