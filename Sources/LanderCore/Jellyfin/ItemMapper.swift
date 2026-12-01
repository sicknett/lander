import Foundation

/// Turns Lander's titles into Jellyfin items, with each user's own state and the pictures'
/// tags (a tag changes when the picture does, so clients cache them safely).
struct ItemMapper {
    let serverId: String
    let userData: [String: UserItemData]
    /// Shows and seasons the items being mapped belong to.
    let parents: [String: Title]
    /// How many seasons a show has, and episodes a season has.
    let childCounts: [String: Int]
    /// Episodes not yet played, by show and season.
    let unplayed: [String: Int]
    /// The library a film or show is listed in.
    let libraryOf: [String: String]
    let fields: Set<String>

    static let ticksPerSecond: Int64 = 10_000_000

    static func padded(_ n: Int, _ width: Int) -> String {
        let text = String(n)
        return String(repeating: "0", count: max(0, width - text.count)) + text
    }

    func wants(_ field: String) -> Bool { fields.contains(field.lowercased()) }

    static func tag(_ ref: String?) -> String? { ref.map { StableID.tag($0) } }

    func userDataDto(_ t: Title) -> UserItemDataDto {
        let d = userData[t.id] ?? UserItemData()
        var dto = UserItemDataDto(playbackPositionTicks: d.positionTicks, playCount: d.playCount, isFavorite: d.favorite,
                                  played: d.played, key: t.key, itemId: t.id)
        if let last = d.lastPlayed { dto.lastPlayedDate = ISO8601Day.jellyfin(Date(timeIntervalSince1970: last)) }
        if d.positionTicks > 0, let total = d.runtimeTicks ?? runtimeTicks(t), total > 0 {
            dto.playedPercentage = min(100, Double(d.positionTicks) / Double(total) * 100)
        }
        if t.kind.isFolder {
            let left = unplayed[t.id] ?? 0
            dto.unplayedItemCount = left
            if (childCounts[t.id] ?? 0) > 0 { dto.played = dto.played || left == 0 }
        }
        return dto
    }

    func runtimeTicks(_ t: Title) -> Int64? {
        t.runtimeMinutes.map { Int64($0) * 60 * Self.ticksPerSecond }
    }

    func dto(_ t: Title) -> BaseItemDto {
        var d = BaseItemDto(id: t.id, type: t.kind.jellyfinType, mediaType: t.kind.isPlayable ? "Video" : "Unknown")
        d.name = t.name
        d.serverId = serverId
        d.etag = StableID.tag("\(t.name)|\(t.poster ?? "")|\(t.backdrop ?? "")|\(t.thumb ?? "")|\(t.detailed ?? 0)")
        d.dateCreated = ISO8601Day.jellyfin(Date(timeIntervalSince1970: t.added))
        d.canDelete = false
        d.canDownload = false
        d.sortName = t.kind == .episode ? "\(Self.padded(t.season ?? 0, 3)) - \(Self.padded(t.episode ?? 0, 4)) - \(t.name)" : t.sortName
        d.premiereDate = t.premiere.map(ISO8601Day.jellyfin(day:)) ?? t.year.map { ISO8601Day.jellyfin(day: "\($0)-01-01") }
        d.overview = t.overview
        d.taglines = t.tagline.map { [$0] }
        d.genres = t.genres
        d.genreItems = t.genres.map { NameGuidPair(name: $0, id: StableID.make("genre:\($0.lowercased())")) }
        d.communityRating = t.rating
        d.officialRating = t.officialRating
        d.runTimeTicks = runtimeTicks(t)
        d.playAccess = "Full"
        d.productionYear = t.year
        d.isFolder = t.kind.isFolder
        d.locationType = "FileSystem"
        d.userData = userDataDto(t)
        d.lockData = false
        d.lockedFields = []
        d.localTrailerCount = 0
        d.specialFeatureCount = 0
        d.displayPreferencesId = t.id

        var ids: [String: String] = [:]
        if let imdb = t.imdb { ids["Imdb"] = imdb }
        if let tmdb = t.tmdb { ids["Tmdb"] = String(tmdb) }
        if let tvdb = t.tvdb { ids["Tvdb"] = String(tvdb) }
        d.providerIds = ids
        var links: [ExternalUrl] = []
        if let imdb = t.imdb { links.append(ExternalUrl(name: "IMDb", url: "https://www.imdb.com/title/\(imdb)")) }
        if let tmdb = t.tmdb { links.append(ExternalUrl(name: "TheMovieDb", url: "https://www.themoviedb.org/\(t.kind == .movie ? "movie" : "tv")/\(tmdb)")) }
        d.externalUrls = links

        var images: [String: String] = [:]
        switch t.kind {
        case .movie, .series:
            if let tag = Self.tag(t.poster) { images["Primary"] = tag }
            if let tag = Self.tag(t.logo) { images["Logo"] = tag }
            if let tag = Self.tag(t.backdrop) { images["Thumb"] = tag }
            d.backdropImageTags = Self.tag(t.backdrop).map { [$0] } ?? []
            d.primaryImageAspectRatio = t.poster == nil ? nil : 2.0 / 3.0
            d.parentId = libraryOf[t.id]
            if t.kind == .series {
                d.status = t.status
                d.endDate = t.endYear.map { ISO8601Day.jellyfin(day: "\($0)-12-31") }
                d.childCount = childCounts[t.id]
                d.airDays = []
            } else {
                d.videoType = "VideoFile"
                d.mediaSourceCount = 1
            }
        case .season:
            let series = t.seriesId.flatMap { parents[$0] }
            if let tag = Self.tag(t.poster) { images["Primary"] = tag }
            d.backdropImageTags = []
            d.indexNumber = t.season
            d.parentId = t.seriesId
            d.seriesId = t.seriesId
            d.seriesName = t.seriesName ?? series?.name
            d.childCount = childCounts[t.id]
            d.seriesPrimaryImageTag = Self.tag(series?.poster)
            if let series, let tag = Self.tag(series.backdrop) {
                d.parentBackdropItemId = series.id
                d.parentBackdropImageTags = [tag]
                d.parentThumbItemId = series.id
                d.parentThumbImageTag = tag
                d.seriesThumbImageTag = tag
            }
            if let series, let tag = Self.tag(series.logo) {
                d.parentLogoItemId = series.id
                d.parentLogoImageTag = tag
            }
            if let series, t.poster == nil, let tag = Self.tag(series.poster) {
                d.parentPrimaryImageItemId = series.id
                d.parentPrimaryImageTag = tag
            }
            d.primaryImageAspectRatio = 2.0 / 3.0
        case .episode:
            let series = t.seriesId.flatMap { parents[$0] }
            let season = t.seasonId.flatMap { parents[$0] }
            if let tag = Self.tag(t.thumb) { images["Primary"] = tag }
            d.backdropImageTags = []
            d.indexNumber = t.episode
            d.parentIndexNumber = t.season
            d.parentId = t.seasonId
            d.seasonId = t.seasonId
            d.seasonName = season?.name ?? t.season.map { $0 == 0 ? "Specials" : "Season \($0)" }
            d.seriesId = t.seriesId
            d.seriesName = t.seriesName ?? series?.name
            d.seriesPrimaryImageTag = Self.tag(series?.poster)
            if let series, let tag = Self.tag(series.backdrop) {
                d.parentBackdropItemId = series.id
                d.parentBackdropImageTags = [tag]
                d.parentThumbItemId = series.id
                d.parentThumbImageTag = tag
                d.seriesThumbImageTag = tag
            }
            if let series, let tag = Self.tag(series.logo) {
                d.parentLogoItemId = series.id
                d.parentLogoImageTag = tag
            }
            d.primaryImageAspectRatio = t.thumb == nil ? nil : 16.0 / 9.0
            d.videoType = "VideoFile"
            d.mediaSourceCount = 1
            if d.runTimeTicks == nil, let series { d.runTimeTicks = runtimeTicks(series) }
        }
        d.imageTags = images

        if wants("People") {
            var people: [BaseItemPerson] = []
            for name in t.cast { people.append(BaseItemPerson(name: name, id: StableID.make("person:\(name)"), role: nil, type: "Actor")) }
            for name in t.directors { people.append(BaseItemPerson(name: name, id: StableID.make("person:\(name)"), role: nil, type: "Director")) }
            for name in t.writers { people.append(BaseItemPerson(name: name, id: StableID.make("person:\(name)"), role: nil, type: "Writer")) }
            d.people = people
        }
        d.studios = []
        d.remoteTrailers = []
        d.tags = []
        return d
    }
}

/// A Jellyfin media source for one resolved source, with the tracks the file holds (from its
/// probe when it was read, else from what its addon wrote about it).
enum MediaSourceBuilder {
    static func container(_ s: ResolvedSource, probe: ProbeResult?) -> String {
        let known = ["mkv", "mp4", "m4v", "avi", "ts", "m2ts", "webm", "mov", "wmv", "flv", "mpg", "mpeg"]
        for candidate in [s.source.stream.filename, s.url?.path] {
            if let ext = candidate.map({ ($0 as NSString).pathExtension.lowercased() }), known.contains(ext) {
                return ext == "m4v" ? "mp4" : ext
            }
        }
        return probe?.container ?? "mkv"
    }

    /// Words for the version menu: what the source is, then where it came from.
    static func name(_ s: ResolvedSource) -> String {
        let d = s.details
        let parts = [d.resolution?.rawValue, d.range?.label, d.release?.rawValue, d.codec, d.audio, d.size].compactMap { $0 }
        if parts.isEmpty {
            let own = (s.source.stream.name ?? s.source.stream.title ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return own.isEmpty ? s.source.addonName : "\(own) (\(s.source.addonName))"
        }
        return parts.joined(separator: " · ") + " (\(s.source.addonName))"
    }

    static func rangeType(_ d: SourceDetails) -> (String, String) {
        switch d.range {
        case .dolbyVision?: return ("HDR", d.alsoHDR10 ? "DOVIWithHDR10" : "DOVI")
        case .hdr10Plus?: return ("HDR", "HDR10Plus")
        case .hdr10?, .hdr?: return ("HDR", "HDR10")
        case .hlg?: return ("HDR", "HLG")
        case nil: return ("SDR", "SDR")
        }
    }

    static func audio(_ d: SourceDetails) -> (codec: String?, spatial: String) {
        switch d.audio {
        case "TrueHD Atmos"?: return ("truehd", "DolbyAtmos")
        case "DD+ Atmos"?, "Atmos"?: return ("eac3", "DolbyAtmos")
        case "TrueHD"?: return ("truehd", "None")
        case "DTS-HD"?, "DTS"?: return ("dts", "None")
        case "DD+"?: return ("eac3", "None")
        case "DD"?: return ("ac3", "None")
        case "AAC"?: return ("aac", "None")
        case "FLAC"?: return ("flac", "None")
        default: return (nil, "None")
        }
    }

    static func channelCount(_ label: String?) -> Int? {
        switch label {
        case "7.1"?: return 8
        case "6.1"?: return 7
        case "5.1"?: return 6
        case "Stereo"?: return 2
        default: return nil
        }
    }

    static func size(_ res: Resolution?) -> (Int, Int)? {
        switch res {
        case .uhd?: return (3840, 2160)
        case .qhd?: return (2560, 1440)
        case .fullHD?: return (1920, 1080)
        case .hd?: return (1280, 720)
        case .sd?: return (854, 480)
        case nil: return nil
        }
    }

    static let languageNames: [String: String] = [
        "eng": "English", "en": "English", "spa": "Spanish", "es": "Spanish", "fre": "French", "fra": "French", "fr": "French",
        "ger": "German", "deu": "German", "de": "German", "ita": "Italian", "it": "Italian", "por": "Portuguese", "pt": "Portuguese",
        "jpn": "Japanese", "ja": "Japanese", "kor": "Korean", "ko": "Korean", "chi": "Chinese", "zho": "Chinese", "zh": "Chinese",
        "dut": "Dutch", "nld": "Dutch", "nl": "Dutch", "rus": "Russian", "ru": "Russian", "swe": "Swedish", "sv": "Swedish",
        "nor": "Norwegian", "no": "Norwegian", "dan": "Danish", "da": "Danish", "fin": "Finnish", "fi": "Finnish", "pol": "Polish",
        "pl": "Polish", "tur": "Turkish", "tr": "Turkish", "ara": "Arabic", "ar": "Arabic", "hin": "Hindi", "hi": "Hindi",
        "heb": "Hebrew", "he": "Hebrew", "gre": "Greek", "ell": "Greek", "el": "Greek", "cze": "Czech", "ces": "Czech", "hun": "Hungarian",
        "rum": "Romanian", "ron": "Romanian", "ukr": "Ukrainian", "vie": "Vietnamese", "tha": "Thai", "ind": "Indonesian",
    ]

    static func languageName(_ code: String?) -> String? {
        guard let code else { return nil }
        return languageNames[code.lowercased()] ?? code
    }

    /// Two- and three-letter codes as Jellyfin writes them (ISO 639-2).
    static func language3(_ code: String?) -> String? {
        guard let code = code?.lowercased(), !code.isEmpty else { return nil }
        let map = ["en": "eng", "es": "spa", "fr": "fre", "de": "ger", "it": "ita", "pt": "por", "ja": "jpn", "ko": "kor", "zh": "chi",
                   "nl": "dut", "ru": "rus", "sv": "swe", "no": "nor", "da": "dan", "fi": "fin", "pl": "pol", "tr": "tur", "ar": "ara",
                   "hi": "hin", "he": "heb", "el": "gre", "cs": "cze", "hu": "hun", "ro": "rum", "uk": "ukr", "vi": "vie", "th": "tha",
                   "id": "ind", "fra": "fre", "deu": "ger", "zho": "chi", "nld": "dut", "ell": "gre", "ces": "cze", "ron": "rum"]
        return map[code] ?? code
    }

    static func streams(_ s: ResolvedSource, probe: ProbeResult?, itemId: String) -> (streams: [MediaStream], defaultAudio: Int?) {
        var out: [MediaStream] = []
        var defaultAudio: Int?
        let d = s.details
        if let probe {
            for track in probe.tracks {
                var m = MediaStream(type: track.kind == .video ? "Video" : track.kind == .audio ? "Audio" : "Subtitle", index: out.count)
                m.codec = track.codec
                m.language = track.language
                m.title = track.name
                m.isDefault = track.isDefault
                m.isForced = track.isForced
                m.isHearingImpaired = track.isHearingImpaired
                switch track.kind {
                case .video:
                    m.width = track.width
                    m.height = track.height
                    m.isAVC = track.codec == "h264"
                    let (range, type) = track.range.map { ("HDR", $0) } ?? (d.range != nil ? rangeType(d) : ("SDR", "SDR"))
                    m.videoRange = range
                    m.videoRangeType = type
                    m.bitDepth = track.bitDepth
                    m.displayTitle = [m.height.map { "\($0)p" }, track.codec.uppercased(), type].compactMap { $0 }.joined(separator: " ")
                case .audio:
                    m.channels = track.channels
                    m.sampleRate = track.sampleRate
                    m.channelLayout = layout(track.channels)
                    if d.audio?.contains("Atmos") == true, ["truehd", "eac3"].contains(track.codec) { m.audioSpatialFormat = "DolbyAtmos" }
                    m.displayTitle = [languageName(track.language), track.codec.uppercased(), m.channelLayout, track.isDefault ? "Default" : nil]
                        .compactMap { $0 }.joined(separator: " - ")
                    if defaultAudio == nil || track.isDefault && out.first(where: { $0.index == defaultAudio })?.isDefault != true {
                        defaultAudio = m.index
                    }
                case .subtitle:
                    m.isTextSubtitleStream = ["subrip", "ass", "ssa", "webvtt", "mov_text"].contains(track.codec)
                    m.supportsExternalStream = m.isTextSubtitleStream
                    m.deliveryMethod = "Embed"
                    m.displayTitle = [languageName(track.language), track.codec.uppercased(), track.isForced ? "Forced" : nil]
                        .compactMap { $0 }.joined(separator: " - ")
                }
                out.append(m)
            }
        } else {
            var v = MediaStream(type: "Video", index: 0)
            let (range, type) = rangeType(d)
            v.videoRange = range
            v.videoRangeType = type
            v.codec = d.codec.map { ["H.264": "h264", "HEVC": "hevc", "AV1": "av1", "VP9": "vp9"][$0] ?? $0.lowercased() }
            v.isAVC = v.codec == "h264"
            if let (w, h) = size(d.resolution) { v.width = w; v.height = h }
            v.isDefault = true
            v.displayTitle = [d.resolution?.rawValue, v.codec?.uppercased(), type].compactMap { $0 }.joined(separator: " ")
            out.append(v)
            var a = MediaStream(type: "Audio", index: 1)
            let (codec, spatial) = audio(d)
            a.codec = codec
            a.audioSpatialFormat = spatial
            a.channels = channelCount(d.channels)
            a.channelLayout = layout(a.channels)
            a.isDefault = true
            a.displayTitle = [codec?.uppercased(), a.channelLayout, "Default"].compactMap { $0 }.joined(separator: " - ")
            out.append(a)
            defaultAudio = 1
        }
        for sub in s.subtitles {
            var m = MediaStream(type: "Subtitle", index: out.count)
            let ext = sub.url.lowercased().hasSuffix(".vtt") ? "vtt" : "srt"
            m.codec = ext == "vtt" ? "webvtt" : "subrip"
            m.language = language3(sub.lang)
            m.title = sub.label
            m.isExternal = true
            m.isHearingImpaired = sub.hearingImpaired ?? false
            m.isTextSubtitleStream = true
            m.supportsExternalStream = true
            m.deliveryMethod = "External"
            m.deliveryUrl = "/Videos/\(itemId)/\(s.id)/Subtitles/\(m.index)/0/Stream.\(ext)"
            m.isExternalUrl = false
            m.path = sub.label
            m.localizedExternal = "External"
            m.displayTitle = [languageName(m.language) ?? "Unknown", sub.label, "External"].compactMap { $0 }.joined(separator: " - ")
            out.append(m)
        }
        return (out, defaultAudio)
    }

    static func layout(_ channels: Int?) -> String? {
        switch channels {
        case 1?: return "mono"
        case 2?: return "stereo"
        case 6?: return "5.1"
        case 7?: return "6.1"
        case 8?: return "7.1"
        default: return nil
        }
    }

    static func info(_ s: ResolvedSource, probe: ProbeResult?, itemId: String, runtime: Int64?) -> MediaSourceInfo {
        var m = MediaSourceInfo()
        m.id = s.id
        m.name = name(s)
        let file = s.source.stream.filename ?? s.url.map { $0.lastPathComponent }.flatMap { $0.isEmpty ? nil : $0 }
        m.path = file.map { "/\($0)" }
        m.container = container(s, probe: probe)
        m.size = s.details.sizeBytes.map { Int64($0) }
        m.eTag = StableID.tag(s.id)
        let ticks = probe?.duration.map { Int64($0 * Double(ItemMapper.ticksPerSecond)) } ?? runtime
        m.runTimeTicks = ticks
        if let size = m.size, let ticks, ticks > 0 {
            m.bitrate = Int(Double(size) * 8 / (Double(ticks) / Double(ItemMapper.ticksPerSecond)))
        }
        let (streams, defaultAudio) = Self.streams(s, probe: probe, itemId: itemId)
        m.mediaStreams = streams
        m.defaultAudioStreamIndex = defaultAudio
        m.defaultSubtitleStreamIndex = -1
        return m
    }
}
