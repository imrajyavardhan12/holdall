import Foundation

/// What Copy Path and Copy Text put on the clipboard (ADR 0021).
public enum ActionText {
    /// Each item's path, one per line.
    public static func paths(of items: [URL]) -> String {
        items.map(\.path).joined(separator: "\n")
    }

    /// The most read from one text file, and from all of them together: a clipboard is no place for a log file.
    public static let textLimit = 1_000_000
    public static let totalLimit = 10_000_000

    /// What Copy Text copies, and whether some of it was left out for the limits.
    public struct Copied: Equatable, Sendable {
        public let text: String
        public let isCut: Bool
    }

    /// The text of text items and the address of link items, separated by a blank line. Each file gives at most
    /// `textLimit` bytes, and all files together `totalLimit`; links always fit. Blocking: it reads the files,
    /// checking `cancellation` between them. Items that are neither, or can't be read, are left out.
    public static func text(of items: [URL], cancellation: Cancellation = .never) -> Copied {
        var budget = totalLimit
        var parts: [String] = []
        var isCut = false
        for item in items where !cancellation.isCancelled {
            if ShelfItem.isLinkFile(item) {
                if let address = ShelfItem.linkAddress(of: item)?.absoluteString { parts.append(address) }
                continue
            }
            guard let handle = try? FileHandle(forReadingFrom: item) else { continue }
            defer { try? handle.close() }
            guard budget > 0 else {
                // Left out only if it has something to leave out.
                isCut = isCut || (try? handle.read(upToCount: 1))?.isEmpty == false
                continue
            }
            guard let data = try? handle.read(upToCount: min(textLimit, budget)), !data.isEmpty else { continue }
            // More after what was read: the read stopped at a limit, maybe inside a character.
            let fileIsCut = (try? handle.read(upToCount: 1))?.isEmpty == false
            isCut = isCut || fileIsCut
            budget -= data.count
            parts.append(decoded(data, wasCut: fileIsCut))
        }
        return Copied(text: parts.joined(separator: "\n\n"), isCut: isCut)
    }

    /// The text in `data`, by these rules, in order (`wasCut`: the read stopped at its limit, maybe inside a
    /// character):
    /// 1. A byte-order mark says UTF-8, UTF-32 or UTF-16 (UTF-32's are looked for first: they begin like UTF-16's;
    ///    what doesn't decode as UTF-32 is UTF-16 beginning with U+0000, or goes on to the next rules).
    /// 2. Without one, many NUL bytes on one side of each pair mean UTF-16 (little- or big-endian).
    /// 3. Valid UTF-8 is UTF-8; a cut read loses the bytes of a character split at the end (here and in rule 4).
    /// 4. Otherwise, text with more valid multi-byte UTF-8 sequences than bytes that fit none is UTF-8 with a few bad
    ///    bytes, shown as �. (In Windows Latin 1 text a pair such as "ß“" can look like one by chance.)
    /// 5. Otherwise it's a single-byte encoding: Windows Latin 1 (as Windows and older Macs wrote), else ISO Latin 1.
    static func decoded(_ data: Data, wasCut: Bool = false) -> String {
        let bytes = [UInt8](data)
        if bytes.starts(with: [0xEF, 0xBB, 0xBF]) {
            return utf8(Array(bytes.dropFirst(3)), wasCut: wasCut)
        }
        if bytes.starts(with: [0xFF, 0xFE, 0x00, 0x00]), let text = utf32(bytes, .utf32LittleEndian) { return text }
        if bytes.starts(with: [0x00, 0x00, 0xFE, 0xFF]), let text = utf32(bytes, .utf32BigEndian) { return text }
        if bytes.starts(with: [0xFF, 0xFE]) { return utf16(Array(bytes.dropFirst(2)), littleEndian: true) }
        if bytes.starts(with: [0xFE, 0xFF]) { return utf16(Array(bytes.dropFirst(2)), littleEndian: false) }
        if let littleEndian = utf16WithoutMark(bytes) { return utf16(bytes, littleEndian: littleEndian) }
        let whole = wasCut ? withoutSplitCharacter(bytes) : bytes
        if let text = String(data: Data(whole), encoding: .utf8) { return text }
        let evidence = utf8Evidence(whole)
        if evidence.valid > evidence.invalid { return String(decoding: whole, as: UTF8.self) }
        return String(data: data, encoding: .windowsCP1252) ?? String(data: data, encoding: .isoLatin1)
            ?? String(decoding: bytes, as: UTF8.self)
    }

    /// `bytes` without a UTF-8 character's first bytes at the very end, its last ones cut off by a read's limit.
    static func withoutSplitCharacter(_ bytes: [UInt8]) -> [UInt8] {
        // The last lead byte, at most three back: what follows it is its continuation bytes, maybe not all of them.
        for index in bytes.indices.suffix(3).reversed() {
            let lead = bytes[index]
            guard lead & 0xC0 == 0x80 else {
                let length = lead >= 0xF0 ? 4 : lead >= 0xE0 ? 3 : lead >= 0xC0 ? 2 : 1
                return length > bytes.count - index ? Array(bytes[..<index]) : bytes
            }
        }
        return bytes
    }

    /// How many well-formed multi-byte UTF-8 sequences `bytes` hold, and how many non-ASCII bytes belong to none.
    /// Well-formed as Unicode says: no overlong forms, surrogates or code points past U+10FFFF.
    static func utf8Evidence(_ bytes: [UInt8]) -> (valid: Int, invalid: Int) {
        var valid = 0
        var invalid = 0
        var index = 0
        while index < bytes.count {
            let lead = bytes[index]
            let length: Int
            switch lead {
            case 0x00...0x7F: length = 1
            case 0xC2...0xDF: length = 2
            case 0xE0...0xEF: length = 3
            case 0xF0...0xF4: length = 4
            default: length = 0
            }
            if length == 1 {
                index += 1
                continue
            }
            let end = index + length
            // The second byte's range depends on the first; the others are any continuation byte.
            let second: ClosedRange<UInt8> =
                switch lead {
                case 0xE0: 0xA0...0xBF
                case 0xED: 0x80...0x9F
                case 0xF0: 0x90...0xBF
                case 0xF4: 0x80...0x8F
                default: 0x80...0xBF
                }
            if length > 1, end <= bytes.count, second.contains(bytes[index + 1]),
                bytes[(index + 2)..<end].allSatisfy({ $0 & 0xC0 == 0x80 })
            {
                valid += 1
                index = end
            } else {
                invalid += 1
                index += 1
            }
        }
        return (valid, invalid)
    }

    /// The text after a UTF-32 mark, or `nil` if it isn't UTF-32.
    private static func utf32(_ bytes: [UInt8], _ encoding: String.Encoding) -> String? {
        // Whole code units only, after the mark: a cut read may end inside one.
        let whole = Array(bytes.dropFirst(4).prefix((bytes.count - 4) / 4 * 4))
        return String(data: Data(whole), encoding: encoding)
    }

    private static func utf8(_ bytes: [UInt8], wasCut: Bool) -> String {
        let whole = wasCut ? withoutSplitCharacter(bytes) : bytes
        return String(data: Data(whole), encoding: .utf8) ?? String(decoding: whole, as: UTF8.self)
    }

    /// UTF-16 code units; an odd byte or a half surrogate pair left by a cut read becomes nothing or �.
    private static func utf16(_ bytes: [UInt8], littleEndian: Bool) -> String {
        let units = stride(from: 0, to: bytes.count - 1, by: 2).map { index in
            littleEndian
                ? UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
                : UInt16(bytes[index]) << 8 | UInt16(bytes[index + 1])
        }
        var text = String(decoding: units, as: UTF16.self)
        if text.hasSuffix("\u{FFFD}"), let last = units.last, (0xD800...0xDBFF).contains(last) { text.removeLast() }
        return text
    }

    /// Whether `bytes` look like UTF-16 written without a byte-order mark: most pairs with a NUL on the same side, as
    /// Latin text has. `true` for little-endian, `false` for big-endian, `nil` for neither.
    private static func utf16WithoutMark(_ bytes: [UInt8]) -> Bool? {
        let pairs = bytes.count / 2
        guard pairs >= 1 else { return nil }
        var evenNULs = 0
        var oddNULs = 0
        for index in 0..<(pairs * 2) where bytes[index] == 0 {
            if index.isMultiple(of: 2) { evenNULs += 1 } else { oddNULs += 1 }
        }
        if oddNULs * 2 > pairs, evenNULs * 4 < pairs { return true }
        if evenNULs * 2 > pairs, oddNULs * 4 < pairs { return false }
        return nil
    }
}

/// The line an action leaves in a shelf's footer: what was done, and what wasn't and why.
public struct ActionReport: Equatable, Sendable {
    public let message: String
    /// Some items weren't done.
    public let isPartial: Bool

    /// - Parameters:
    ///   - verb: what was done, as in "Moved" or "Copied".
    ///   - place: where to, as in "to the Trash", or empty.
    public init(verb: String, place: String = "", outcomes: [FileTransfer.Outcome]) {
        let done = outcomes.filter { if case .done = $0 { true } else { false } }.count
        let stopped = outcomes.contains(.stopped)
        let reasons: [String] = outcomes.compactMap {
            switch $0 {
            case .skipped(let reason), .failed(let reason): reason
            default: nil
            }
        }
        let placeSuffix = place.isEmpty ? "" : " " + place
        isPartial = done < outcomes.count
        guard isPartial else {
            message = "\(verb) \(Self.count(done))\(placeSuffix)"
            return
        }
        var parts = ["\(verb) \(done) of \(Self.count(outcomes.count))\(placeSuffix)"]
        if let common = Self.mostCommon(reasons) {
            let others = Set(reasons).count > 1 ? " (and other reasons)" : ""
            parts.append("\(reasons.count) not: \(common)\(others)")
        }
        if stopped { parts.append("Stopped") }
        message = parts.joined(separator: ". ")
    }

    private static func count(_ number: Int) -> String {
        number == 1 ? "1 item" : "\(number) items"
    }

    private static func mostCommon(_ reasons: [String]) -> String? {
        let counts = Dictionary(reasons.map { ($0, 1) }, uniquingKeysWith: +)
        // Ties go to the reason met first.
        return reasons.first { counts[$0] == counts.values.max() }
    }
}
