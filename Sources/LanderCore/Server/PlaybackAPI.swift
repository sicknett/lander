import Foundation

extension Lander {
    /// The release that played this show's last episode for this user, if any.
    func bingeGroup(_ userId: String, _ t: Title) async -> String? {
        guard t.kind == .episode, let series = t.seriesId else { return nil }
        return store.bingeGroup(userId: userId, seriesId: series)
    }

    func mediaSources(_ t: Title, _ found: [ResolvedSource]) async -> [MediaSourceInfo] {
        let runtime = t.runtimeMinutes.map { Int64($0) * 60 * ItemMapper.ticksPerSecond }
        var out: [MediaSourceInfo] = []
        for s in found {
            out.append(MediaSourceBuilder.info(s, probe: await probes.result(s.id), itemId: t.id, runtime: runtime))
        }
        return out
    }

    /// The sources for a film or episode, best first: the first is what Play uses. Found before
    /// the request when the title's page was opened; read the first source's tracks once in the
    /// background so the next answer has them.
    func playbackInfo(_ r: APIRequest, _ caller: Caller, itemId: String) async throws -> APIResponse {
        if let trailer = await trailerPlaybackInfo(itemId) { return trailer }
        guard let t = await catalog.title(itemId), t.kind.isPlayable else { throw LanderError("No such item.", status: 404) }
        let started = Date()
        let group = await bingeGroup(caller.user.id, t)
        var found = await resolver.resolve(t, group: group)
        let body = r.json
        if let wanted = (r.q("mediaSourceId") ?? body["mediasourceid"] as? String).map(StableID.normalise), wanted != t.id {
            let only = found.filter { $0.id == wanted }
            if !only.isEmpty { found = only }
        }
        // The top source's tracks: read now if this is quick, else in the background for next time.
        if let top = found.first, await probes.result(top.id) == nil {
            let probes = self.probes
            Task { await probes.probe(top) }
            for _ in 0..<25 {
                try? await Task.sleep(nanoseconds: 20_000_000)
                if await probes.result(top.id) != nil { break }
            }
        }
        let sources = await mediaSources(t, found)
        log.info("playback info for \(t.name): \(sources.count) sources in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
        let session = Random.hex(16)
        await playing.start(session, .init(userId: caller.user.id, itemId: t.id, sourceId: found.first?.id, lastReport: Date()))
        if sources.isEmpty {
            return .json(PlaybackInfoResponse(mediaSources: [], playSessionId: session, errorCode: "NoCompatibleStream"))
        }
        return .json(PlaybackInfoResponse(mediaSources: sources, playSessionId: session, errorCode: nil))
    }

    /// Play: a redirect to the source itself, or the file passed through when the source needs
    /// headers. Nothing is ever converted.
    func stream(_ r: APIRequest, itemId: String) async throws -> APIResponse {
        if let trailer = await trailerStream(itemId) { return trailer }
        guard let t = await catalog.title(itemId), t.kind.isPlayable else { throw LanderError("No such item.", status: 404) }
        let wanted = (r.q("mediaSourceId") ?? r.q("MediaSourceId")).map(StableID.normalise)
        // Only a source Lander found for this very title is played: an id from another title, or
        // one it never found, falls back to this title's own best source.
        var source: ResolvedSource?
        if let wanted, wanted != t.id { source = await resolver.source(wanted, for: t) }
        if source == nil {
            let found = await resolver.resolve(t)
            source = found.first { $0.id == wanted } ?? found.first
        }
        guard let source, let url = source.url else { return .error(404, "No source could be found for \(t.name).") }
        if !source.needsProxy {
            log.info("play \(t.name): redirect to \(source.source.addonName)")
            return .redirect(url.absoluteString)
        }
        log.info("play \(t.name): passed through from \(source.source.addonName)")
        let head: ProxyStream.Head
        let body: ProxyStream
        do {
            (head, body) = try await ProxyStream.open(url, headers: source.source.stream.requestHeaders ?? [:], range: r.headers["range"],
                                                      home: source.source.addonHome)
        } catch let refused as OutboundGuard.Refused {
            log.warning("play \(t.name): source refused (\(refused.reason))")
            return .error(502, "That source's address cannot be fetched by the server.")
        }
        var headers: [String: String] = [:]
        for (k, v) in head.headers {
            let key = k.lowercased()
            if ["content-type", "content-length", "content-range", "accept-ranges", "last-modified", "etag"].contains(key) {
                headers[Self.headerCase(key)] = v
            }
        }
        if headers["Accept-Ranges"] == nil { headers["Accept-Ranges"] = "bytes" }
        if r.method == "HEAD" {
            body.cancel()
            return APIResponse(status: head.status, headers: headers, body: .empty)
        }
        return APIResponse(status: head.status, headers: headers, body: .proxy(body))
    }

    static func headerCase(_ key: String) -> String {
        key.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: "-")
    }

    /// An addon's subtitle, passed through (they are small) so its address is never handed out.
    func subtitle(sourceId: String, index: Int, itemId: String) async throws -> APIResponse {
        guard let t = await catalog.title(itemId), let source = await resolver.source(sourceId, for: t) else { return .error(404, "No such subtitle.") }
        // External subtitles follow the file's own tracks: those read from the file, or the two
        // (picture and sound) described when it was not read yet.
        let probe = await probes.result(source.id)
        var at = index - (probe?.tracks.count ?? 2)
        if !source.subtitles.indices.contains(at) { at = index - 2 }
        guard source.subtitles.indices.contains(at), let url = URL(string: source.subtitles[at].url) else { return .error(404, "No such subtitle.") }
        let data: Data
        do {
            data = try await HTTPClient.shared.get(url, timeout: 15, limit: Limits.subtitle,
                                                   destination: .outside(home: source.subtitles[at].originHome))
        } catch let refused as OutboundGuard.Refused {
            log.warning("subtitle refused (\(refused.reason))")
            return .error(502, "That subtitle's address cannot be fetched by the server.")
        } catch is TooLarge {
            return .error(502, "That subtitle is too large.")
        }
        let vtt = url.path.lowercased().hasSuffix(".vtt")
        return APIResponse(status: 200, headers: ["Content-Type": vtt ? "text/vtt; charset=utf-8" : "application/x-subrip; charset=utf-8"], body: .data(data))
    }

    // MARK: - Progress

    private struct Report {
        var itemId: String?
        var sourceId: String?
        var session: String?
        var position: Int64?
        var runtime: Int64?
    }

    private func report(_ r: APIRequest, itemId: String?) -> Report {
        let b = r.json
        func number(_ key: String) -> Int64? {
            if let n = APIRequest.number(b[key]) { return Int64(n) }
            return r.q(key).flatMap { Int64($0) }
        }
        return Report(itemId: itemId ?? (b["itemid"] as? String) ?? r.q("itemId"),
                      sourceId: (b["mediasourceid"] as? String) ?? r.q("mediaSourceId"),
                      session: (b["playsessionid"] as? String) ?? r.q("playSessionId"),
                      position: number("positionticks"), runtime: number("runtimeticks"))
    }

    private func reportedTitle(_ rep: Report) async -> Title? {
        if let id = rep.itemId, let t = await catalog.title(id) { return t }
        if let s = rep.session, let play = await playing.get(s) { return await catalog.title(play.itemId) }
        return nil
    }

    func reportStart(_ r: APIRequest, _ caller: Caller, itemId: String? = nil) async throws -> APIResponse {
        let rep = report(r, itemId: itemId)
        guard let t = await reportedTitle(rep) else { return .empty() }
        let userId = caller.user.id
        var d = store.userData(userId, t.id)
        d.lastPlayed = Date().timeIntervalSince1970
        if let p = rep.position { d.positionTicks = max(0, p) }
        if let rt = rep.runtime, rt > 0 { d.runtimeTicks = rt }
        try store.saveUserData(userId, t.id, d)
        if let s = rep.session { await playing.start(s, .init(userId: userId, itemId: t.id, sourceId: rep.sourceId, lastReport: Date())) }
        // The release being played is the one the next episode should come from.
        if t.kind == .episode, let series = t.seriesId, let sid = rep.sourceId, let source = await resolver.source(sid, for: t),
           let group = source.source.stream.bingeGroup, !group.isEmpty {
            store.setBingeGroup(userId: userId, seriesId: series, group)
        }
        // While this episode plays, the next one's sources are found.
        if t.kind == .episode, let next = await catalog.nextEpisode(after: t) {
            await resolver.prefetch(next)
            log.info("finding sources ahead for \(next.seriesName ?? "") S\(next.season ?? 0)E\(next.episode ?? 0)")
        }
        log.info("\(caller.user.name) started \(t.name)")
        return .empty()
    }

    func reportProgress(_ r: APIRequest, _ caller: Caller, itemId: String? = nil) async throws -> APIResponse {
        let rep = report(r, itemId: itemId)
        guard let t = await reportedTitle(rep), let p = rep.position else { return .empty() }
        var d = store.userData(caller.user.id, t.id)
        d.positionTicks = max(0, p)
        d.lastPlayed = Date().timeIntervalSince1970
        if let rt = rep.runtime, rt > 0 { d.runtimeTicks = rt }
        try store.saveUserData(caller.user.id, t.id, d)
        return .empty()
    }

    /// Stopped: past 90% the title is played and starts from the beginning next time; under 5%
    /// it is not kept as started (Jellyfin's own limits).
    func reportStopped(_ r: APIRequest, _ caller: Caller, itemId: String? = nil) async throws -> APIResponse {
        let rep = report(r, itemId: itemId)
        guard let t = await reportedTitle(rep) else { return .empty() }
        var d = store.userData(caller.user.id, t.id)
        if let rt = rep.runtime, rt > 0 { d.runtimeTicks = rt }
        let position = rep.position ?? d.positionTicks
        var total = d.runtimeTicks ?? t.runtimeMinutes.map { Int64($0) * 60 * ItemMapper.ticksPerSecond }
        if total == nil, let sid = rep.sourceId, let probe = await probes.result(StableID.normalise(sid)), let seconds = probe.duration {
            total = Int64(seconds * Double(ItemMapper.ticksPerSecond))
        }
        d.lastPlayed = Date().timeIntervalSince1970
        if let total, total > 0 {
            let share = Double(position) / Double(total)
            if share >= 0.9 {
                d.played = true
                d.playCount += 1
                d.positionTicks = 0
            } else if share < 0.05 {
                d.positionTicks = 0
            } else {
                d.positionTicks = position
            }
        } else {
            d.positionTicks = position
        }
        try store.saveUserData(caller.user.id, t.id, d)
        if let s = rep.session { await playing.end(s) }
        log.info("\(caller.user.name) stopped \(t.name)\(d.played ? " (played)" : "")")
        return .empty()
    }
}
