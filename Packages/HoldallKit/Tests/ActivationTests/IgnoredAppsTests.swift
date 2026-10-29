import Foundation
import Testing

@testable import Activation

@Suite("IgnoredApps")
struct IgnoredAppsTests {
    let figma = IgnoredApps.App(bundleID: "com.figma.Desktop", name: "Figma")
    let photoshop = IgnoredApps.App(bundleID: "com.adobe.Photoshop", name: "Adobe Photoshop")

    @Test func noAppIsIgnoredAtFirst() {
        let ignored = IgnoredApps()
        #expect(ignored.apps.isEmpty)
        #expect(!ignored.contains(bundleID: "com.figma.Desktop"))
        #expect(!ignored.contains(bundleID: nil))
    }

    @Test func anAddedAppIsIgnoredWhateverTheCase() {
        // Bundle IDs are compared without case, as Launch Services does.
        var ignored = IgnoredApps()
        ignored.add(figma)
        #expect(ignored.contains(bundleID: "com.figma.Desktop"))
        #expect(ignored.contains(bundleID: "COM.FIGMA.desktop"))
        #expect(!ignored.contains(bundleID: "com.figma.Agent"))
        // An app whose ID is unknown (a bare tool) is never ignored.
        #expect(!ignored.contains(bundleID: nil))
    }

    @Test func appsAreListedByNameOnce() {
        var ignored = IgnoredApps()
        ignored.add(figma)
        ignored.add(photoshop)
        ignored.add(IgnoredApps.App(bundleID: "COM.figma.desktop", name: "Figma Beta"))
        #expect(ignored.apps.map(\.name) == ["Adobe Photoshop", "Figma Beta"])
    }

    @Test func aRemovedAppIsNoLongerIgnored() {
        var ignored = IgnoredApps()
        ignored.add(figma)
        ignored.add(photoshop)
        ignored.remove(bundleID: "com.FIGMA.desktop")
        #expect(!ignored.contains(bundleID: figma.bundleID))
        #expect(ignored.apps == [photoshop])
    }

    // MARK: Saved format

    /// The saved format, as written: changing it needs a new version, and a way to read this one.
    @Test func readsVersionOne() throws {
        let saved =
            #"{"apps":[{"bundleID":"com.adobe.Photoshop","name":"Adobe Photoshop"},{"bundleID":"com.figma.Desktop","name":"Figma"}],"version":1}"#
        let ignored = try IgnoredApps(data: Data(saved.utf8))
        #expect(ignored.apps == [photoshop, figma])
        #expect(try String(decoding: ignored.encoded(), as: UTF8.self) == saved)
    }

    @Test func aLaterVersionIsNotRead() {
        #expect(throws: IgnoredApps.FormatError.unsupportedVersion(2)) {
            try IgnoredApps(data: Data(#"{"version":2}"#.utf8))
        }
    }

    @Test func anUnreadableListIsKeptAside() throws {
        // Through the same store as the shortcuts: never written over.
        let values = SettingStoreTests.Values()
        values.values[IgnoredApps.defaultsKey] = Data("damaged".utf8)
        let store = SettingStore<IgnoredApps>(values: values, key: IgnoredApps.defaultsKey)
        #expect(store.wasUnreadable)
        var ignored = store.value
        ignored.add(figma)
        try store.save(ignored)
        #expect(values.values[IgnoredApps.defaultsKey + ".unreadable"] as? Data == Data("damaged".utf8))
        #expect(SettingStore<IgnoredApps>(values: values, key: IgnoredApps.defaultsKey).value == ignored)
    }
}
