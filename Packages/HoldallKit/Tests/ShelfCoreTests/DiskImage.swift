import Foundation

/// A drive that can be connected and taken away. Out of Finder's sight, inside a scratch directory.
final class DiskImage {
    struct Failed: Error { let status: Int32 }

    let volume: URL
    private let image: URL

    init(in folder: URL) throws {
        volume = folder.appendingPathComponent("Drive", isDirectory: true)
        image = folder.appendingPathComponent("drive.dmg")
        // A name of its own: macOS looks for a file on any drive named like the one that is away.
        try Self.run(["create", "-size", "8m", "-fs", "APFS", "-volname", UUID().uuidString, image.path])
        try attach()
    }

    func attach() throws {
        try Self.run(["attach", "-nobrowse", "-mountpoint", volume.path, image.path])
    }

    /// Does nothing when it is away already.
    func detach() {
        try? Self.run(["detach", "-force", volume.path])
    }

    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments + ["-quiet"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failed(status: process.terminationStatus) }
    }
}
