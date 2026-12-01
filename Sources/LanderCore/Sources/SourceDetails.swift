import Foundation

// What a source's own text says about it: resolution, HDR, release type, codecs, size and the
// debrid service, read from the addon's name, title, description and file name. The rules are
// ROVE's, so a source is ranked the same on the server as it was in the app. Nothing here opens
// the file: a source that does not say is unknown, and one that says wrong is believed.

public enum Resolution: String, CaseIterable, Codable, Comparable, Sendable {
    case uhd = "4K"
    case qhd = "1440p"
    case fullHD = "1080p"
    case hd = "720p"
    case sd = "480p"

    /// Bigger is sharper.
    public var lines: Int {
        switch self {
        case .uhd: return 2160
        case .qhd: return 1440
        case .fullHD: return 1080
        case .hd: return 720
        case .sd: return 480
        }
    }

    public static func < (a: Resolution, b: Resolution) -> Bool { a.lines < b.lines }
}

public enum DynamicRange: String, Codable, Sendable {
    case dolbyVision = "DV"
    case hdr10Plus = "HDR10+"
    case hdr10 = "HDR10"
    case hdr = "HDR"
    case hlg = "HLG"

    public var label: String { self == .dolbyVision ? "Dolby Vision" : rawValue }
}

public enum ReleaseKind: String, Codable, Sendable {
    case remux = "REMUX"
    case bluRay = "BluRay"
    case webDL = "WEB-DL"
    case webRip = "WEBRip"
    case hdtv = "HDTV"
}

public struct SourceDetails: Equatable, Sendable {
    public var resolution: Resolution?
    /// Lines of picture the text claims; 0 when it names none.
    public var height: Int { resolution?.lines ?? 0 }
    public var range: DynamicRange?
    /// Dolby Vision often comes with an HDR10 base layer; both are named when the text says so.
    public var alsoHDR10 = false
    public var release: ReleaseKind?
    public var codec: String?
    public var audio: String?
    public var channels: String?
    public var size: String?
    /// Bytes: the addon's own figure when it gives one, else the first size written in the text.
    public var sizeBytes: Double?
    /// Where a torrent addon writes them.
    public var seeders: Int?
    public var cached = false
    public var service: String?

    public var isHDR: Bool { range != nil }
    public var isDolbyVision: Bool { range == .dolbyVision }
}

public enum SourceText {
    /// Everything the addon wrote about the source, for reading badges and matching a rule.
    public static func of(_ s: StreamLink) -> String {
        [s.name, s.title, s.description, s.filename].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
    }

    nonisolated(unsafe) private static var compiled: [String: NSRegularExpression] = [:]
    private static let lock = NSLock()

    /// A case-insensitive pattern, compiled once.
    public static func regex(_ pattern: String) -> NSRegularExpression? {
        lock.lock()
        defer { lock.unlock() }
        if let hit = compiled[pattern] { return hit }
        guard let made = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        compiled[pattern] = made
        return made
    }

    public static func has(_ pattern: String, in text: String) -> Bool {
        guard let re = regex(pattern) else { return false }
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    public static func groups(_ pattern: String, in text: String) -> [String]? {
        guard let re = regex(pattern), let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
        return (0..<m.numberOfRanges).map { i in
            Range(m.range(at: i), in: text).map { String(text[$0]) } ?? ""
        }
    }

    /// Whether a pattern the user typed is one that can be used. An empty one is allowed (it
    /// simply never matches).
    public static func isValidPattern(_ pattern: String) -> Bool {
        pattern.trimmingCharacters(in: .whitespaces).isEmpty || (try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])) != nil
    }

    /// Whether the user's pattern matches a source. A pattern that cannot be read matches nothing.
    public static func matches(_ pattern: String, _ s: StreamLink) -> Bool {
        guard !pattern.trimmingCharacters(in: .whitespaces).isEmpty,
              let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return false }
        let text = of(s)
        return re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

extension SourceDetails {
    private static let services: [(String, String)] = [
        (#"\b(RD|real-?debrid)\b"#, "Real-Debrid"),
        (#"\b(TB|torbox)\b"#, "TorBox"),
        (#"\b(AD|all-?debrid)\b"#, "AllDebrid"),
        (#"\b(PM|premiumize)\b"#, "Premiumize"),
        (#"\b(DL|debrid-?link)\b"#, "Debrid-Link"),
        (#"\b(ED|easydebrid)\b"#, "EasyDebrid"),
        (#"\b(OC|offcloud)\b"#, "Offcloud"),
    ]

    nonisolated(unsafe) private static var known: [String: SourceDetails] = [:]
    private static let knownLock = NSLock()

    /// Reads a source's details from what its addon wrote about it. Lists are drawn often, so
    /// each text is read once.
    public static func of(_ s: StreamLink) -> SourceDetails {
        let text = SourceText.of(s)
        let key = "\(s.name ?? "")\u{1}\(s.videoSize ?? 0)\u{1}\(text)"
        knownLock.lock()
        if let hit = known[key] { knownLock.unlock(); return hit }
        knownLock.unlock()
        let d = read(text, name: s.name, videoSize: s.videoSize)
        knownLock.lock()
        if known.count > 2000 { known = [:] }
        known[key] = d
        knownLock.unlock()
        return d
    }

    public static func read(_ t: String, name: String? = nil, videoSize: Double? = nil) -> SourceDetails {
        func has(_ p: String) -> Bool { SourceText.has(p, in: t) }
        var d = SourceDetails()

        d.resolution = readResolution(t)

        // Dolby Vision under any name releases use, and the ones Jellyfin and Emby report
        // ("DOVI", "DOVIWithHDR10"). It wins when several are named.
        if has(#"\b(dv|dovi(?:with[a-z0-9]+)?|dolby[ ._-]?vision)\b"#) { d.range = .dolbyVision; d.alsoHDR10 = has(#"\bhdr(10)?\b|dovi(?:with)?hdr10"#) }
        else if has(#"\bhdr10\+|\bhdr10plus\b|\bhdr10p\b"#) { d.range = .hdr10Plus }
        else if has(#"\bhdr10\b"#) { d.range = .hdr10 }
        else if has(#"\bhdr\b"#) { d.range = .hdr }
        else if has(#"\bhlg\b"#) { d.range = .hlg }

        if has(#"\bremux\b"#) { d.release = .remux }
        else if has(#"\b(blu-?ray|bdrip|brrip|bd25|bd50)\b"#) { d.release = .bluRay }
        else if has(#"\bweb[ ._-]?dl\b"#) { d.release = .webDL }
        else if has(#"\bweb-?rip\b"#) { d.release = .webRip }
        else if has(#"\bhdtv\b"#) { d.release = .hdtv }

        if has(#"\bav1\b"#) { d.codec = "AV1" }
        else if has(#"\b(hevc|x265|h\.?265)\b"#) { d.codec = "HEVC" }
        else if has(#"\b(avc|x264|h\.?264)\b"#) { d.codec = "H.264" }
        else if has(#"\bvp9\b"#) { d.codec = "VP9" }

        if has(#"\batmos\b"#) { d.audio = "Atmos" }
        else if has(#"\btruehd\b"#) { d.audio = "TrueHD" }
        else if has(#"\bdts[ ._-]?(hd|x|ma)\b"#) { d.audio = "DTS-HD" }
        else if has(#"\bdts\b"#) { d.audio = "DTS" }
        else if has(#"\b(ddp|dd\+|e-?ac-?3)"#) { d.audio = "DD+" }
        else if has(#"\b(dd|ac-?3)\b"#) { d.audio = "DD" }
        else if has(#"\baac\b"#) { d.audio = "AAC" }
        else if has(#"\bflac\b"#) { d.audio = "FLAC" }
        // Atmos rides on TrueHD or DD+; the carrier is worth knowing too.
        if d.audio == "Atmos" {
            if has(#"\btruehd\b"#) { d.audio = "TrueHD Atmos" }
            else if has(#"\b(ddp|dd\+|e-?ac-?3)"#) { d.audio = "DD+ Atmos" }
        }

        if let g = SourceText.groups(#"(?:^|[^\d])([2-9]|1[0-6])[ .]?([01])(?:ch)?\b(?![\d.]*\s?(?:gb|gib|mb|mib|tb))"#, in: t), g.count == 3 {
            // "5.1", "7.1", "2.0", "DDP5.1" but not a size like "5.1 GB".
            let label = "\(g[1]).\(g[2])"
            if ["2.0", "5.1", "6.1", "7.1"].contains(label) { d.channels = label == "2.0" ? "Stereo" : label }
        }

        if let g = SourceText.groups(#"(\d+(?:[.,]\d+)?)\s?(GB|GiB|MB|MiB|TB)\b"#, in: t), g.count == 3 {
            d.size = "\(g[1].replacingOccurrences(of: ",", with: ".")) \(g[2].uppercased().replacingOccurrences(of: "IB", with: "B"))"
            let units: [String: Double] = ["TB": 1e12, "GB": 1e9, "GIB": 1_073_741_824, "MB": 1e6, "MIB": 1_048_576]
            if let n = Double(g[1].replacingOccurrences(of: ",", with: ".")), let unit = units[g[2].uppercased()] { d.sizeBytes = n * unit }
        } else if let videoSize, videoSize > 0 {
            d.size = Self.bytes(videoSize)
        }
        if let videoSize, videoSize > 0 { d.sizeBytes = videoSize }

        if let g = SourceText.groups(#"👤\s*(\d+)"#, in: t) ?? SourceText.groups(#"\bseed(?:er)?s?\s*[:=]\s*(\d+)"#, in: t), g.count == 2 {
            d.seeders = Int(g[1])
        }

        // A debrid service already has the file, so it starts at once. Marks that say it does
        // not are believed first.
        if has(#"⏳|\buncached\b|\[[A-Z]{2,3} download\]"#) { d.cached = false }
        else { d.cached = t.contains("⚡") || has(#"\[(?:[A-Z]{2,3})?\+\]|\bcached\b"#) }
        if let name { d.service = services.first { SourceText.has($0.0, in: name) }?.1 }
        return d
    }

    /// The resolution a source names. A number of lines ("1080p") is believed before the words
    /// "4K" and "UHD": a 1080p encode made from a UHD disc carries both, and the number describes
    /// the file. 576p counts as 480p.
    public static func readResolution(_ t: String) -> Resolution? {
        if let g = SourceText.groups(#"\b(2160|1440|1080|720|576|480)[pi](?![a-z])"#, in: t), g.count == 2 {
            switch g[1] {
            case "2160": return .uhd
            case "1440": return .qhd
            case "1080": return .fullHD
            case "720": return .hd
            default: return .sd
            }
        }
        return SourceText.has(#"\b(4k|uhd)\b"#, in: t) ? .uhd : nil
    }

    public static func bytes(_ n: Double) -> String {
        if n >= 1e12 { return String(format: "%.1f TB", n / 1e12) }
        if n >= 1e9 { return String(format: "%.1f GB", n / 1e9) }
        return "\(Int((n / 1e6).rounded())) MB"
    }
}
