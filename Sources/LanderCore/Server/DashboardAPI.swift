import Foundation

/// The dashboard's own requests, under `/lander/api/`. Everything but the first-start setup needs
/// an admin's token. Addon links are only ever written here, never read back in full: the
/// dashboard shows them with their keys hidden.
extension Lander {
    func dashboardAPI(_ r: APIRequest, _ path: Path) async throws -> APIResponse {
        guard path.lower.count >= 2, path.lower[1] == "api" else { return .error(404, "Not found.") }
        let rest = Path(path.parts.dropFirst(2).joined(separator: "/"))
        let body = r.rawJSON

        if r.method == "GET", rest.match("status") != nil {
            return .object(["needsSetup": store.users().isEmpty, "serverName": serverName, "version": LanderVersion.version])
        }
        if r.method == "POST", rest.match("setup") != nil {
            guard store.users().isEmpty else { throw LanderError("Lander is already set up.", status: 403) }
            let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let password = body["password"] as? String ?? ""
            guard !name.isEmpty, password.count >= 4 else { throw LanderError("Choose a name and a password of at least four characters.") }
            try store.addUser(name: name, password: password, isAdmin: true, rounds: config.passwordRounds)
            log.info("admin user created in the dashboard")
            return .object(["ok": true])
        }

        let caller = try authorise(r)
        guard caller.user.isAdmin else { throw LanderError("Only an admin can do that.", status: 403) }

        switch r.method {
        case "GET":
            if rest.match("state") != nil { return .object(await dashboardState()) }
        case "POST":
            if rest.match("addons") != nil {
                guard let link = body["url"] as? String else { throw LanderError("Paste an addon link.") }
                let addon = try await catalog.install(link)
                await resolver.forgetAll()
                return .object(["ok": true, "name": addon.manifest.name])
            }
            if let p = rest.match("addons/*/move") {
                try await catalog.moveAddon(p[0], by: Int(APIRequest.number(body["by"]) ?? 0))
                await resolver.forgetAll()
                return .object(["ok": true])
            }
            if let p = rest.match("addons/*/enabled") {
                try await catalog.setAddonEnabled(p[0], (body["enabled"] as? Bool) ?? true)
                await resolver.forgetAll()
                return .object(["ok": true])
            }
            if rest.match("libraries") != nil {
                guard let addonId = body["addonId"] as? String, let type = body["type"] as? String, let catalogId = body["catalogId"] as? String else {
                    throw LanderError("Choose a catalogue.")
                }
                let lib = try await catalog.addLibrary(addonId: addonId, type: type, catalogId: catalogId, name: body["name"] as? String)
                let catalog = self.catalog
                Task { await catalog.refresh(lib.id); await catalog.fillDetails() }
                return .object(["ok": true, "id": lib.id])
            }
            if let p = rest.match("libraries/*/move") {
                try await catalog.moveLibrary(StableID.normalise(p[0]), by: Int(APIRequest.number(body["by"]) ?? 0))
                return .object(["ok": true])
            }
            if let p = rest.match("libraries/*") {
                let id = StableID.normalise(p[0])
                if let name = body["name"] as? String { try await catalog.renameLibrary(id, name) }
                if let limit = APIRequest.number(body["limit"]).map({ Int($0) }) {
                    try await catalog.setLibraryLimit(id, limit)
                    let catalog = self.catalog
                    Task { await catalog.refresh(id); await catalog.fillDetails() }
                }
                return .object(["ok": true])
            }
            if rest.match("refresh") != nil {
                let catalog = self.catalog
                Task { await catalog.refreshLibraries(force: true) }
                return .object(["ok": true])
            }
            if rest.match("settings") != nil { return try await saveSettings(body) }
            if rest.match("rules") != nil {
                let data = try JSONSerialization.data(withJSONObject: ["order": body["order"] ?? [:], "pick": body["pick"] ?? [:]])
                let rules = try JSONDecoder().decode(SourceRules.self, from: data)
                try store.setCodable(rules, "source_rules")
                settings.rules = rules
                await resolver.forgetAll()
                return .object(["ok": true])
            }
            if rest.match("users") != nil {
                let name = (body["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
                let password = body["password"] as? String ?? ""
                guard !name.isEmpty, !password.isEmpty else { throw LanderError("A user needs a name and a password.") }
                guard store.user(named: name) == nil else { throw LanderError("There is already a user called \(name).") }
                let u = try store.addUser(name: name, password: password, isAdmin: (body["isAdmin"] as? Bool) ?? false, rounds: config.passwordRounds)
                return .object(["ok": true, "id": u.id])
            }
            if let p = rest.match("users/*") {
                guard let u = store.user(id: p[0]) else { throw LanderError("No such user.", status: 404) }
                if let password = body["password"] as? String, !password.isEmpty {
                    try store.setPassword(userId: u.id, password: password, rounds: config.passwordRounds)
                }
                if let admin = body["isAdmin"] as? Bool {
                    guard admin || u.id != caller.user.id else { throw LanderError("You cannot take away your own admin rights.") }
                    try store.setAdmin(userId: u.id, admin)
                }
                return .object(["ok": true])
            }
        case "DELETE":
            if let p = rest.match("addons/*") {
                try await catalog.removeAddon(p[0])
                await resolver.forgetAll()
                return .object(["ok": true])
            }
            if let p = rest.match("libraries/*") {
                try await catalog.removeLibrary(StableID.normalise(p[0]))
                return .object(["ok": true])
            }
            if let p = rest.match("users/*") {
                guard p[0] != caller.user.id else { throw LanderError("You cannot remove yourself.") }
                try store.deleteUser(p[0])
                return .object(["ok": true])
            }
        default:
            break
        }
        return .error(404, "Not found.")
    }

    private func saveSettings(_ body: [String: Any]) async throws -> APIResponse {
        if let name = body["serverName"] as? String {
            let name = name.trimmingCharacters(in: .whitespaces)
            try store.setSetting("server_name", name.isEmpty ? nil : name)
            settings.serverName = name.isEmpty ? (config.serverName ?? "Lander") : name
        }
        if let key = body["tmdbKey"] as? String {
            let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if key.isEmpty {
                try store.setSetting("tmdb_key", nil)
                settings.tmdbKey = config.tmdbKey
            } else {
                let accepted: Bool
                do {
                    accepted = try await TMDB.check(key)
                } catch {
                    throw LanderError("TMDB could not be reached to check the key.", status: 502)
                }
                guard accepted else { throw LanderError("TMDB did not accept that key.") }
                try store.setSetting("tmdb_key", key)
                settings.tmdbKey = key
            }
            await tmdb.forgetAll()
            log.info("TMDB key changed")
            let catalog = self.catalog
            Task { await catalog.refreshLibraries(force: true) }
        }
        if let wait = APIRequest.number(body["waitSeconds"]) {
            let value = max(1, min(wait, 30))
            try store.setSetting("wait_seconds", String(value))
            await resolver.configure(waitBudget: value)
        }
        if let minutes = APIRequest.number(body["cacheMinutes"]) {
            let value = max(1, min(minutes, 24 * 60))
            try store.setSetting("cache_minutes", String(value))
            await resolver.configure(keepFor: value * 60)
        }
        if let on = body["builtInMeta"] as? Bool {
            try store.setSetting("builtin_meta", on ? nil : "off")
            await catalog.setUseBuiltInMeta(on && config.builtInMeta)
        }
        if let on = body["trailers"] as? Bool {
            try store.setSetting("trailers", on ? nil : "off")
            settings.trailers = on && config.trailers
        }
        if let language = body["language"] as? String, !language.isEmpty {
            try store.setSetting("language", language)
            await tmdb.setLanguage(language)
        }
        return .object(["ok": true])
    }

    /// The addresses to show under "Connect an app": the one the admin set, then this machine's
    /// home-network addresses. In Docker the container's own address is useless to a TV, so then
    /// the page says to use the computer's address instead.
    private func connectInfo() -> [String: Any] {
        var addresses: [String] = []
        if let url = config.publicURL?.trimmingCharacters(in: .whitespaces), !url.isEmpty {
            addresses.append(url.hasSuffix("/") ? String(url.dropLast()) : url)
        }
        addresses += HostAddresses.shareable().map { "http://\($0):\(config.port)" }
        return ["addresses": addresses, "port": config.port, "inContainer": HostAddresses.inContainer,
                "publicURLSet": config.publicURL?.isEmpty == false]
    }

    private func dashboardState() async -> [String: Any] {
        let addons = await catalog.addons()
        let libraries = await catalog.allLibraries()
        let byCatalog = Dictionary(libraries.map { ("\($0.addonId)|\($0.type)|\($0.catalogId)", $0.id) }, uniquingKeysWith: { a, _ in a })
        var addonList: [[String: Any]] = []
        for a in addons {
            let resources = a.manifest.resources.map { r -> String in
                switch r {
                case .name(let n): return n
                case .detailed(let n, _, _): return n
                }
            }
            let catalogs: [[String: Any]] = a.manifest.catalogs.map { c in
                var entry: [String: Any] = ["type": c.type, "id": c.id, "name": c.name ?? c.id, "canBeLibrary": c.canBeLibrary]
                if let lib = byCatalog["\(a.id)|\(c.type)|\(c.id)"] { entry["library"] = lib }
                return entry
            }
            addonList.append(["id": a.id, "name": a.manifest.name, "version": a.manifest.version ?? "", "description": a.manifest.description ?? "",
                              "url": a.maskedURL, "enabled": a.enabled, "position": a.position, "resources": resources, "catalogs": catalogs])
        }
        var libraryList: [[String: Any]] = []
        for l in libraries {
            var entry: [String: Any] = ["id": l.id, "name": l.name, "addonId": l.addonId, "type": l.type, "catalogId": l.catalogId,
                                        "position": l.position, "limit": l.limit, "count": await catalog.items(inLibrary: l.id).count,
                                        "addonName": addons.first { $0.id == l.addonId }?.manifest.name ?? l.addonId]
            if let at = l.refreshed { entry["refreshed"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at)) }
            libraryList.append(entry)
        }
        let users: [[String: Any]] = store.users().map { u in
            var entry: [String: Any] = ["id": u.id, "name": u.name, "isAdmin": u.isAdmin]
            if let at = u.lastLogin { entry["lastLogin"] = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at)) }
            return entry
        }
        let rules = settings.rules
        let rulesObject = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(rules))) ?? [:]
        let counts = await catalog.counts()
        return [
            "server": [
                "name": serverName, "id": serverId, "version": LanderVersion.version, "jellyfinVersion": Self.jellyfinVersion, "port": config.port,
                "tmdbKeySet": settings.tmdbKey != nil, "tmdbFromEnvironment": store.setting("tmdb_key") == nil && config.tmdbKey != nil,
                "builtInMeta": await catalog.useBuiltInMeta, "builtInMetaFromEnvironmentOff": !config.builtInMeta,
                "trailers": settings.trailers, "trailersFromEnvironmentOff": !config.trailers,
                "waitSeconds": await resolver.waitBudget, "cacheMinutes": await resolver.keepFor / 60, "language": await tmdb.language,
            ] as [String: Any],
            "connect": connectInfo(),
            "status": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(await status()))) ?? [:],
            "addons": addonList,
            "libraries": libraryList,
            "users": users,
            "rules": rulesObject,
            "sortRules": SortRule.allCases.map { ["id": $0.rawValue, "label": $0.label, "hint": $0.hint] },
            "counts": ["titles": counts.titles, "episodes": counts.episodes],
        ]
    }
}
