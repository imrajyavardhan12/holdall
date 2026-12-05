import AppKit
import Testing

@testable import ShelfCore

@Suite("ThumbnailCache")
@MainActor
struct ThumbnailCacheTests {
    /// A thumbnail as a pile shows it on a Retina screen.
    private let side = 192

    private func picture(side: Int, bitsPerComponent: Int = 8) throws -> CGImage {
        let info: UInt32 =
            bitsPerComponent == 8
            ? CGImageAlphaInfo.premultipliedLast.rawValue
            : CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder16Little.rawValue
        let context = try #require(
            CGContext(
                data: nil, width: side, height: side, bitsPerComponent: bitsPerComponent, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info))
        return try #require(context.makeImage())
    }

    private func kept(_ count: Int, of pixels: CGImage, limit: Int) -> Int {
        let cache = ThumbnailCache(byteLimit: limit)
        for index in 0..<count {
            cache.insert(.init(image: NSImage(), isPreview: true, changed: nil), pixels: pixels, forKey: "\(index)")
        }
        return (0..<count).filter { cache.entry(forKey: "\($0)") != nil }.count
    }

    @Test func holdsWhatFits() throws {
        let pixels = try picture(side: side)
        #expect(kept(5, of: pixels, limit: pixels.bytesPerRow * pixels.height * 10) == 5)
    }

    @Test func staysWithinItsBytesHoweverManyThumbnailsPassThrough() throws {
        // Once limited only by count, this held 300 thumbnails: about 95 MB, for ones no shelf was showing.
        let pixels = try picture(side: side)
        let count = kept(1000, of: pixels, limit: pixels.bytesPerRow * pixels.height * 10)
        #expect(count > 0)
        #expect(count <= 10)
    }

    @Test func aLargerThumbnailTakesMoreRoom() throws {
        let small = try picture(side: side)
        // Twice the side is four times the bytes, so a few of them fill it.
        #expect(kept(100, of: try picture(side: side * 2), limit: small.bytesPerRow * small.height * 10) <= 2)
    }

    @Test func aDeepColourThumbnailIsChargedForWhatItHolds() throws {
        // 16 bits a component is twice the bytes of the same size in 8.
        let eight = try picture(side: side)
        let sixteen = try picture(side: side, bitsPerComponent: 16)
        let limit = eight.bytesPerRow * eight.height * 10
        #expect(kept(100, of: sixteen, limit: limit) <= 5)
    }

    @Test func theDefaultKeepsSeveralShelvesWorthOfPileThumbnails() throws {
        #expect(kept(40, of: try picture(side: side), limit: ThumbnailCache.defaultByteLimit) == 40)
    }

    @Test func aThumbnailForAnotherScreenIsAnotherEntry() {
        let retina = ThumbnailCache.key(path: "/a", side: 96, scale: 2)
        #expect(retina != ThumbnailCache.key(path: "/a", side: 96, scale: 1))
        #expect(retina != ThumbnailCache.key(path: "/b", side: 96, scale: 2))
        #expect(retina != ThumbnailCache.key(path: "/a", side: 64, scale: 2))
        #expect(retina == ThumbnailCache.key(path: "/a", side: 96, scale: 2))
    }

    @Test func keepsWhenTheFileHadChangedWhenItWasMade() throws {
        let cache = ThumbnailCache()
        let changed = Date(timeIntervalSince1970: 1000)
        cache.insert(
            .init(image: NSImage(), isPreview: false, changed: changed), pixels: try picture(side: 8), forKey: "a")
        #expect(cache.entry(forKey: "a")?.changed == changed)
        #expect(cache.entry(forKey: "a")?.isPreview == false)
    }

    @Test func anEntryCanBeRemoved() throws {
        let cache = ThumbnailCache()
        cache.insert(.init(image: NSImage(), isPreview: true, changed: nil), pixels: try picture(side: 8), forKey: "a")
        cache.removeEntry(forKey: "a")
        #expect(cache.entry(forKey: "a") == nil)
    }
}
