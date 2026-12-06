import Foundation
import Testing

@testable import ShelfCore

@Suite("ShelfAction")
struct ShelfActionTests {
    private func subject(
        owned: Bool = false, onShelf: Bool = true, text: Bool = false, link: Bool = false, app: Bool = false
    ) -> ActionSubject {
        ActionSubject(isOwned: owned, isOnShelf: onShelf, isText: text, isLink: link, isApp: app)
    }

    @Test func nothingSelectedOffersNothing() {
        for action in ShelfAction.catalog(savedFolders: [UUID()]) {
            #expect(ActionAvailability.of(action, for: []) == .hidden)
        }
    }

    @Test func subjectFactsComeFromTheName() {
        let text = ActionSubject(url: URL(fileURLWithPath: "/a/Notes.txt"), isOwned: true, isOnShelf: true)
        #expect(text.isText && !text.isLink && !text.isApp)
        let link = ActionSubject(url: URL(fileURLWithPath: "/a/Apple.webloc"), isOwned: true, isOnShelf: true)
        #expect(link.isLink && !link.isText)
        let app = ActionSubject(
            url: URL(fileURLWithPath: "/Applications/Calculator.app"), isOwned: false, isOnShelf: true)
        #expect(app.isApp)
        let picture = ActionSubject(url: URL(fileURLWithPath: "/a/b.png"), isOwned: false, isOnShelf: true)
        #expect(!picture.isText && !picture.isLink && !picture.isApp && picture.isImage && !picture.isPDF)
        let pdf = ActionSubject(url: URL(fileURLWithPath: "/a/doc.pdf"), isOwned: false, isOnShelf: true)
        #expect(pdf.isPDF && !pdf.isImage)
    }

    @Test func imageAndPDFActionsApplyOnlyToMatchingKinds() {
        let png = ActionSubject(url: URL(fileURLWithPath: "/a/pic.png"), isOwned: false, isOnShelf: true)
        let jpg = ActionSubject(url: URL(fileURLWithPath: "/a/pic.jpg"), isOwned: false, isOnShelf: true)
        let pdf = ActionSubject(url: URL(fileURLWithPath: "/a/doc.pdf"), isOwned: false, isOnShelf: true)
        let txt = ActionSubject(url: URL(fileURLWithPath: "/a/note.txt"), isOwned: false, isOnShelf: true)

        #expect(ActionAvailability.of(.extractText, for: [txt]) == .hidden)
        #expect(ActionAvailability.of(.extractText, for: [txt, png]) == .available(eligible: [1], skipped: []))
        #expect(ActionAvailability.of(.stripMetadata, for: [png]).isAvailable)
        #expect(ActionAvailability.of(.compressImage, for: [png]).isAvailable)
        #expect(ActionAvailability.of(.compressImage, for: [txt]) == .hidden)
        #expect(ActionAvailability.of(.resizeImage(.half), for: [png]).isAvailable)
        #expect(ActionAvailability.of(.resizeImage(.max1280), for: [txt]) == .hidden)
        #expect(ShelfAction(storageKey: ShelfAction.resizeImage(.max1920).storageKey) == .resizeImage(.max1920))
        #expect(ShelfAction(storageKey: ShelfAction.compressImage.storageKey) == .compressImage)
        #expect(ActionAvailability.of(.imagesToPDF, for: [png, jpg]).isAvailable)
        // Converting a PNG to PNG is hidden; converting to JPEG or HEIC is offered.
        #expect(ActionAvailability.of(.convertImage(.png), for: [png]) == .hidden)
        #expect(ActionAvailability.of(.convertImage(.jpeg), for: [png]).isAvailable)
        #expect(ActionAvailability.of(.convertImage(.png), for: [png, jpg]) == .available(eligible: [1], skipped: []))
        // Merging PDFs requires at least two PDFs; password-protecting works on one or more.
        #expect(ActionAvailability.of(.mergePDFs, for: [pdf]) == .hidden)
        #expect(ActionAvailability.of(.mergePDFs, for: [pdf, txt, pdf]) == .available(eligible: [0, 2], skipped: []))
        #expect(ActionAvailability.of(.protectPDF, for: [txt]) == .hidden)
        #expect(ActionAvailability.of(.protectPDF, for: [pdf]).isAvailable)
        #expect(ShelfAction(storageKey: ShelfAction.protectPDF.storageKey) == .protectPDF)
    }

    @Test func renameIsForOneItemHoldallMade() {
        #expect(ActionAvailability.of(.rename, for: [subject(owned: true)]).isAvailable)
        #expect(ActionAvailability.of(.rename, for: [subject()]) == .refused(ActionAvailability.renameReason))
        #expect(ActionAvailability.of(.rename, for: [subject(owned: true), subject(owned: true)]) == .hidden)
        #expect(ActionAvailability.of(.rename, for: [subject(owned: true, onShelf: false)]) == .hidden)
    }

    @Test func batchRenameIsForMultipleShelfItemsWithOwnedFiles() {
        #expect(ActionAvailability.of(.batchRename, for: [subject(owned: true)]) == .hidden)
        #expect(
            ActionAvailability.of(
                .batchRename, for: [subject(owned: true, onShelf: false), subject(owned: true, onShelf: false)])
                == .hidden)
        #expect(
            ActionAvailability.of(.batchRename, for: [subject(), subject()])
                == .refused(ActionAvailability.renameReason))
        #expect(
            ActionAvailability.of(.batchRename, for: [subject(owned: true), subject(), subject(owned: true)])
                == .available(eligible: [0, 2], skipped: [.init(index: 1, reason: ActionAvailability.renameReason)]))
        #expect(ShelfAction(storageKey: ShelfAction.batchRename.storageKey) == .batchRename)
    }

    @Test func actionsThatChangeTheShelfNeedItemsOnIt() {
        let inFolder = [subject(onShelf: false)]
        #expect(ActionAvailability.of(.moveToNewShelf, for: inFolder) == .hidden)
        #expect(ActionAvailability.of(.moveToNewShelf, for: [subject(onShelf: true)]).isAvailable)
        #expect(ActionAvailability.of(.removeFromShelf, for: inFolder) == .hidden)
        #expect(ActionAvailability.of(.moveToTrash, for: inFolder) == .hidden)
        #expect(ActionAvailability.of(.move(to: .choose), for: inFolder) == .hidden)
        // Copying out of an opened folder changes nothing on the shelf.
        #expect(ActionAvailability.of(.copy(to: .choose), for: inFolder).isAvailable)
        #expect(ActionAvailability.of(.copyPath, for: inFolder).isAvailable)
        #expect(ActionAvailability.of(.compress, for: inFolder).isAvailable)
    }

    @Test func copyTextTakesTextAndLinksOnly() {
        #expect(ActionAvailability.of(.copyText, for: [subject(), subject()]) == .hidden)
        #expect(
            ActionAvailability.of(.copyText, for: [subject(), subject(text: true), subject(link: true)])
                == .available(eligible: [1, 2], skipped: []))
    }

    @Test func appsAreSkippedForCopyAndMove() {
        let reason = ActionAvailability.programReason
        #expect(ActionAvailability.of(.copy(to: .choose), for: [subject(app: true)]) == .refused(reason))
        #expect(
            ActionAvailability.of(.move(to: .saved(UUID())), for: [subject(), subject(app: true)])
                == .available(eligible: [0], skipped: [.init(index: 1, reason: reason)]))
        // Compressing an app is fine: the archive is a document.
        #expect(ActionAvailability.of(.compress, for: [subject(app: true)]).isAvailable)
    }

    @Test func catalogListsSavedFoldersAfterTheChoosers() {
        let a = UUID()
        let b = UUID()
        let catalog = ShelfAction.catalog(savedFolders: [a, b])
        let copyChoose = catalog.firstIndex(of: .copy(to: .choose))!
        #expect(catalog[copyChoose + 1] == .copy(to: .saved(a)))
        #expect(catalog[copyChoose + 2] == .copy(to: .saved(b)))
        #expect(catalog.contains(.move(to: .saved(b))))
        #expect(Set(catalog).count == catalog.count)
        let names = [a: "Desktop"]
        #expect(ShelfAction.copy(to: .saved(a)).title { names[$0] } == "Copy to “Desktop”")
        #expect(ShelfAction.move(to: .saved(b)).title { names[$0] } == "Move to “Folder”")
    }
}

@Suite("ActionSearch")
struct ActionSearchTests {
    private let candidates: [ActionSearch.Candidate<String>] = ShelfAction.catalog().map { action in
        .init(id: action.title { _ in nil }, title: action.title { _ in nil }, keywords: action.keywords)
    }

    private func rank(_ query: String, recent: [String] = []) -> [String] {
        ActionSearch.rank(query, candidates, recent: recent)
    }

    @Test func nothingTypedKeepsTheOrder() {
        #expect(rank("") == candidates.map(\.id))
        #expect(rank("  ") == candidates.map(\.id))
    }

    @Test func aTitlesStartComesFirst() {
        #expect(rank("co").prefix(3) == ["Copy Path", "Copy Text", "Compress"])
        #expect(rank("move").first == "Move to Folder…")
    }

    @Test func wordStartsInitialsKeywordsAndLettersInOrderMatch() {
        #expect(rank("trash").first == "Move to Trash")
        #expect(rank("cp").first == "Copy Path")
        #expect(rank("zip") == ["Compress"])
        #expect(rank("ql").first == "Quick Look")
        #expect(rank("finder").first == "Show in Finder")
        #expect(rank("xyz").isEmpty)
    }

    @Test func caseAndAccentsDontMatter() {
        #expect(rank("COMPRÉSS") == ["Compress"])
    }

    @Test func recentUseBreaksTies() {
        #expect(rank("copy").prefix(2) == ["Copy Path", "Copy Text"])
        #expect(rank("copy", recent: ["Copy Text"]).prefix(2) == ["Copy Text", "Copy Path"])
    }
}

@Suite("FileNaming")
struct FileNamingTests {
    @Test func numbersBeforeTheExtension() {
        let taken: Set = ["Report.pdf", "Report 2.pdf"]
        #expect(FileNaming.unoccupied("Report.pdf") { taken.contains($0) } == "Report 3.pdf")
        #expect(FileNaming.unoccupied("Free.pdf") { taken.contains($0) } == "Free.pdf")
    }

    @Test func foldersAndDotFilesHaveNoExtension() {
        #expect(FileNaming.unoccupied("Photos") { $0 == "Photos" } == "Photos 2")
        #expect(FileNaming.unoccupied(".env") { $0 == ".env" } == ".env 2")
        #expect(FileNaming.unoccupied("archive.tar.gz") { $0 == "archive.tar.gz" } == "archive.tar 2.gz")
    }
}

@Suite("ActionReport")
struct ActionReportTests {
    @Test func everythingDone() {
        let report = ActionReport(verb: "Moved", place: "to the Trash", outcomes: [.done(nil), .done(nil)])
        #expect(report == ActionReport(verb: "Moved", place: "to the Trash", outcomes: [.done(nil), .done(nil)]))
        #expect(report.message == "Moved 2 items to the Trash")
        #expect(!report.isPartial)
        #expect(ActionReport(verb: "Copied", outcomes: [.done(nil)]).message == "Copied 1 item")
    }

    @Test func whatWasntDoneSaysWhy() {
        let report = ActionReport(
            verb: "Copied", place: "to “Desktop”",
            outcomes: [.done(nil), .skipped("A"), .failed("B"), .skipped("A")])
        #expect(report.isPartial)
        #expect(report.message == "Copied 1 of 4 items to “Desktop”. 3 not: A (and other reasons)")
        let stopped = ActionReport(verb: "Moved", outcomes: [.done(nil), .stopped])
        #expect(stopped.message == "Moved 1 of 2 items. Stopped")
    }
}
