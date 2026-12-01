import Foundation

/// Trailers the Jellyfin way: a film or show lists its trailer in `RemoteTrailers` (the file's
/// own address) and `LocalTrailerCount`, `Items/{id}/LocalTrailers` gives it as an item of type
/// Trailer with its own id, and that id plays like any other: `PlaybackInfo`, then
/// `Videos/{id}/stream`, which sends the app to the file (asking IMDb again when its signed
/// address has run out).
extension Lander {
    func trailerFor(_ owner: Title, fresh: Bool = false) async -> Trailer? {
        guard let imdb = owner.imdb else { return nil }
        return await trailers.trailer(imdb, fresh: fresh)
    }

    func setTrailer(_ d: inout BaseItemDto, _ trailer: Trailer, _ owner: Title) {
        d.localTrailerCount = 1
        d.remoteTrailers = [ExternalUrl(name: trailer.name, url: trailer.url)]
    }

    static func size(forHeight h: Int) -> (Int, Int) {
        switch h {
        case 1080...: return (1920, 1080)
        case 720...: return (1280, 720)
        case 480...: return (854, 480)
        default: return (640, 360)
        }
    }

    func trailerSource(_ owner: Title, _ trailer: Trailer) -> MediaSourceInfo {
        let id = Trailers.itemId(for: owner)
        var m = MediaSourceInfo()
        m.id = id
        m.name = trailer.name
        m.path = "/\(trailer.videoId).mp4"
        m.container = "mp4"
        m.eTag = StableID.tag(trailer.url)
        m.runTimeTicks = trailer.runtime.map { Int64($0) * ItemMapper.ticksPerSecond }
        var v = MediaStream(type: "Video", index: 0)
        v.codec = "h264"
        v.isAVC = true
        let (w, h) = Self.size(forHeight: trailer.height)
        v.width = w
        v.height = h
        v.videoRange = "SDR"
        v.videoRangeType = "SDR"
        v.isDefault = true
        v.displayTitle = "\(trailer.height)p H264 SDR"
        var a = MediaStream(type: "Audio", index: 1)
        a.codec = "aac"
        a.channels = 2
        a.channelLayout = "stereo"
        a.isDefault = true
        a.displayTitle = "AAC - Stereo - Default"
        m.mediaStreams = [v, a]
        m.defaultAudioStreamIndex = 1
        m.defaultSubtitleStreamIndex = -1
        return m
    }

    func trailerDto(_ owner: Title, _ trailer: Trailer) -> BaseItemDto {
        let id = Trailers.itemId(for: owner)
        var d = BaseItemDto(id: id, type: "Trailer", mediaType: "Video")
        d.name = trailer.name
        d.serverId = serverId
        d.extraType = "Trailer"
        d.parentId = owner.id
        d.isFolder = false
        d.locationType = "FileSystem"
        d.videoType = "VideoFile"
        d.container = "mp4"
        d.playAccess = "Full"
        d.canDownload = false
        d.canDelete = false
        d.runTimeTicks = trailer.runtime.map { Int64($0) * ItemMapper.ticksPerSecond }
        d.productionYear = owner.year
        d.premiereDate = owner.premiere.map(ISO8601Day.jellyfin(day:))
        d.overview = owner.overview
        d.etag = StableID.tag(trailer.url)
        if let tag = ItemMapper.tag(owner.backdrop ?? owner.poster) {
            d.imageTags = ["Primary": tag]
            d.primaryImageAspectRatio = owner.backdrop != nil ? 16.0 / 9.0 : 2.0 / 3.0
        } else {
            d.imageTags = [:]
        }
        d.backdropImageTags = ItemMapper.tag(owner.backdrop).map { [$0] } ?? []
        let source = trailerSource(owner, trailer)
        d.mediaSources = [source]
        d.mediaStreams = source.mediaStreams
        d.mediaSourceCount = 1
        d.width = source.mediaStreams.first?.width
        d.height = source.mediaStreams.first?.height
        d.isHD = trailer.height >= 720
        d.userData = UserItemDataDto(playbackPositionTicks: 0, playCount: 0, isFavorite: false, played: false, key: "trailer:\(owner.key)", itemId: id)
        return d
    }

    /// `Items/{id}/LocalTrailers`: the title's trailer as an item, or an empty list.
    func localTrailers(_ r: APIRequest, _ userId: String, _ id: String) async throws -> [BaseItemDto] {
        guard let owner = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        guard owner.kind == .movie || owner.kind == .series, let trailer = await trailerFor(owner) else { return [] }
        return [trailerDto(owner, trailer)]
    }

    /// PlaybackInfo for a trailer id; nil when the id is not a trailer's.
    func trailerPlaybackInfo(_ itemId: String) async -> APIResponse? {
        guard await catalog.title(itemId) == nil, let owner = await catalog.title(trailerId: itemId) else { return nil }
        guard let trailer = await freshTrailer(owner) else {
            return .json(PlaybackInfoResponse(mediaSources: [], playSessionId: Random.hex(16), errorCode: "NoCompatibleStream"))
        }
        return .json(PlaybackInfoResponse(mediaSources: [trailerSource(owner, trailer)], playSessionId: Random.hex(16), errorCode: nil))
    }

    /// The trailer, asked again when its file's address has run out (or is about to).
    func freshTrailer(_ owner: Title) async -> Trailer? {
        guard let trailer = await trailerFor(owner) else { return nil }
        if let expiry = trailer.expiresAt, expiry.timeIntervalSinceNow < 120 { return await trailerFor(owner, fresh: true) }
        return trailer
    }

    /// `Videos/{trailerId}/stream`: a redirect to the file; nil when the id is not a trailer's.
    func trailerStream(_ itemId: String) async -> APIResponse? {
        guard await catalog.title(itemId) == nil, let owner = await catalog.title(trailerId: itemId) else { return nil }
        guard let trailer = await freshTrailer(owner) else { return .error(404, "\(owner.name) has no trailer.") }
        log.info("trailer for \(owner.name): redirect")
        return .redirect(trailer.url)
    }
}

extension Catalog {
    /// A trailer task's answer if it comes within `seconds`.
    static func trailer(of task: Task<Trailer?, Never>, within seconds: TimeInterval) async -> Trailer? {
        let box = TrailerBox()
        return await withCheckedContinuation { (c: CheckedContinuation<Trailer?, Never>) in
            box.set(c)
            Task { box.give(await task.value) }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                box.give(nil)
            }
        }
    }
}

private final class TrailerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Trailer?, Never>?

    func set(_ c: CheckedContinuation<Trailer?, Never>) {
        lock.lock(); continuation = c; lock.unlock()
    }

    func give(_ value: Trailer?) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(returning: value)
    }
}
