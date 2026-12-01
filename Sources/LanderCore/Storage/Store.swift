import Foundation

/// Lander's database: settings, users and their sessions, addons (with their links, which can
/// carry keys and are kept only here), libraries, every title seen, and each user's progress.
public final class Store: @unchecked Sendable {
    public let db: SQLiteDatabase
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        try migrate()
    }

    private func migrate() throws {
        try db.execute("""
        CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);
        CREATE TABLE IF NOT EXISTS users (
            id TEXT PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, password TEXT NOT NULL,
            is_admin INTEGER NOT NULL DEFAULT 0, created REAL NOT NULL, last_login REAL, last_activity REAL);
        CREATE TABLE IF NOT EXISTS sessions (
            token TEXT PRIMARY KEY, user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE,
            device_id TEXT NOT NULL, device_name TEXT NOT NULL, client TEXT NOT NULL, version TEXT NOT NULL,
            created REAL NOT NULL, last_seen REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS addons (
            id TEXT PRIMARY KEY, url TEXT NOT NULL, manifest TEXT NOT NULL, position INTEGER NOT NULL, enabled INTEGER NOT NULL);
        CREATE TABLE IF NOT EXISTS libraries (
            id TEXT PRIMARY KEY, addon_id TEXT NOT NULL, type TEXT NOT NULL, catalog_id TEXT NOT NULL, name TEXT NOT NULL,
            position INTEGER NOT NULL, lim INTEGER NOT NULL, refreshed REAL);
        CREATE TABLE IF NOT EXISTS items (
            id TEXT PRIMARY KEY, key TEXT NOT NULL UNIQUE, kind TEXT NOT NULL, series_id TEXT, json TEXT NOT NULL);
        CREATE INDEX IF NOT EXISTS items_series ON items(series_id);
        CREATE TABLE IF NOT EXISTS library_items (
            library_id TEXT NOT NULL, item_id TEXT NOT NULL, position INTEGER NOT NULL, PRIMARY KEY (library_id, item_id));
        CREATE TABLE IF NOT EXISTS user_data (
            user_id TEXT NOT NULL REFERENCES users(id) ON DELETE CASCADE, item_id TEXT NOT NULL, position_ticks INTEGER NOT NULL DEFAULT 0,
            play_count INTEGER NOT NULL DEFAULT 0, played INTEGER NOT NULL DEFAULT 0, favorite INTEGER NOT NULL DEFAULT 0,
            last_played REAL, runtime_ticks INTEGER, PRIMARY KEY (user_id, item_id));
        CREATE TABLE IF NOT EXISTS binge (
            user_id TEXT NOT NULL, series_id TEXT NOT NULL, grp TEXT NOT NULL, PRIMARY KEY (user_id, series_id));
        CREATE TABLE IF NOT EXISTS probes (source_id TEXT PRIMARY KEY, json TEXT NOT NULL, at REAL NOT NULL);
        """)
        // Added later: an addon's home access (`HomeAccess`), decided when it was added.
        let columns = (try db.query("PRAGMA table_info(addons)")).compactMap { $0["name"]?.string }
        if !columns.contains("home") { try db.execute("ALTER TABLE addons ADD COLUMN home TEXT") }
    }

    // MARK: Settings

    public func setting(_ key: String) -> String? {
        (try? db.query("SELECT value FROM settings WHERE key = ?", key))?.first?["value"]?.string
    }

    public func setSetting(_ key: String, _ value: String?) throws {
        if let value {
            try db.run("INSERT INTO settings (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", key, value)
        } else {
            try db.run("DELETE FROM settings WHERE key = ?", key)
        }
    }

    public func codable<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let text = setting(key) else { return nil }
        return try? decoder.decode(T.self, from: Data(text.utf8))
    }

    public func setCodable<T: Encodable>(_ value: T, _ key: String) throws {
        try setSetting(key, String(decoding: try encoder.encode(value), as: UTF8.self))
    }

    // MARK: Users

    private func user(_ row: SQLRow) -> User? {
        guard let id = row["id"]?.string, let name = row["name"]?.string, let password = row["password"]?.string else { return nil }
        return User(id: id, name: name, passwordHash: password, isAdmin: row["is_admin"]?.bool ?? false,
                    created: row["created"]?.double ?? 0, lastLogin: row["last_login"]?.double, lastActivity: row["last_activity"]?.double)
    }

    public func users() -> [User] {
        ((try? db.query("SELECT * FROM users ORDER BY created")) ?? []).compactMap(user)
    }

    public func user(id: String) -> User? {
        (try? db.query("SELECT * FROM users WHERE id = ?", StableID.normalise(id)))?.first.flatMap(user)
    }

    public func user(named name: String) -> User? {
        (try? db.query("SELECT * FROM users WHERE name = ? COLLATE NOCASE", name))?.first.flatMap(user)
    }

    @discardableResult
    public func addUser(name: String, password: String, isAdmin: Bool, rounds: Int = PasswordHash.defaultRounds) throws -> User {
        let user = User(id: Random.hex(16), name: name, passwordHash: PasswordHash.make(password, rounds: rounds), isAdmin: isAdmin,
                        created: Date().timeIntervalSince1970)
        try db.run("INSERT INTO users (id, name, password, is_admin, created) VALUES (?, ?, ?, ?, ?)",
                   user.id, user.name, user.passwordHash, user.isAdmin, user.created)
        return user
    }

    public func setPassword(userId: String, password: String, rounds: Int = PasswordHash.defaultRounds) throws {
        try db.run("UPDATE users SET password = ? WHERE id = ?", PasswordHash.make(password, rounds: rounds), userId)
        // Every device signed in with the old password signs in again.
        try db.run("DELETE FROM sessions WHERE user_id = ?", userId)
    }

    public func setAdmin(userId: String, _ isAdmin: Bool) throws {
        try db.run("UPDATE users SET is_admin = ? WHERE id = ?", isAdmin, userId)
    }

    public func deleteUser(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM sessions WHERE user_id = ?", id)
            try db.run("DELETE FROM user_data WHERE user_id = ?", id)
            try db.run("DELETE FROM binge WHERE user_id = ?", id)
            try db.run("DELETE FROM users WHERE id = ?", id)
        }
    }

    public func touchLogin(_ userId: String) {
        let now = Date().timeIntervalSince1970
        _ = try? db.run("UPDATE users SET last_login = ?, last_activity = ? WHERE id = ?", now, now, userId)
    }

    // MARK: Sessions

    public func addSession(_ s: Session) throws {
        // One token per device and user: signing in again on a device replaces its old token.
        try db.run("DELETE FROM sessions WHERE user_id = ? AND device_id = ?", s.userId, s.deviceId)
        try db.run("INSERT INTO sessions (token, user_id, device_id, device_name, client, version, created, last_seen) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                   s.token, s.userId, s.deviceId, s.deviceName, s.client, s.version, s.created, s.lastSeen)
    }

    public func session(token: String) -> Session? {
        guard let row = (try? db.query("SELECT * FROM sessions WHERE token = ?", token))?.first,
              let userId = row["user_id"]?.string else { return nil }
        return Session(token: token, userId: userId, deviceId: row["device_id"]?.string ?? "", deviceName: row["device_name"]?.string ?? "",
                       client: row["client"]?.string ?? "", version: row["version"]?.string ?? "",
                       created: row["created"]?.double ?? 0, lastSeen: row["last_seen"]?.double ?? 0)
    }

    public func touchSession(_ token: String, userId: String) {
        let now = Date().timeIntervalSince1970
        _ = try? db.run("UPDATE sessions SET last_seen = ? WHERE token = ?", now, token)
        _ = try? db.run("UPDATE users SET last_activity = ? WHERE id = ?", now, userId)
    }

    public func deleteSession(_ token: String) {
        _ = try? db.run("DELETE FROM sessions WHERE token = ?", token)
    }

    // MARK: Addons

    public func addons() -> [InstalledAddon] {
        ((try? db.query("SELECT * FROM addons ORDER BY position")) ?? []).compactMap { row in
            guard let url = row["url"]?.string, let json = row["manifest"]?.string,
                  let manifest = try? decoder.decode(Manifest.self, from: Data(json.utf8)) else { return nil }
            var home = row["home"]?.string.flatMap { try? decoder.decode(HomeAccess.self, from: Data($0.utf8)) }
            // Addons added before home access was kept: one written as a home or loopback address
            // (never a name, which could point anywhere) gets it now.
            if home == nil, let host = URL(string: url)?.host.map({ $0.lowercased() }),
               let access = OutboundGuard.homeAccess(for: url), access.addresses == [OutboundGuard.normalised(host)] {
                home = access
            }
            return InstalledAddon(url: url, manifest: manifest, enabled: row["enabled"]?.bool ?? true, position: row["position"]?.int ?? 0, home: home)
        }
    }

    public func saveAddon(_ addon: InstalledAddon) throws {
        let json = String(decoding: try encoder.encode(addon.manifest), as: UTF8.self)
        let home = try addon.home.map { String(decoding: try encoder.encode($0), as: UTF8.self) }
        try db.run("""
            INSERT INTO addons (id, url, manifest, position, enabled, home) VALUES (?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET url = excluded.url, manifest = excluded.manifest, position = excluded.position,
              enabled = excluded.enabled, home = excluded.home
            """, addon.id, addon.url, json, addon.position, addon.enabled, home)
    }

    public func deleteAddon(_ id: String) throws {
        try db.run("DELETE FROM addons WHERE id = ?", id)
    }

    // MARK: Libraries

    public func libraries() -> [LibraryInfo] {
        ((try? db.query("SELECT * FROM libraries ORDER BY position")) ?? []).compactMap { row in
            guard let addonId = row["addon_id"]?.string, let type = row["type"]?.string, let catalogId = row["catalog_id"]?.string,
                  let name = row["name"]?.string else { return nil }
            var lib = LibraryInfo(addonId: addonId, type: type, catalogId: catalogId, name: name, position: row["position"]?.int ?? 0,
                                  limit: row["lim"]?.int ?? 200)
            lib.refreshed = row["refreshed"]?.double
            return lib
        }
    }

    public func saveLibrary(_ lib: LibraryInfo) throws {
        try db.run("""
            INSERT INTO libraries (id, addon_id, type, catalog_id, name, position, lim, refreshed) VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET name = excluded.name, position = excluded.position, lim = excluded.lim, refreshed = excluded.refreshed
            """, lib.id, lib.addonId, lib.type, lib.catalogId, lib.name, lib.position, lib.limit, lib.refreshed)
    }

    public func deleteLibrary(_ id: String) throws {
        try db.transaction {
            try db.run("DELETE FROM library_items WHERE library_id = ?", id)
            try db.run("DELETE FROM libraries WHERE id = ?", id)
        }
    }

    public func libraryItems() -> [String: [String]] {
        var out: [String: [String]] = [:]
        for row in (try? db.query("SELECT library_id, item_id FROM library_items ORDER BY library_id, position")) ?? [] {
            guard let lib = row["library_id"]?.string, let item = row["item_id"]?.string else { continue }
            out[lib, default: []].append(item)
        }
        return out
    }

    public func setLibraryItems(_ libraryId: String, _ itemIds: [String]) throws {
        try db.transaction {
            try db.run("DELETE FROM library_items WHERE library_id = ?", libraryId)
            for (i, id) in itemIds.enumerated() {
                try db.run("INSERT OR IGNORE INTO library_items (library_id, item_id, position) VALUES (?, ?, ?)", libraryId, id, i)
            }
        }
    }

    // MARK: Titles

    public func titles() -> [Title] { decodeTitles("SELECT json FROM items") }

    /// Films, shows and seasons: what is kept in memory. Episodes are read per show when needed.
    public func titlesExceptEpisodes() -> [Title] { decodeTitles("SELECT json FROM items WHERE kind != 'episode'") }

    private func decodeTitles(_ sql: String) -> [Title] {
        var out: [Title] = []
        try? db.eachText(sql) { json in
            if let t = try? decoder.decode(Title.self, from: Data(json.utf8)) { out.append(t) }
        }
        return out
    }

    public func title(id: String) -> Title? {
        guard let json = (try? db.query("SELECT json FROM items WHERE id = ?", id))?.first?["json"]?.string else { return nil }
        return try? decoder.decode(Title.self, from: Data(json.utf8))
    }

    public func episodes(seriesId: String) -> [Title] {
        ((try? db.query("SELECT json FROM items WHERE series_id = ? AND kind = 'episode'", seriesId)) ?? []).compactMap { row in
            row["json"]?.string.flatMap { try? decoder.decode(Title.self, from: Data($0.utf8)) }
        }
    }

    /// Every episode's id under its season, in order, without reading the episodes themselves.
    public func episodeIndex() -> [String: [String]] {
        var bySeason: [String: [(Int, Int, String)]] = [:]
        let sql = "SELECT id, json_extract(json, '$.seasonId') AS season_id, json_extract(json, '$.season') AS s, json_extract(json, '$.episode') AS e FROM items WHERE kind = 'episode'"
        for row in (try? db.query(sql)) ?? [] {
            guard let id = row["id"]?.string, let season = row["season_id"]?.string else { continue }
            bySeason[season, default: []].append((row["s"]?.int ?? 0, row["e"]?.int ?? 0, id))
        }
        return bySeason.mapValues { $0.sorted { ($0.0, $0.1) < ($1.0, $1.1) }.map(\.2) }
    }

    public func saveTitles(_ titles: [Title]) throws {
        guard !titles.isEmpty else { return }
        try db.transaction {
            for t in titles {
                let json = String(decoding: try encoder.encode(t), as: UTF8.self)
                try db.run("""
                    INSERT INTO items (id, key, kind, series_id, json) VALUES (?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET json = excluded.json, series_id = excluded.series_id
                    """, t.id, t.key, t.kind.rawValue, t.seriesId, json)
            }
        }
    }

    // MARK: Each user's state

    public func userData(_ userId: String) -> [String: UserItemData] {
        var out: [String: UserItemData] = [:]
        for row in (try? db.query("SELECT * FROM user_data WHERE user_id = ?", userId)) ?? [] {
            guard let item = row["item_id"]?.string else { continue }
            var d = UserItemData()
            d.positionTicks = Int64(row["position_ticks"]?.int ?? 0)
            d.playCount = row["play_count"]?.int ?? 0
            d.played = row["played"]?.bool ?? false
            d.favorite = row["favorite"]?.bool ?? false
            d.lastPlayed = row["last_played"]?.double
            d.runtimeTicks = row["runtime_ticks"]?.int.map(Int64.init)
            out[item] = d
        }
        return out
    }

    public func userData(_ userId: String, _ itemId: String) -> UserItemData {
        guard let row = (try? db.query("SELECT * FROM user_data WHERE user_id = ? AND item_id = ?", userId, itemId))?.first else {
            return UserItemData()
        }
        var d = UserItemData()
        d.positionTicks = Int64(row["position_ticks"]?.int ?? 0)
        d.playCount = row["play_count"]?.int ?? 0
        d.played = row["played"]?.bool ?? false
        d.favorite = row["favorite"]?.bool ?? false
        d.lastPlayed = row["last_played"]?.double
        d.runtimeTicks = row["runtime_ticks"]?.int.map(Int64.init)
        return d
    }

    public func saveUserData(_ userId: String, _ itemId: String, _ d: UserItemData) throws {
        try db.run("""
            INSERT INTO user_data (user_id, item_id, position_ticks, play_count, played, favorite, last_played, runtime_ticks)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(user_id, item_id) DO UPDATE SET position_ticks = excluded.position_ticks, play_count = excluded.play_count,
              played = excluded.played, favorite = excluded.favorite, last_played = excluded.last_played, runtime_ticks = excluded.runtime_ticks
            """, userId, itemId, d.positionTicks, d.playCount, d.played, d.favorite, d.lastPlayed, d.runtimeTicks)
    }

    public func bingeGroup(userId: String, seriesId: String) -> String? {
        (try? db.query("SELECT grp FROM binge WHERE user_id = ? AND series_id = ?", userId, seriesId))?.first?["grp"]?.string
    }

    public func setBingeGroup(userId: String, seriesId: String, _ group: String) {
        _ = try? db.run("INSERT INTO binge (user_id, series_id, grp) VALUES (?, ?, ?) ON CONFLICT(user_id, series_id) DO UPDATE SET grp = excluded.grp",
                        userId, seriesId, group)
    }

    // MARK: Track lists read from files

    public func probe(_ sourceId: String) -> String? {
        (try? db.query("SELECT json FROM probes WHERE source_id = ?", sourceId))?.first?["json"]?.string
    }

    public func saveProbe(_ sourceId: String, _ json: String) {
        _ = try? db.run("INSERT INTO probes (source_id, json, at) VALUES (?, ?, ?) ON CONFLICT(source_id) DO UPDATE SET json = excluded.json, at = excluded.at",
                        sourceId, json, Date().timeIntervalSince1970)
    }
}
