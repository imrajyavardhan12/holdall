import Foundation
import Testing

@testable import ShelfCore

@Suite("WatchRules")
struct WatchRulesTests {
    private func file(
        _ name: String, type: String? = nil, size: Int64? = 1000, folder: Bool = false, screenshot: Bool = false
    ) -> WatchedFile {
        WatchedFile(name: name, isDirectory: folder, size: size, contentType: type, isScreenshot: screenshot)
    }

    @Test func noCriteriaTakesEverything() {
        #expect(WatchRules.everything.matches(file("a.txt")))
        #expect(WatchRules(match: .any, criteria: []).matches(file("folder", folder: true)))
    }

    @Test func namesAreComparedIgnoringCase() {
        let invoice = file("Invoice-2026.PDF")
        #expect(WatchCriterion.name(.equals, "invoice-2026.pdf").matches(invoice))
        #expect(!WatchCriterion.name(.notEquals, "INVOICE-2026.pdf").matches(invoice))
        #expect(WatchCriterion.name(.contains, "voice").matches(invoice))
        #expect(WatchCriterion.name(.notContains, "receipt").matches(invoice))
        #expect(WatchCriterion.name(.beginsWith, "INV").matches(invoice))
        #expect(WatchCriterion.name(.endsWith, ".pdf").matches(invoice))
        #expect(!WatchCriterion.name(.endsWith, "2026").matches(invoice))
    }

    @Test func anEmptyNameTestTakesEverythingRatherThanNothing() {
        // A row just added in Settings, not yet typed into, mustn't stop the folder taking anything.
        #expect(WatchCriterion.name(.contains, "").matches(file("a.txt")))
        #expect(WatchCriterion.name(.notContains, " ").matches(file("a.txt")))
    }

    @Test func extensionsIgnoreCaseAndALeadingDot() {
        #expect(WatchCriterion.fileExtension(is: true, ".Pdf").matches(file("a.PDF")))
        #expect(WatchCriterion.fileExtension(is: true, "pdf").matches(file("a.pdf")))
        #expect(!WatchCriterion.fileExtension(is: false, "pdf").matches(file("a.pdf")))
        #expect(WatchCriterion.fileExtension(is: false, "pdf").matches(file("a.zip")))
        // Several at once, as a person types them.
        #expect(WatchCriterion.fileExtension(is: true, "jpg, png heic").matches(file("a.heic")))
        #expect(!WatchCriterion.fileExtension(is: true, "jpg, png").matches(file("a.gif")))
        #expect(WatchCriterion.fileExtension(is: true, "").matches(file("README")))
    }

    @Test func kindsFollowTheContentType() {
        #expect(FileKind(of: "public.png", isDirectory: false) == .picture)
        #expect(FileKind(of: "com.adobe.pdf", isDirectory: false) == .pdf)
        #expect(FileKind(of: "com.apple.quicktime-movie", isDirectory: false) == .video)
        #expect(FileKind(of: "public.mp3", isDirectory: false) == .audio)
        #expect(FileKind(of: "public.zip-archive", isDirectory: false) == .archive)
        #expect(FileKind(of: "public.plain-text", isDirectory: false) == .text)
        #expect(FileKind(of: "public.swift-source", isDirectory: false) == .text)
        #expect(FileKind(of: "org.openxmlformats.wordprocessingml.document", isDirectory: false) == .document)
        #expect(FileKind(of: "public.rtf", isDirectory: false) == .document)
        #expect(FileKind(of: "com.apple.application-bundle", isDirectory: true) == .application)
        #expect(FileKind(of: "public.folder", isDirectory: true) == .folder)
        #expect(FileKind(of: nil, isDirectory: true) == .folder)
        #expect(FileKind(of: nil, isDirectory: false) == nil)
        #expect(FileKind(of: "public.data", isDirectory: false) == nil)
    }

    @Test func aKindCriterionTakesOrLeavesThatKind() {
        let picture = file("a.png", type: "public.png")
        #expect(WatchCriterion.kind(is: true, .picture).matches(picture))
        #expect(!WatchCriterion.kind(is: false, .picture).matches(picture))
        #expect(!WatchCriterion.kind(is: true, .pdf).matches(picture))
        // A file of no known kind is none of them.
        #expect(WatchCriterion.kind(is: false, .pdf).matches(file("a.bin", type: "public.data")))
    }

    @Test func sizesCompareStrictlyAndAFolderHasNone() {
        #expect(WatchCriterion.size(larger: true, bytes: 999).matches(file("a", size: 1000)))
        #expect(!WatchCriterion.size(larger: true, bytes: 1000).matches(file("a", size: 1000)))
        #expect(WatchCriterion.size(larger: false, bytes: 1001).matches(file("a", size: 1000)))
        #expect(!WatchCriterion.size(larger: true, bytes: 0).matches(file("f", size: nil, folder: true)))
        #expect(!WatchCriterion.size(larger: false, bytes: .max).matches(file("f", size: nil, folder: true)))
    }

    @Test func screenshotsAreToldByTheirMark() {
        #expect(WatchCriterion.screenshot(true).matches(file("Screenshot.png", screenshot: true)))
        #expect(!WatchCriterion.screenshot(true).matches(file("Screenshot.png")))
        #expect(WatchCriterion.screenshot(false).matches(file("photo.png")))
    }

    @Test func allNeedsEveryCriterionAndAnyNeedsOne() {
        let criteria: [WatchCriterion] = [.kind(is: true, .picture), .name(.beginsWith, "IMG")]
        let photo = file("IMG_1.png", type: "public.png")
        let other = file("chart.png", type: "public.png")
        #expect(WatchRules(match: .all, criteria: criteria).matches(photo))
        #expect(!WatchRules(match: .all, criteria: criteria).matches(other))
        #expect(WatchRules(match: .any, criteria: criteria).matches(other))
        #expect(!WatchRules(match: .any, criteria: criteria).matches(file("notes.txt", type: "public.plain-text")))
    }

    @Test func screenshotRulesTakeScreenshotsOnly() {
        #expect(WatchRules.screenshots.matches(file("Screen.png", type: "public.png", screenshot: true)))
        #expect(!WatchRules.screenshots.matches(file("photo.png", type: "public.png")))
    }

    @Test func rulesSurviveEncoding() throws {
        let rules = WatchRules(
            match: .any,
            criteria: [
                .name(.contains, "x"), .fileExtension(is: false, "tmp"), .kind(is: true, .video),
                .size(larger: true, bytes: 5_000_000), .screenshot(true),
            ])
        let decoded = try JSONDecoder().decode(WatchRules.self, from: JSONEncoder().encode(rules))
        #expect(decoded == rules)
    }

    @Test func eachFieldHasACriterionToStartFrom() {
        for field in WatchCriterion.Field.allCases {
            #expect(WatchCriterion.starting(field).field == field)
        }
    }
}

@Suite("WatchedFile")
struct WatchedFileTests {
    @Test func aFileIsReadFromTheDisk() throws {
        let scratch = try TemporaryDirectory()
        let url = try scratch.makeFile(named: "notes.txt", contents: "hello")
        let read = try #require(WatchedFile.read(url))
        #expect(read.name == "notes.txt")
        #expect(read.size == 5)
        #expect(!read.isDirectory)
        #expect(read.contentType == "public.plain-text")
        #expect(!read.isScreenshot)
    }

    @Test func aScreenshotIsToldByItsMark() throws {
        let scratch = try TemporaryDirectory()
        let url = try scratch.makeFile(named: "Shot.png")
        // What macOS writes on a screenshot: the Spotlight attribute, a binary property list of `true`.
        let value = try PropertyListSerialization.data(fromPropertyList: true, format: .binary, options: 0)
        let set = value.withUnsafeBytes { bytes in
            setxattr(url.path, WatchedFile.screenshotAttribute, bytes.baseAddress, value.count, 0, 0)
        }
        #expect(set == 0)
        #expect(WatchedFile.read(url)?.isScreenshot == true)
    }

    @Test func aFolderHasNoSizeAndAMissingFileNothing() throws {
        let scratch = try TemporaryDirectory()
        let folder = scratch.url.appendingPathComponent("Inner")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let read = try #require(WatchedFile.read(folder))
        #expect(read.isDirectory)
        #expect(read.size == nil)
        #expect(WatchedFile.read(scratch.url.appendingPathComponent("gone.txt")) == nil)
    }
}
