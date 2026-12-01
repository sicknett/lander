import Foundation

/// What a file holds, read from its first bytes: its tracks (with languages and codecs), its
/// length and its chapters. Read once per source and kept, so track menus are full at once.
public struct ProbeResult: Codable, Sendable, Equatable {
    public struct Track: Codable, Sendable, Equatable {
        public enum Kind: String, Codable, Sendable { case video, audio, subtitle }
        public var kind: Kind
        public var codec: String
        public var language: String?
        public var name: String?
        public var isDefault: Bool
        public var isForced: Bool
        public var isHearingImpaired: Bool
        public var width: Int?
        public var height: Int?
        public var channels: Int?
        public var sampleRate: Int?
        public var bitDepth: Int?
        /// HDR10, HLG or nil for standard range.
        public var range: String?
    }

    public struct Chapter: Codable, Sendable, Equatable {
        public var start: Double
        public var name: String?
    }

    public var container: String
    public var duration: Double?
    public var tracks: [Track]
    public var chapters: [Chapter]
}

/// Reads Matroska (MKV, WebM) headers: the EBML elements before the first cluster, where the
/// track list, the length and usually the chapters are. Other containers are not read; their
/// track details come from the source's own description.
public enum MatroskaProbe {
    private enum ID {
        static let ebml: UInt32 = 0x1A45DFA3
        static let segment: UInt32 = 0x18538067
        static let info: UInt32 = 0x1549A966
        static let timecodeScale: UInt32 = 0x2AD7B1
        static let duration: UInt32 = 0x4489
        static let tracks: UInt32 = 0x1654AE6B
        static let trackEntry: UInt32 = 0xAE
        static let trackType: UInt32 = 0x83
        static let flagDefault: UInt32 = 0x88
        static let flagForced: UInt32 = 0x55AA
        static let flagHearingImpaired: UInt32 = 0x55AB
        static let codecId: UInt32 = 0x86
        static let language: UInt32 = 0x22B59C
        static let languageBCP47: UInt32 = 0x22B59D
        static let name: UInt32 = 0x536E
        static let video: UInt32 = 0xE0
        static let pixelWidth: UInt32 = 0xB0
        static let pixelHeight: UInt32 = 0xBA
        static let colour: UInt32 = 0x55B0
        static let transfer: UInt32 = 0x55BA
        static let audio: UInt32 = 0xE1
        static let sampling: UInt32 = 0xB5
        static let channels: UInt32 = 0x9F
        static let bitDepth: UInt32 = 0x6264
        static let chapters: UInt32 = 0x1043A770
        static let edition: UInt32 = 0x45B9
        static let atom: UInt32 = 0xB6
        static let chapterStart: UInt32 = 0x91
        static let chapterDisplay: UInt32 = 0x80
        static let chapterString: UInt32 = 0x85
        static let cluster: UInt32 = 0x1F43B675
    }

    private struct Reader {
        let bytes: [UInt8]
        var at: Int

        /// An element id, with its length marker kept (as Matroska ids are written).
        mutating func id() -> UInt32? {
            guard at < bytes.count else { return nil }
            let first = bytes[at]
            var length = 1
            var mask: UInt8 = 0x80
            while length <= 4, first & mask == 0 { length += 1; mask >>= 1 }
            guard length <= 4, at + length <= bytes.count else { return nil }
            var value: UInt32 = 0
            for i in 0..<length { value = value << 8 | UInt32(bytes[at + i]) }
            at += length
            return value
        }

        /// A size; nil for "unknown size" (all ones).
        mutating func size() -> (value: Int?, ok: Bool) {
            guard at < bytes.count else { return (nil, false) }
            let first = bytes[at]
            var length = 1
            var mask: UInt8 = 0x80
            while length <= 8, first & mask == 0 { length += 1; mask >>= 1 }
            guard length <= 8, at + length <= bytes.count else { return (nil, false) }
            var value = UInt64(first & (mask &- 1))
            var allOnes = value == UInt64(mask &- 1)
            for i in 1..<length {
                value = value << 8 | UInt64(bytes[at + i])
                if bytes[at + i] != 0xFF { allOnes = false }
            }
            at += length
            if allOnes { return (nil, true) }
            return (value > UInt64(Int.max) ? nil : Int(value), true)
        }
    }

    private static func uint(_ b: ArraySlice<UInt8>) -> UInt64 { b.reduce(0) { $0 << 8 | UInt64($1) } }

    private static func float(_ b: ArraySlice<UInt8>) -> Double? {
        if b.count == 4 { return Double(Float(bitPattern: UInt32(uint(b)))) }
        if b.count == 8 { return Double(bitPattern: uint(b)) }
        return nil
    }

    private static func string(_ b: ArraySlice<UInt8>) -> String {
        String(decoding: b.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Walks the children of [start, end), calling `visit` with each id and its body.
    private static func walk(_ bytes: [UInt8], _ start: Int, _ end: Int, _ visit: (UInt32, Int, Int) -> Bool) {
        var r = Reader(bytes: bytes, at: start)
        while r.at < end {
            guard let id = r.id() else { return }
            let s = r.size()
            guard s.ok else { return }
            let bodyStart = r.at
            let bodyEnd = s.value.map { min(bodyStart + $0, end) } ?? end
            if !visit(id, bodyStart, bodyEnd) { return }
            // An element of unknown size runs to the end of its parent.
            r.at = bodyEnd
        }
    }

    public static func read(_ data: Data) -> ProbeResult? {
        let bytes = [UInt8](data)
        guard bytes.count > 4, uint(bytes[0..<4]) == UInt64(ID.ebml) else { return nil }
        var container = "mkv"
        var tracks: [ProbeResult.Track] = []
        var chapters: [ProbeResult.Chapter] = []
        var scale = 1_000_000.0
        var rawDuration: Double?
        var sawTracks = false

        walk(bytes, 0, bytes.count) { id, start, end in
            if id == ID.ebml {
                // DocType 0x4282: "webm" or "matroska".
                walk(bytes, start, end) { cid, s, e in
                    if cid == 0x4282, string(bytes[s..<e]) == "webm" { container = "webm" }
                    return true
                }
                return true
            }
            guard id == ID.segment else { return true }
            walk(bytes, start, end) { sid, s, e in
                switch sid {
                case ID.info:
                    walk(bytes, s, e) { iid, a, b in
                        if iid == ID.timecodeScale { scale = Double(uint(bytes[a..<b])) }
                        if iid == ID.duration { rawDuration = float(bytes[a..<b]) }
                        return true
                    }
                case ID.tracks:
                    sawTracks = true
                    walk(bytes, s, e) { tid, a, b in
                        if tid == ID.trackEntry, let t = track(bytes, a, b) { tracks.append(t) }
                        return true
                    }
                case ID.chapters:
                    walk(bytes, s, e) { eid, a, b in
                        guard eid == ID.edition else { return true }
                        walk(bytes, a, b) { cid, c, d in
                            guard cid == ID.atom else { return true }
                            var start: Double?
                            var name: String?
                            walk(bytes, c, d) { kid, x, y in
                                if kid == ID.chapterStart { start = Double(uint(bytes[x..<y])) / 1e9 }
                                if kid == ID.chapterDisplay {
                                    walk(bytes, x, y) { did, p, q in
                                        if did == ID.chapterString, name == nil { name = string(bytes[p..<q]) }
                                        return true
                                    }
                                }
                                return true
                            }
                            if let start { chapters.append(.init(start: start, name: name)) }
                            return true
                        }
                        // The first edition is the default one.
                        return false
                    }
                case ID.cluster:
                    // The media itself starts here: everything worth reading came before it.
                    return false
                default:
                    break
                }
                return true
            }
            return false
        }
        guard sawTracks, !tracks.isEmpty else { return nil }
        let duration = rawDuration.map { $0 * scale / 1e9 }
        return ProbeResult(container: container, duration: duration, tracks: tracks, chapters: chapters)
    }

    private static func track(_ bytes: [UInt8], _ start: Int, _ end: Int) -> ProbeResult.Track? {
        var type: UInt64 = 0
        var codec = ""
        var language: String?
        var bcp47: String?
        var name: String?
        var isDefault = true
        var forced = false
        var hearing = false
        var width: Int?, height: Int?, channels: Int?, rate: Int?, depth: Int?
        var range: String?
        walk(bytes, start, end) { id, a, b in
            switch id {
            case ID.trackType: type = uint(bytes[a..<b])
            case ID.codecId: codec = string(bytes[a..<b])
            case ID.language: language = string(bytes[a..<b])
            case ID.languageBCP47: bcp47 = string(bytes[a..<b])
            case ID.name: name = string(bytes[a..<b])
            case ID.flagDefault: isDefault = uint(bytes[a..<b]) != 0
            case ID.flagForced: forced = uint(bytes[a..<b]) != 0
            case ID.flagHearingImpaired: hearing = uint(bytes[a..<b]) != 0
            case ID.video:
                walk(bytes, a, b) { vid, x, y in
                    if vid == ID.pixelWidth { width = Int(uint(bytes[x..<y])) }
                    if vid == ID.pixelHeight { height = Int(uint(bytes[x..<y])) }
                    if vid == ID.colour {
                        walk(bytes, x, y) { cid, p, q in
                            if cid == ID.transfer {
                                switch uint(bytes[p..<q]) {
                                case 16: range = "HDR10"
                                case 18: range = "HLG"
                                default: break
                                }
                            }
                            return true
                        }
                    }
                    return true
                }
            case ID.audio:
                walk(bytes, a, b) { aid, x, y in
                    if aid == ID.channels { channels = Int(uint(bytes[x..<y])) }
                    if aid == ID.sampling { rate = float(bytes[x..<y]).map { Int($0) } }
                    if aid == ID.bitDepth { depth = Int(uint(bytes[x..<y])) }
                    return true
                }
            default: break
            }
            return true
        }
        let kind: ProbeResult.Track.Kind
        switch type {
        case 1: kind = .video
        case 2: kind = .audio
        case 0x11: kind = .subtitle
        default: return nil
        }
        let lang = (language ?? "eng") == "und" ? nil : (language ?? (bcp47 == nil ? "eng" : nil))
        return ProbeResult.Track(kind: kind, codec: jellyfinCodec(codec), language: lang ?? bcp47, name: name?.isEmpty == true ? nil : name,
                                 isDefault: isDefault, isForced: forced, isHearingImpaired: hearing, width: width, height: height,
                                 channels: channels, sampleRate: rate, bitDepth: depth, range: range)
    }

    /// Matroska's codec ids as Jellyfin names codecs.
    static func jellyfinCodec(_ id: String) -> String {
        let map: [String: String] = [
            "V_MPEG4/ISO/AVC": "h264", "V_MPEGH/ISO/HEVC": "hevc", "V_AV1": "av1", "V_VP9": "vp9", "V_VP8": "vp8",
            "V_MPEG2": "mpeg2video", "V_MPEG4/ISO/ASP": "mpeg4",
            "A_AAC": "aac", "A_AC3": "ac3", "A_EAC3": "eac3", "A_DTS": "dts", "A_TRUEHD": "truehd", "A_OPUS": "opus",
            "A_FLAC": "flac", "A_MPEG/L3": "mp3", "A_VORBIS": "vorbis", "A_PCM/INT/LIT": "pcm_s16le",
            "S_TEXT/UTF8": "subrip", "S_TEXT/ASS": "ass", "S_TEXT/SSA": "ssa", "S_HDMV/PGS": "PGSSUB", "S_VOBSUB": "dvdsub",
            "S_TEXT/WEBVTT": "webvtt", "D_WEBVTT/SUBTITLES": "webvtt",
        ]
        if let hit = map[id] { return hit }
        if id.hasPrefix("A_AAC") { return "aac" }
        if id.hasPrefix("A_DTS") { return "dts" }
        return id.split(separator: "/").last.map { $0.lowercased() } ?? id.lowercased()
    }
}

/// Reads and keeps sources' track lists. One read per source, ever: the answer is saved.
public actor ProbeCache {
    private var known: [String: ProbeResult] = [:]
    private var running: Set<String> = []
    private let store: Store
    private let http: HTTPClient
    private let log: LanderLog
    /// How much of the file's start is read.
    public var headBytes = 768 * 1024

    public init(store: Store, http: HTTPClient = .shared, log: LanderLog) {
        self.store = store
        self.http = http
        self.log = log
    }

    public func result(_ sourceId: String) -> ProbeResult? {
        if let hit = known[sourceId] { return hit }
        guard let json = store.probe(sourceId), let r = try? JSONDecoder().decode(ProbeResult.self, from: Data(json.utf8)) else { return nil }
        known[sourceId] = r
        return r
    }

    /// Reads the source's first bytes, once, and keeps what they say.
    public func probe(_ source: ResolvedSource) async -> ProbeResult? {
        if let hit = result(source.id) { return hit }
        guard let url = source.url, !running.contains(source.id) else { return nil }
        running.insert(source.id)
        defer { running.remove(source.id) }
        do {
            let data = try await http.head(of: url, bytes: headBytes, headers: source.source.stream.requestHeaders ?? [:],
                                           destination: .outside(allowedHost: source.source.addonHost))
            guard let r = MatroskaProbe.read(data) else { return nil }
            known[source.id] = r
            if known.count > 2000 { known = [:] }
            if let json = try? JSONEncoder().encode(r) { store.saveProbe(source.id, String(decoding: json, as: UTF8.self)) }
            return r
        } catch {
            log.debug("could not read the tracks of a source: \(SafeError.describe(error))")
            return nil
        }
    }
}
