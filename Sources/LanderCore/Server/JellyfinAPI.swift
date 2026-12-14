import Foundation

extension Lander {
    // MARK: - Routing

    func route(_ r: APIRequest) async throws -> APIResponse {
        let path = Path(r.path)
        let method = r.method == "HEAD" ? "GET" : r.method
        if method == "OPTIONS" {
            return APIResponse(status: 204, headers: [
                "Access-Control-Allow-Methods": "GET, POST, DELETE, HEAD, OPTIONS",
                "Access-Control-Allow-Headers": "Authorization, X-Emby-Authorization, X-Emby-Token, X-MediaBrowser-Token, Content-Type, Range",
            ])
        }

        // Open to anyone: what clients ask before signing in, pictures, and the dashboard page.
        if path.isEmpty { return .redirect("/web/") }
        if method == "GET", path.match("health") != nil { return .text("OK") }
        if method == "GET", path.lower.first == "web" { return .html(DashboardPage.html) }
        if path.lower.first == "lander" { return try await dashboardAPI(r, path) }
        if method == "GET", path.match("system/info/public") != nil { return .json(publicInfo(r)) }
        if path.match("system/ping") != nil { return .json(Self.productName) }
        if method == "GET", path.match("branding/configuration") != nil {
            return .object(["LoginDisclaimer": "", "CustomCss": "", "SplashscreenEnabled": false])
        }
        if method == "GET", path.match("branding/css") != nil || path.match("branding/css.css") != nil { return .text("", type: "text/css") }
        if method == "GET", path.match("quickconnect/enabled") != nil { return .json(false) }
        if method == "GET", path.match("users/public") != nil { return .object([]) }
        if method == "POST", path.match("users/authenticatebyname") != nil { return try authenticate(r) }
        if method == "GET", let p = path.match("items/*/images/*") ?? path.match("items/*/images/*/*") { return try await image(r, id: p[0], type: p[1]) }
        if method == "GET", path.match("users/*/images/*") != nil { return .error(404, "No picture.") }

        // Everything else needs a signed-in user.
        let caller = try authorise(r)
        let userId = caller.user.id

        switch method {
        case "GET":
            if path.match("system/info") != nil {
                var info = systemInfo(r, caller)
                info.landerStatus = await status()
                return .json(info)
            }
            if path.match("system/endpoint") != nil { return .object(["IsLocal": true, "IsInNetwork": true]) }
            if path.match("users/me") != nil { return .json(userDto(caller.user)) }
            if path.match("users") != nil {
                return .json(caller.user.isAdmin ? store.users().map(userDto) : [userDto(caller.user)])
            }
            if path.match("userviews") != nil || path.match("users/*/views") != nil { return .json(await views(r, userId)) }
            if path.match("userviews/groupingoptions") != nil || path.match("users/*/groupingoptions") != nil { return .object([]) }
            if path.match("library/mediafolders") != nil { return .json(await views(r, userId)) }
            if path.match("library/virtualfolders") != nil { return .object([]) }
            if path.match("items") != nil || path.match("users/*/items") != nil { return .json(try await items(r, userId)) }
            if path.match("items/root") != nil || path.match("users/*/items/root") != nil { return .json(rootFolder()) }
            if path.match("items/resume") != nil || path.match("useritems/resume") != nil || path.match("users/*/items/resume") != nil {
                return .json(await resume(r, userId))
            }
            if path.match("items/latest") != nil || path.match("users/*/items/latest") != nil { return .json(await latest(r, userId)) }
            if path.match("items/counts") != nil {
                let all = await catalog.allLibraryTitles()
                return .object(["MovieCount": all.filter { $0.kind == .movie }.count, "SeriesCount": all.filter { $0.kind == .series }.count,
                                "EpisodeCount": 0, "ItemCount": all.count])
            }
            if path.match("items/filters") != nil { return try await filters(r, userId, legacy: true) }
            if path.match("items/filters2") != nil { return try await filters(r, userId, legacy: false) }
            if path.match("genres") != nil { return try await genres(r, userId) }
            if path.match("persons") != nil || path.match("studios") != nil || path.match("artists") != nil { return .json(Self.emptyResult) }
            if path.match("shows/nextup") != nil { return .json(await nextUp(r, userId)) }
            if let p = path.match("shows/*/seasons") { return .json(try await seasons(r, userId, seriesId: p[0])) }
            if let p = path.match("shows/*/episodes") { return .json(try await episodes(r, userId, seriesId: p[0])) }
            if path.match("search/hints") != nil { return try await searchHints(r, userId) }
            if let p = path.match("videos/*/*/subtitles/*/stream.*") ?? path.match("videos/*/*/subtitles/*/*/stream.*") {
                return try await subtitle(sourceId: p[1], index: Int(p[2]) ?? -1, itemId: p[0])
            }
            if let p = path.match("items/*/playbackinfo") { return try await playbackInfo(r, caller, itemId: p[0]) }
            if let p = path.match("videos/*/stream") ?? path.match("videos/*/stream.*") ?? path.match("items/*/download") {
                return try await stream(r, itemId: p[0])
            }
            if let p = path.match("items/*/userdata") ?? path.match("useritems/*/userdata") ?? path.match("users/*/items/*/userdata").map({ [$0[1]] }) {
                return try await userDataAnswer(userId, p[0])
            }
            if path.match("items/*/intros") != nil || path.match("users/*/items/*/intros") != nil { return .json(Self.emptyResult) }
            if path.match("items/*/similar") != nil || path.match("movies/*/similar") != nil || path.match("shows/*/similar") != nil {
                return .json(Self.emptyResult)
            }
            if let p = path.match("items/*/localtrailers") ?? path.match("users/*/items/*/localtrailers").map({ [$0[1]] }) {
                return .json(try await localTrailers(r, userId, p[0]))
            }
            if path.match("items/*/specialfeatures") != nil || path.match("users/*/items/*/specialfeatures") != nil {
                return .object([])
            }
            if path.match("items/*/thememedia") != nil {
                let none: [String: Any] = ["Items": [], "TotalRecordCount": 0, "StartIndex": 0, "OwnerId": "00000000000000000000000000000000"]
                return .object(["ThemeVideosResult": none, "ThemeSongsResult": none, "SoundtrackSongsResult": none])
            }
            if let p = path.match("items/*/ancestors") { return .json(try await ancestors(userId, p[0])) }
            if path.match("mediasegments/*") != nil { return .json(Self.emptyResult) }
            if let p = path.match("displaypreferences/*") { return .object(displayPreferences(p[0], r)) }
            if path.match("sessions") != nil { return .json([sessionDto(caller)]) }
            if path.lower.first == "localization" || path.match("plugins") != nil || path.match("packages") != nil
                || path.match("scheduledtasks") != nil {
                return .object([])
            }
            if let p = path.match("users/*") { return try userAnswer(caller, p[0]) }
            // Last: a single item, by either path.
            if let p = path.match("items/*") ?? path.match("users/*/items/*").map({ [$0[1]] }) ?? path.match("useritems/*") {
                return .json(try await item(r, userId, p[0]))
            }
        case "POST", "DELETE":
            let remove = method == "DELETE"
            if let p = path.match("items/*/playbackinfo"), !remove { return try await playbackInfo(r, caller, itemId: p[0]) }
            if path.match("sessions/playing") != nil { return try await reportStart(r, caller) }
            if path.match("sessions/playing/progress") != nil { return try await reportProgress(r, caller) }
            if path.match("sessions/playing/stopped") != nil { return try await reportStopped(r, caller) }
            if path.match("sessions/playing/ping") != nil { return .empty() }
            if let p = path.match("users/*/playingitems/*").map({ [$0[1]] }) ?? path.match("playingitems/*") {
                return remove ? try await reportStopped(r, caller, itemId: p[0]) : try await reportStart(r, caller, itemId: p[0])
            }
            if let p = path.match("users/*/playingitems/*/progress").map({ [$0[1]] }) ?? path.match("playingitems/*/progress") {
                return try await reportProgress(r, caller, itemId: p[0])
            }
            if let p = path.match("users/*/favoriteitems/*").map({ [$0[1]] }) ?? path.match("userfavoriteitems/*") {
                return try await setFavorite(userId, p[0], !remove)
            }
            if let p = path.match("users/*/playeditems/*").map({ [$0[1]] }) ?? path.match("userplayeditems/*") {
                return try await setPlayed(userId, p[0], !remove)
            }
            if let p = path.match("users/*/items/*/userdata").map({ [$0[1]] }) ?? path.match("useritems/*/userdata") ?? path.match("items/*/userdata") {
                return try await updateUserData(r, userId, p[0])
            }
            if let p = path.match("users/*/items/*/rating").map({ [$0[1]] }) ?? path.match("useritems/*/rating") {
                return try await userDataAnswer(userId, p[0])
            }
            if path.match("sessions/capabilities") != nil || path.match("sessions/capabilities/full") != nil { return .empty() }
            if path.match("sessions/logout") != nil {
                store.deleteSession(caller.session.token)
                return .empty()
            }
            if path.match("displaypreferences/*") != nil { return .empty() }
            if let p = path.match("users/*/password") { return try changePassword(r, caller, p[0]) }
        default:
            break
        }
        return .error(404, "Not found.")
    }

    static let productName = "Jellyfin Server"
    static var emptyResult: BaseItemDtoQueryResult { BaseItemDtoQueryResult(items: [], totalRecordCount: 0, startIndex: 0) }

    // MARK: - Server and users

    func localAddress(_ r: APIRequest) -> String {
        if let url = config.publicURL, !url.isEmpty { return url.hasSuffix("/") ? String(url.dropLast()) : url }
        let host = r.headers["x-forwarded-host"] ?? r.headers["host"] ?? "localhost:\(config.port)"
        let scheme = r.headers["x-forwarded-proto"] ?? "http"
        return "\(scheme)://\(host)"
    }

    func publicInfo(_ r: APIRequest) -> PublicSystemInfo {
        PublicSystemInfo(localAddress: localAddress(r), serverName: serverName, version: Self.jellyfinVersion, productName: Self.productName,
                         operatingSystem: Self.operatingSystem, id: serverId, startupWizardCompleted: true)
    }

    static var operatingSystem: String {
        #if os(Linux)
        return "Linux"
        #else
        return "Darwin"
        #endif
    }

    func systemInfo(_ r: APIRequest, _ caller: Caller) -> SystemInfo {
        SystemInfo(localAddress: localAddress(r), serverName: serverName, version: Self.jellyfinVersion, productName: Self.productName,
                   operatingSystem: Self.operatingSystem, id: serverId, startupWizardCompleted: true, operatingSystemDisplayName: Self.operatingSystem,
                   packageName: "Lander \(LanderVersion.version)", webSocketPortNumber: config.port,
                   programDataPath: caller.user.isAdmin ? config.dataDirectory : nil, systemArchitecture: Self.architecture)
    }

    static var architecture: String {
        #if arch(arm64)
        return "Arm64"
        #else
        return "X64"
        #endif
    }

    /// What Lander has to play with, and what is missing.
    func status() async -> LanderStatus {
        let addons = await catalog.addons().filter(\.enabled)
        let streams = addons.contains { $0.provides(.stream) }
        let libraries = !(await catalog.allLibraries()).isEmpty
        let metadata = await catalog.hasMetadataSource()
        var missing: [String] = []
        if addons.isEmpty { missing.append("no addons are added") }
        else if !streams { missing.append("no addon gives sources to play") }
        if !libraries { missing.append("no library is chosen") }
        if !metadata { missing.append("there is no metadata source (an addon, the built-in Cinemeta or a TMDB key)") }
        let message = missing.isEmpty ? nil : "This server " + (streams ? "can play titles, but " : "has nothing to play yet: ") + missing.joined(separator: ", ") + "."
        return LanderStatus(hasAddons: !addons.isEmpty, hasStreamAddons: streams, hasLibraries: libraries, hasMetadata: metadata,
                            readyToPlay: streams, message: message)
    }

    func userDto(_ u: User) -> UserDto {
        UserDto(name: u.name, serverId: serverId, serverName: serverName, id: u.id,
                lastLoginDate: u.lastLogin.map { ISO8601Day.jellyfin(Date(timeIntervalSince1970: $0)) },
                lastActivityDate: u.lastActivity.map { ISO8601Day.jellyfin(Date(timeIntervalSince1970: $0)) },
                policy: UserPolicy(isAdministrator: u.isAdmin))
    }

    func sessionDto(_ c: Caller) -> SessionInfoDto {
        let now = ISO8601Day.jellyfin(Date())
        return SessionInfoDto(id: StableID.make("session:\(c.session.token)"), userId: c.user.id, userName: c.user.name, client: c.session.client,
                              lastActivityDate: now, lastPlaybackCheckIn: now, deviceName: c.session.deviceName, deviceId: c.session.deviceId,
                              applicationVersion: c.session.version, serverId: serverId)
    }

    func authenticate(_ r: APIRequest) throws -> APIResponse {
        let body = r.json
        let name = (body["username"] as? String) ?? r.q("username") ?? ""
        let password = (body["pw"] as? String) ?? (body["password"] as? String) ?? r.q("pw") ?? ""
        guard let user = store.user(named: name), PasswordHash.verify(password, against: user.passwordHash) else {
            log.info("sign-in refused")
            return .error(401, "Invalid user name or password.")
        }
        let info = ClientInfo(r)
        let now = Date().timeIntervalSince1970
        let session = Session(token: Random.hex(16), userId: user.id, deviceId: info.deviceId.isEmpty ? Random.hex(8) : info.deviceId,
                              deviceName: info.device, client: info.client, version: info.version, created: now, lastSeen: now)
        try store.addSession(session)
        store.touchLogin(user.id)
        log.info("\(user.name) signed in from \(info.client) on \(info.device)")
        let caller = Caller(user: user, session: session)
        return .json(AuthenticationResult(user: userDto(user), sessionInfo: sessionDto(caller), accessToken: session.token, serverId: serverId))
    }

    func authorise(_ r: APIRequest) throws -> Caller {
        guard let token = ClientInfo(r).token, let session = store.session(token: token), let user = store.user(id: session.userId) else {
            throw LanderError("Unauthorized", status: 401)
        }
        if Date().timeIntervalSince1970 - session.lastSeen > 60 { store.touchSession(token, userId: user.id) }
        return Caller(user: user, session: session)
    }

    func userAnswer(_ caller: Caller, _ id: String) throws -> APIResponse {
        guard let u = store.user(id: id), u.id == caller.user.id || caller.user.isAdmin else { throw LanderError("No such user.", status: 404) }
        return .json(userDto(u))
    }

    func changePassword(_ r: APIRequest, _ caller: Caller, _ id: String) throws -> APIResponse {
        let body = r.json
        guard let u = store.user(id: id), u.id == caller.user.id || caller.user.isAdmin else { throw LanderError("No such user.", status: 404) }
        let current = body["currentpw"] as? String ?? ""
        guard caller.user.isAdmin || PasswordHash.verify(current, against: u.passwordHash) else { throw LanderError("Wrong password.", status: 403) }
        guard let new = body["newpw"] as? String, !new.isEmpty else { throw LanderError("A new password is needed.") }
        try store.setPassword(userId: u.id, password: new, rounds: config.passwordRounds)
        return .empty()
    }

    // MARK: - Mapping

    func mapper(_ userId: String, _ list: [Title], fields: Set<String>) async -> ItemMapper {
        let family = await catalog.family(of: list)
        let data = store.userData(userId)
        var unplayed: [String: Int] = [:]
        for (folder, episodes) in family.episodes { unplayed[folder] = episodes.filter { data[$0]?.played != true }.count }
        return ItemMapper(serverId: serverId, userData: data, parents: family.parents, childCounts: family.childCounts, unplayed: unplayed,
                          libraryOf: family.libraryOf, fields: fields)
    }

    func fields(_ r: APIRequest) -> Set<String> { Set(r.list("fields").map { $0.lowercased() }) }

    func dtos(_ userId: String, _ list: [Title], _ r: APIRequest, extraFields: Set<String> = []) async -> [BaseItemDto] {
        let m = await mapper(userId, list, fields: fields(r).union(extraFields))
        var out: [BaseItemDto] = []
        for t in list {
            var d = m.dto(t)
            if let imdb = t.imdb, t.kind == .movie || t.kind == .series, case .some(let trailer?) = await trailers.known(imdb) {
                setTrailer(&d, trailer, t)
            }
            // Lists carry sources only when they were found already: listing never waits on addons.
            if m.wants("MediaSources"), t.kind.isPlayable, let found = await resolver.cached(t), !found.isEmpty {
                d.mediaSources = await mediaSources(t, found)
            }
            out.append(d)
        }
        return out
    }

    func libraryDto(_ lib: LibraryInfo, _ items: [Title]) -> BaseItemDto {
        var d = BaseItemDto(id: lib.id, type: "CollectionFolder", mediaType: "Unknown")
        d.name = lib.name
        d.serverId = serverId
        d.collectionType = lib.collectionType
        d.isFolder = true
        d.childCount = items.count
        d.recursiveItemCount = items.count
        d.sortName = lib.name.lowercased()
        d.displayPreferencesId = lib.id
        d.parentId = rootFolderId
        d.locationType = "FileSystem"
        d.playAccess = "Full"
        d.dateCreated = ISO8601Day.jellyfin(Date(timeIntervalSince1970: lib.refreshed ?? 0))
        d.etag = StableID.tag("\(lib.name)|\(items.first?.id ?? "")")
        // The library's picture is its first title's backdrop.
        if let first = items.first(where: { $0.backdrop != nil }), let tag = ItemMapper.tag(first.backdrop) {
            d.imageTags = ["Primary": tag]
            d.primaryImageAspectRatio = 16.0 / 9.0
        } else {
            d.imageTags = [:]
        }
        d.backdropImageTags = []
        d.userData = UserItemDataDto(playbackPositionTicks: 0, playCount: 0, isFavorite: false, played: false, key: lib.id, itemId: lib.id)
        return d
    }

    var rootFolderId: String { StableID.make("root") }

    func rootFolder() -> BaseItemDto {
        var d = BaseItemDto(id: rootFolderId, type: "UserRootFolder", mediaType: "Unknown")
        d.name = "Media Folders"
        d.serverId = serverId
        d.isFolder = true
        d.imageTags = [:]
        d.backdropImageTags = []
        d.locationType = "FileSystem"
        return d
    }

    func views(_ r: APIRequest, _ userId: String) async -> BaseItemDtoQueryResult {
        var list: [BaseItemDto] = []
        for lib in await catalog.allLibraries() {
            list.append(libraryDto(lib, await catalog.items(inLibrary: lib.id)))
        }
        return BaseItemDtoQueryResult(items: list, totalRecordCount: list.count, startIndex: 0)
    }

    // MARK: - Items

    /// Jellyfin's item type names, as `IncludeItemTypes` uses them.
    static func kinds(_ names: [String]) -> Set<ItemKind>? {
        guard !names.isEmpty else { return nil }
        var out = Set<ItemKind>()
        for n in names.map({ $0.lowercased() }) {
            switch n {
            case "movie": out.insert(.movie)
            case "series": out.insert(.series)
            case "season": out.insert(.season)
            case "episode": out.insert(.episode)
            case "video": out.formUnion([.movie, .episode])
            default: break
            }
        }
        return out
    }

    func items(_ r: APIRequest, _ userId: String) async throws -> BaseItemDtoQueryResult {
        let include = Self.kinds(r.list("includeItemTypes"))
        let exclude = Self.kinds(r.list("excludeItemTypes")) ?? []
        let recursive = r.bool("recursive") ?? false
        var keepOrder = false
        var base: [Title]
        let ids = r.list("ids")
        let term = r.q("searchTerm")

        let providerRefs = r.list("anyProviderIdEquals").compactMap(Catalog.ProviderRef.init)
        if !providerRefs.isEmpty {
            // A title looked up by its IMDb, TMDB or TVDB id: any title the addons can describe,
            // whether or not a library lists it.
            let started = Date()
            base = await catalog.lookup(providerRefs, kinds: include ?? [.movie, .series])
            log.debug("lookup \(providerRefs.map { "\($0.provider.rawValue).\($0.value)" }.joined(separator: ",")) (\((include ?? []).map(\.rawValue).joined(separator: ","))): \(base.map(\.name)) in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
            keepOrder = true
        } else if r.q("anyProviderIdEquals") != nil {
            base = []
        } else if !ids.isEmpty {
            base = await catalog.titles(ids)
            keepOrder = true
        } else if let parent = r.q("parentId").map(StableID.normalise) {
            if parent == rootFolderId {
                let views = await self.views(r, userId)
                return views
            } else if await catalog.library(parent) != nil {
                base = await catalog.items(inLibrary: parent)
                keepOrder = true
                if recursive, let include, include.contains(.episode) || include.contains(.season) {
                    var all: [Title] = []
                    for show in base where show.kind == .series {
                        all += include.contains(.season) ? await catalog.seasons(of: show.id) : await catalog.episodes(of: show.id)
                    }
                    base += all
                }
            } else if let folder = await catalog.title(parent) {
                switch folder.kind {
                case .series:
                    let wantsEpisodes = recursive || include?.contains(.episode) == true
                    // One episode asked for by its numbers (`ParentIndexNumber`, `IndexNumber`, as
                    // Jellyfin takes them): only that season is listed, and a stale list that lacks
                    // the episode is read again first (`Catalog.episodes(of:season:episode:)`).
                    let season = r.int("parentindexnumber")
                    let number = season == nil ? nil : r.int("indexnumber")
                    base = wantsEpisodes ? await catalog.episodes(of: folder.id, season: season, episode: number) : await catalog.seasons(of: folder.id)
                    if let number, wantsEpisodes { base = base.filter { $0.episode == number } }
                    if recursive, season == nil, include?.contains(.season) == true { base += await catalog.seasons(of: folder.id) }
                case .season:
                    base = await catalog.episodes(of: folder.seriesId ?? "", seasonId: folder.id)
                default:
                    base = []
                }
                keepOrder = true
            } else {
                base = []
            }
        } else if let term {
            log.debug("search \"\(term)\" (\((include ?? []).map(\.rawValue).joined(separator: ",")))")
            let kinds = include ?? [.movie, .series]
            base = await catalog.search(term, kinds: kinds.intersection([.movie, .series]).isEmpty ? [.movie, .series] : kinds.intersection([.movie, .series]),
                                        limit: max(r.int("limit") ?? 50, 50))
            if kinds.contains(.episode) {
                let data = store.userData(userId)
                let episodes = await catalog.titles(Array(data.keys)).filter { $0.kind == .episode && Catalog.fold($0.name).contains(Catalog.fold(term)) }
                base += episodes
            }
            keepOrder = true
        } else if recursive || include != nil {
            // Everything in the libraries, plus whatever this user has played or marked.
            base = await catalog.allLibraryTitles()
            let known = Set(base.map(\.id))
            let data = store.userData(userId)
            let marked = await catalog.titles(data.filter { $0.value.favorite || $0.value.played || $0.value.positionTicks > 0 }.map(\.key))
            base += marked.filter { !known.contains($0.id) }
            keepOrder = true
        } else {
            return await views(r, userId)
        }

        // Filters.
        if let include { base = base.filter { include.contains($0.kind) } }
        if !exclude.isEmpty { base = base.filter { !exclude.contains($0.kind) } }
        if let term, ids.isEmpty, r.q("parentId") != nil {
            let needle = Catalog.fold(term)
            base = base.filter { Catalog.fold($0.name).contains(needle) }
        }
        let data = store.userData(userId)
        var filters = Set(r.list("filters").map { $0.lowercased() })
        if let fav = r.bool("isFavorite") { filters.insert(fav ? "isfavorite" : "isnotfavorite") }
        if let played = r.bool("isPlayed") { filters.insert(played ? "isplayed" : "isunplayed") }
        if !filters.isEmpty {
            let m = await mapper(userId, base, fields: [])
            base = base.filter { t in
                let d = m.userDataDto(t)
                if filters.contains("isfavorite"), !d.isFavorite { return false }
                if filters.contains("isnotfavorite"), d.isFavorite { return false }
                if filters.contains("isplayed"), !d.played { return false }
                if filters.contains("isunplayed"), d.played { return false }
                if filters.contains("isresumable"), !(d.playbackPositionTicks > 0 && !d.played) { return false }
                if filters.contains("isfolder"), !t.kind.isFolder { return false }
                if filters.contains("isnotfolder"), t.kind.isFolder { return false }
                return true
            }
        }
        let genres = Set(r.list("genres").map { $0.lowercased() })
        if !genres.isEmpty { base = base.filter { !genres.isDisjoint(with: $0.genres.map { $0.lowercased() }) } }
        let years = Set(r.list("years").compactMap { Int($0) })
        if !years.isEmpty { base = base.filter { $0.year.map(years.contains) ?? false } }
        if let start = r.q("nameStartsWith")?.lowercased() { base = base.filter { $0.sortName.hasPrefix(start) } }
        if let start = r.q("nameStartsWithOrGreater")?.lowercased() { base = base.filter { $0.sortName >= start } }
        if let less = r.q("nameLessThan")?.lowercased() { base = base.filter { $0.sortName < less } }
        if r.list("mediaTypes").contains(where: { $0.lowercased() == "video" }) { base = base.filter { $0.kind.isPlayable } }
        if r.bool("hasImdbId") == true { base = base.filter { $0.imdb != nil } }
        if r.bool("hasTmdbId") == true { base = base.filter { $0.tmdb != nil } }

        // Sorting: by the request's fields, else in the library's (the catalogue's) order.
        let sortBy = r.list("sortBy").map { $0.lowercased() }
        if !sortBy.isEmpty {
            base = Self.sorted(base, by: sortBy, orders: r.list("sortOrder").map { $0.lowercased() }, data: data)
        } else if !keepOrder {
            base.sort { $0.sortName < $1.sortName }
        }
        var seen = Set<String>()
        base = base.filter { seen.insert($0.id).inserted }

        let total = base.count
        let start = max(0, r.int("startIndex") ?? 0)
        var page = start < base.count ? Array(base[start...]) : []
        if let limit = r.int("limit"), limit >= 0 { page = Array(page.prefix(limit)) }
        return BaseItemDtoQueryResult(items: await dtos(userId, page, r), totalRecordCount: total, startIndex: start)
    }

    static func sorted(_ list: [Title], by keys: [String], orders: [String], data: [String: UserItemData]) -> [Title] {
        if keys.contains("random") { return list.shuffled() }
        return list.enumerated().sorted { a, b in
            for (i, key) in keys.enumerated() {
                let descending = (orders.indices.contains(i) ? orders[i] : orders.last ?? "ascending") == "descending"
                let c = compare(a.element, b.element, key, data)
                if c != 0 { return descending ? c > 0 : c < 0 }
            }
            return a.offset < b.offset
        }.map(\.element)
    }

    private static func cmp<T: Comparable>(_ a: T?, _ b: T?) -> Int {
        switch (a, b) {
        case let (x?, y?): return x == y ? 0 : (x < y ? -1 : 1)
        case (nil, nil): return 0
        case (nil, _): return -1
        case (_, nil): return 1
        }
    }

    static func compare(_ a: Title, _ b: Title, _ key: String, _ data: [String: UserItemData]) -> Int {
        switch key {
        case "sortname", "name", "seriessortname": return cmp(a.sortName, b.sortName)
        case "datecreated": return cmp(a.added, b.added)
        case "premieredate", "productionyear": return cmp(a.premiere ?? a.year.map { "\($0)" }, b.premiere ?? b.year.map { "\($0)" })
        case "communityrating", "criticrating": return cmp(a.rating, b.rating)
        case "runtime": return cmp(a.runtimeMinutes, b.runtimeMinutes)
        case "officialrating": return cmp(a.officialRating, b.officialRating)
        case "dateplayed", "datelastcontentadded": return cmp(data[a.id]?.lastPlayed, data[b.id]?.lastPlayed)
        case "playcount": return cmp(data[a.id]?.playCount, data[b.id]?.playCount)
        case "indexnumber": return cmp(a.episode ?? a.season, b.episode ?? b.season)
        case "parentindexnumber": return cmp(a.season, b.season)
        case "airedepisodeorder": return cmp(a.season.map { $0 * 10000 + (a.episode ?? 0) }, b.season.map { $0 * 10000 + (b.episode ?? 0) })
        default: return 0
        }
    }

    func item(_ r: APIRequest, _ userId: String, _ id: String) async throws -> BaseItemDto {
        let id = StableID.normalise(id)
        if id == rootFolderId { return rootFolder() }
        if let lib = await catalog.library(id) { return libraryDto(lib, await catalog.items(inLibrary: lib.id)) }
        guard var t = await catalog.title(id) else {
            // Not a title: perhaps a title's trailer.
            if let owner = await catalog.title(trailerId: id), let trailer = await trailerFor(owner) { return trailerDto(owner, trailer) }
            throw LanderError("No such item.", status: 404)
        }
        // Its trailer is asked for beside everything else, and waited for only a moment.
        let trailers = self.trailers
        let trailerTask: Task<Trailer?, Never>? = (t.kind == .movie || t.kind == .series) ? t.imdb.map { imdb in Task { await trailers.trailer(imdb) } } : nil
        // A title opened: its full details are read now if they never were.
        if t.kind == .movie || t.kind == .series {
            await catalog.ensureDetails(t.id)
            t = await catalog.title(id) ?? t
        }
        var d = (await dtos(userId, [t], r, extraFields: ["people"])).first!
        if let trailerTask, let imdb = t.imdb {
            if let trailer = await Catalog.trailer(of: trailerTask, within: 1.5) {
                setTrailer(&d, trailer, t)
            } else if case .some(let known?) = await trailers.known(imdb) {
                setTrailer(&d, known, t)
            }
        }
        if t.kind.isPlayable {
            // The page is open: find its sources now, so Play is a redirect. A client that asks
            // for MediaSources outright waits for them; one that does not waits a moment, then
            // gets a stand-in that Play resolves.
            let group = await bingeGroup(userId, t)
            let explicit = fields(r).contains("mediasources")
            let found = await resolver.resolve(t, group: group, budget: explicit ? nil : 1.5)
            if let top = found.first, await probes.result(top.id) == nil {
                let probes = self.probes
                Task { await probes.probe(top) }
            }
            if !found.isEmpty {
                d.mediaSources = await mediaSources(t, found)
            } else if !explicit {
                d.mediaSources = [placeholderSource(t)]
            } else {
                d.mediaSources = []
            }
            if let first = d.mediaSources?.first {
                d.mediaStreams = first.mediaStreams
                d.container = first.container
                d.path = first.path
                d.hasSubtitles = first.mediaStreams.contains { $0.type == "Subtitle" }
                if d.runTimeTicks == nil { d.runTimeTicks = first.runTimeTicks }
                if let video = first.mediaStreams.first(where: { $0.type == "Video" }) {
                    d.width = video.width
                    d.height = video.height
                    d.isHD = (video.height ?? 0) >= 720
                }
            }
            if let found = found.first, let probe = await probes.result(found.id) {
                d.chapters = probe.chapters.map { ChapterInfo(startPositionTicks: Int64($0.start * Double(ItemMapper.ticksPerSecond)), name: $0.name) }
            }
        }
        return d
    }

    /// A source for a title whose sources are still being found: Play resolves it to the best.
    func placeholderSource(_ t: Title) -> MediaSourceInfo {
        var m = MediaSourceInfo()
        m.id = t.id
        m.name = t.name
        m.container = "mkv"
        m.runTimeTicks = t.runtimeMinutes.map { Int64($0) * 60 * ItemMapper.ticksPerSecond }
        var v = MediaStream(type: "Video", index: 0)
        v.isDefault = true
        var a = MediaStream(type: "Audio", index: 1)
        a.isDefault = true
        m.mediaStreams = [v, a]
        m.defaultAudioStreamIndex = 1
        return m
    }

    func ancestors(_ userId: String, _ id: String) async throws -> [BaseItemDto] {
        guard let t = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        var out: [BaseItemDto] = []
        let m = await mapper(userId, [t], fields: [])
        if let season = t.seasonId.flatMap({ m.parents[$0] }) { out.append(m.dto(season)) }
        if let series = t.seriesId.flatMap({ m.parents[$0] }) { out.append(m.dto(series)) }
        let top = t.seriesId ?? t.id
        if let libId = await catalog.libraryIds(containing: top).first, let lib = await catalog.library(libId) {
            out.append(libraryDto(lib, await catalog.items(inLibrary: libId)))
        }
        out.append(rootFolder())
        return out
    }

    func seasons(_ r: APIRequest, _ userId: String, seriesId: String) async throws -> BaseItemDtoQueryResult {
        guard let show = await catalog.title(seriesId), show.kind == .series else { throw LanderError("No such show.", status: 404) }
        let list = await catalog.seasons(of: show.id)
        return BaseItemDtoQueryResult(items: await dtos(userId, list, r), totalRecordCount: list.count, startIndex: 0)
    }

    func episodes(_ r: APIRequest, _ userId: String, seriesId: String) async throws -> BaseItemDtoQueryResult {
        guard let show = await catalog.title(seriesId), show.kind == .series else { throw LanderError("No such show.", status: 404) }
        var list = await catalog.episodes(of: show.id, season: r.int("season"), seasonId: r.q("seasonId"))
        if let from = r.q("startItemId").map(StableID.normalise), let at = list.firstIndex(where: { $0.id == from }) { list = Array(list[at...]) }
        if let played = r.bool("isPlayed") {
            let data = store.userData(userId)
            list = list.filter { (data[$0.id]?.played ?? false) == played }
        }
        let total = list.count
        let start = max(0, r.int("startIndex") ?? 0)
        var page = start < list.count ? Array(list[start...]) : []
        if let limit = r.int("limit") { page = Array(page.prefix(limit)) }
        return BaseItemDtoQueryResult(items: await dtos(userId, page, r), totalRecordCount: total, startIndex: start)
    }

    func resume(_ r: APIRequest, _ userId: String) async -> BaseItemDtoQueryResult {
        let data = store.userData(userId)
        let ids = data.filter { $0.value.positionTicks > 0 && !$0.value.played }.sorted { ($0.value.lastPlayed ?? 0) > ($1.value.lastPlayed ?? 0) }.map(\.key)
        var list = await catalog.titles(ids).filter(\.kind.isPlayable)
        if let include = Self.kinds(r.list("includeItemTypes")) { list = list.filter { include.contains($0.kind) } }
        if let exclude = Self.kinds(r.list("excludeItemTypes")) { list = list.filter { !exclude.contains($0.kind) } }
        let total = list.count
        if let limit = r.int("limit") { list = Array(list.prefix(limit)) }
        return BaseItemDtoQueryResult(items: await dtos(userId, list, r), totalRecordCount: total, startIndex: 0)
    }

    func latest(_ r: APIRequest, _ userId: String) async -> [BaseItemDto] {
        var list: [Title]
        if let parent = r.q("parentId"), await catalog.library(parent) != nil {
            list = await catalog.items(inLibrary: parent)
        } else {
            list = await catalog.allLibraryTitles()
        }
        if let include = Self.kinds(r.list("includeItemTypes")) { list = list.filter { include.contains($0.kind) } }
        if r.bool("isPlayed") == false {
            let data = store.userData(userId)
            list = list.filter { data[$0.id]?.played != true }
        }
        // Newest first; titles added together keep their catalogue order.
        list = list.enumerated().sorted { ($0.element.added, -$0.offset) > ($1.element.added, -$1.offset) }.map(\.element)
        list = Array(list.prefix(r.int("limit") ?? 20))
        return await dtos(userId, list, r)
    }

    /// The next episode to watch of each show this user has been watching, most recent first.
    func nextUp(_ r: APIRequest, _ userId: String) async -> BaseItemDtoQueryResult {
        let data = store.userData(userId)
        let touched = await catalog.titles(Array(data.filter { $0.value.played || $0.value.positionTicks > 0 }.keys)).filter { $0.kind == .episode }
        var lastBySeries: [String: (Title, Double)] = [:]
        for ep in touched {
            guard let series = ep.seriesId, data[ep.id]?.played == true else { continue }
            let at = data[ep.id]?.lastPlayed ?? 0
            if let known = lastBySeries[series], known.1 >= at { continue }
            lastBySeries[series] = (ep, at)
        }
        if let only = r.q("seriesId").map(StableID.normalise) { lastBySeries = lastBySeries.filter { $0.key == only } }
        var next: [(Title, Double)] = []
        for (_, (ep, at)) in lastBySeries {
            var candidate = await catalog.nextEpisode(after: ep)
            while let c = candidate, data[c.id]?.played == true { candidate = await catalog.nextEpisode(after: c) }
            if let candidate { next.append((candidate, at)) }
        }
        var list = next.sorted { $0.1 > $1.1 }.map(\.0)
        let total = list.count
        if let limit = r.int("limit") { list = Array(list.prefix(limit)) }
        return BaseItemDtoQueryResult(items: await dtos(userId, list, r), totalRecordCount: total, startIndex: 0)
    }

    func genres(_ r: APIRequest, _ userId: String) async throws -> APIResponse {
        var list = await catalog.allLibraryTitles()
        if let parent = r.q("parentId"), await catalog.library(parent) != nil { list = await catalog.items(inLibrary: parent) }
        if let include = Self.kinds(r.list("includeItemTypes")) { list = list.filter { include.contains($0.kind) } }
        var counts: [String: Int] = [:]
        for t in list { for g in t.genres { counts[g, default: 0] += 1 } }
        let names = counts.keys.sorted()
        let items: [BaseItemDto] = names.map { name in
            var d = BaseItemDto(id: StableID.make("genre:\(name.lowercased())"), type: "Genre", mediaType: "Unknown")
            d.name = name
            d.serverId = serverId
            d.isFolder = true
            d.childCount = counts[name]
            d.imageTags = [:]
            d.backdropImageTags = []
            return d
        }
        return .json(BaseItemDtoQueryResult(items: items, totalRecordCount: items.count, startIndex: 0))
    }

    func filters(_ r: APIRequest, _ userId: String, legacy: Bool) async throws -> APIResponse {
        var list = await catalog.allLibraryTitles()
        if let parent = r.q("parentId"), await catalog.library(parent) != nil { list = await catalog.items(inLibrary: parent) }
        let genres = Set(list.flatMap(\.genres)).sorted()
        if legacy {
            return .object(["Genres": genres, "Years": Set(list.compactMap(\.year)).sorted(), "OfficialRatings": Set(list.compactMap(\.officialRating)).sorted(),
                            "Tags": [String]()])
        }
        return .object(["Genres": genres.map { ["Name": $0, "Id": StableID.make("genre:\($0.lowercased())")] }, "Tags": [String]()])
    }

    func searchHints(_ r: APIRequest, _ userId: String) async throws -> APIResponse {
        guard let term = r.q("searchTerm") else { return .object(["SearchHints": [], "TotalRecordCount": 0]) }
        let kinds = Self.kinds(r.list("includeItemTypes")) ?? [.movie, .series]
        let found = await catalog.search(term, kinds: kinds.intersection([.movie, .series]), limit: r.int("limit") ?? 30)
        let hints: [[String: Any]] = found.map { t in
            var h: [String: Any] = ["ItemId": t.id, "Id": t.id, "Name": t.name, "Type": t.kind.jellyfinType, "MediaType": t.kind.isPlayable ? "Video" : "Unknown",
                                    "IsFolder": t.kind.isFolder]
            if let y = t.year { h["ProductionYear"] = y }
            if let tag = ItemMapper.tag(t.poster) { h["PrimaryImageTag"] = tag }
            if let tag = ItemMapper.tag(t.backdrop) { h["BackdropImageTag"] = tag; h["BackdropImageItemId"] = t.id }
            return h
        }
        return .object(["SearchHints": hints, "TotalRecordCount": hints.count])
    }

    func displayPreferences(_ id: String, _ r: APIRequest) -> [String: Any] {
        ["Id": id, "SortBy": "SortName", "RememberIndexing": false, "PrimaryImageHeight": 250, "PrimaryImageWidth": 250, "CustomPrefs": [String: String](),
         "ScrollDirection": "Horizontal", "ShowBackdrop": true, "RememberSorting": false, "SortOrder": "Ascending", "ShowSidebar": false,
         "Client": r.q("client") ?? "emby"]
    }

    // MARK: - Pictures

    /// Pictures are never passed through Lander: the client is sent to TMDB's (or the addon's)
    /// own address at the size it asked for.
    func image(_ r: APIRequest, id: String, type: String) async throws -> APIResponse {
        let id = StableID.normalise(id)
        // Open to anyone: an id that cannot be one of Lander's is turned away before any lookup.
        guard StableID.isValid(id) else { return .error(404, "No picture.") }
        let kind = type.lowercased()
        var ref: String?
        var shape = "poster"
        if let lib = await catalog.library(id) {
            ref = await catalog.items(inLibrary: lib.id).first { $0.backdrop != nil }?.backdrop
            shape = "backdrop"
        } else if let t = await catalog.title(id) {
            var parent: Title?
            if let seriesId = t.seriesId { parent = await catalog.title(seriesId) }
            switch kind {
            case "primary":
                switch t.kind {
                case .movie, .series: ref = t.poster
                case .season: ref = t.poster ?? parent?.poster
                case .episode: ref = t.thumb; shape = "still"
                }
            case "backdrop", "art":
                ref = t.backdrop ?? parent?.backdrop
                shape = "backdrop"
            case "thumb":
                ref = t.kind == .episode ? (t.thumb ?? parent?.backdrop) : (t.backdrop ?? parent?.backdrop)
                shape = t.kind == .episode && t.thumb != nil ? "still" : "backdrop"
            case "logo":
                ref = t.logo ?? parent?.logo
                shape = "logo"
            default:
                ref = nil
            }
        } else if let owner = await catalog.title(trailerId: id) {
            // A title's trailer: its title's pictures.
            ref = kind == "logo" ? owner.logo : owner.backdrop ?? owner.poster
            shape = kind == "logo" ? "logo" : (owner.backdrop != nil ? "backdrop" : "poster")
        }
        guard let ref, let url = Self.imageURL(ref, shape: shape, width: r.int("fillWidth") ?? r.int("maxWidth") ?? r.int("width"),
                                                 height: r.int("fillHeight") ?? r.int("maxHeight") ?? r.int("height")) else {
            return .error(404, "No picture.")
        }
        return .redirect(url, cache: true)
    }

    /// A picture's address at about the size wanted. TMDB pictures come in fixed widths: the
    /// smallest at least as wide as asked is used. Cinemeta's (metahub) come small, medium and large.
    static func imageURL(_ ref: String, shape: String, width: Int?, height: Int?) -> String? {
        let aspect: Double = shape == "poster" ? 2.0 / 3.0 : shape == "logo" ? 3.0 : 16.0 / 9.0
        let want = width ?? height.map { Int(Double($0) * aspect) }
        if ref.hasPrefix("tmdb:") {
            let path = String(ref.dropFirst(5))
            let sizes: [Int]
            let fallback: String
            switch shape {
            case "backdrop": sizes = [300, 780, 1280]; fallback = "w1280"
            case "logo": sizes = [92, 154, 185, 300, 500]; fallback = "w500"
            case "still": sizes = [92, 185, 300]; fallback = "w300"
            default: sizes = [92, 154, 185, 342, 500, 780]; fallback = "w500"
            }
            guard let want else { return "https://image.tmdb.org/t/p/\(fallback)\(path)" }
            let size = sizes.first { $0 >= want }.map { "w\($0)" } ?? "original"
            return "https://image.tmdb.org/t/p/\(size)\(path)"
        }
        guard ref.hasPrefix("http") else { return nil }
        if ref.contains("images.metahub.space"), let want {
            let size = want <= 200 ? "small" : (want <= 700 ? "medium" : "large")
            for s in ["small", "medium", "large"] where ref.contains("/\(s)/") {
                return ref.replacingOccurrences(of: "/\(s)/", with: "/\(size)/")
            }
        }
        return ref
    }

    // MARK: - Each user's marks

    func userDataAnswer(_ userId: String, _ id: String) async throws -> APIResponse {
        guard let t = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        let m = await mapper(userId, [t], fields: [])
        return .json(m.userDataDto(t))
    }

    func setFavorite(_ userId: String, _ id: String, _ on: Bool) async throws -> APIResponse {
        guard let t = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        var d = store.userData(userId, t.id)
        d.favorite = on
        try store.saveUserData(userId, t.id, d)
        return try await userDataAnswer(userId, t.id)
    }

    /// Marks a film or episode played (or not); a show or season marks all its episodes.
    func setPlayed(_ userId: String, _ id: String, _ on: Bool) async throws -> APIResponse {
        guard let t = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        var targets: [Title] = [t]
        if t.kind == .series { targets += await catalog.episodes(of: t.id) }
        if t.kind == .season { targets += await catalog.episodes(of: t.seriesId ?? "", seasonId: t.id) }
        let now = Date().timeIntervalSince1970
        for target in targets {
            var d = store.userData(userId, target.id)
            d.played = on
            d.positionTicks = 0
            if on {
                d.playCount = max(d.playCount, 1)
                d.lastPlayed = now
            }
            try store.saveUserData(userId, target.id, d)
        }
        return try await userDataAnswer(userId, t.id)
    }

    func updateUserData(_ r: APIRequest, _ userId: String, _ id: String) async throws -> APIResponse {
        guard let t = await catalog.title(id) else { throw LanderError("No such item.", status: 404) }
        let body = r.json
        if let played = body["played"] as? Bool {
            _ = try await setPlayed(userId, t.id, played)
        }
        var d = store.userData(userId, t.id)
        if let fav = body["isfavorite"] as? Bool { d.favorite = fav }
        if let pos = APIRequest.number(body["playbackpositionticks"]) { d.positionTicks = max(0, Int64(pos)) }
        if let count = APIRequest.number(body["playcount"]) { d.playCount = Int(count) }
        try store.saveUserData(userId, t.id, d)
        return try await userDataAnswer(userId, t.id)
    }
}
