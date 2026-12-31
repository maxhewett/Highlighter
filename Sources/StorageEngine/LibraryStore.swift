import Foundation
import SharedModels
import CSQLite

/// SQLite is confined to this actor. The small synchronous queries never execute on a NIO event loop.
private final class SQLiteConnection: @unchecked Sendable {
    let handle: OpaquePointer
    init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_close(handle) }
}
public actor LibraryStore {
    private struct FolderOverride: Codable {
        let folder: WatchedFolder
        let addedInWebUI: Bool
    }
    public nonisolated let changes: AsyncStream<Void>
    private let changeContinuation: AsyncStream<Void>.Continuation
    private let connection: SQLiteConnection
    private var db: OpaquePointer { connection.handle }
    private let encoder = JSONCoding.encoder()
    private let decoder = JSONCoding.decoder()
    public init(path: String) throws {
        let stream = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        changes = stream.stream; changeContinuation = stream.continuation
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else { throw PlatformError.database("Cannot open SQLite database") }
        connection = SQLiteConnection(handle)
        sqlite3_busy_timeout(handle, 5000)
        do {
            try Self.execute(handle, "PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(handle, "PRAGMA user_version", -1, &stmt, nil)
            let version = sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int(stmt, 0) : -1
            sqlite3_finalize(stmt)
            guard version <= 26, version >= 0 else { throw PlatformError.database("Unsupported database schema version \(version)") }
            if version == 0 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE recordings(id TEXT PRIMARY KEY, fingerprint TEXT NOT NULL UNIQUE, path TEXT NOT NULL UNIQUE, json BLOB NOT NULL);
                CREATE TABLE jobs(id TEXT PRIMARY KEY, recording_id TEXT NOT NULL REFERENCES recordings(id), json BLOB NOT NULL);
                CREATE TABLE observations(path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, stable_since REAL NOT NULL);
                PRAGMA user_version=1;
                COMMIT;
                """)
            }
            if version < 2 {
                try Self.execute(handle, "BEGIN IMMEDIATE; CREATE TABLE discovery_results(path TEXT PRIMARY KEY, size INTEGER NOT NULL, modified REAL NOT NULL, fingerprint TEXT NOT NULL); PRAGMA user_version=2; COMMIT;")
            }
            if version < 3 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE INDEX jobs_queue ON jobs(json_extract(json, '$.state'), CAST(json_extract(json, '$.priority') AS INTEGER) DESC, json_extract(json, '$.createdAt') ASC);
                PRAGMA user_version=3;
                COMMIT;
                """)
            }
            if version < 4 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE INDEX jobs_recording ON jobs(recording_id);
                CREATE TABLE reels(job_id TEXT PRIMARY KEY REFERENCES jobs(id), json BLOB NOT NULL);
                PRAGMA user_version=4;
                COMMIT;
                """)
            }
            if version < 5 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                ALTER TABLE jobs RENAME TO jobs_v4;
                ALTER TABLE reels RENAME TO reels_v4;
                CREATE TABLE jobs(id TEXT PRIMARY KEY, recording_id TEXT REFERENCES recordings(id), json BLOB NOT NULL);
                CREATE TABLE reels(job_id TEXT PRIMARY KEY REFERENCES jobs(id), json BLOB NOT NULL);
                CREATE TABLE montages(job_id TEXT PRIMARY KEY REFERENCES jobs(id), plan BLOB NOT NULL, report BLOB);
                INSERT INTO jobs(rowid,id,recording_id,json) SELECT rowid,id,recording_id,json FROM jobs_v4;
                INSERT INTO reels SELECT * FROM reels_v4;
                DROP TABLE reels_v4;
                DROP TABLE jobs_v4;
                CREATE INDEX jobs_recording ON jobs(recording_id);
                CREATE INDEX jobs_queue ON jobs(json_extract(json, '$.state'), CAST(json_extract(json, '$.priority') AS INTEGER) DESC, json_extract(json, '$.createdAt') ASC);
                PRAGMA user_version=5;
                COMMIT;
                """)
            }
            if version < 6 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE discord_deliveries(id TEXT PRIMARY KEY, reel_id TEXT NOT NULL REFERENCES jobs(id), json BLOB NOT NULL);
                CREATE INDEX discord_reels ON discord_deliveries(reel_id);
                PRAGMA user_version=6;
                COMMIT;
                """)
            }
            if version < 7 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE watch_folder_overrides(id TEXT PRIMARY KEY, json BLOB NOT NULL);
                PRAGMA user_version=7;
                COMMIT;
                """)
            }
            if version < 8 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE hud_profiles(id TEXT PRIMARY KEY, json BLOB NOT NULL);
                PRAGMA user_version=8;
                COMMIT;
                """)
            }
            if version < 9 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE recording_matches(recording_id TEXT PRIMARY KEY REFERENCES recordings(id), json BLOB NOT NULL);
                PRAGMA user_version=9;
                COMMIT;
                """)
            }
            if version < 10 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE clip_export_settings(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                CREATE TABLE clip_exports(job_id TEXT PRIMARY KEY REFERENCES jobs(id), fingerprint TEXT NOT NULL, json BLOB NOT NULL);
                CREATE INDEX clip_export_fingerprints ON clip_exports(fingerprint);
                PRAGMA user_version=10;
                COMMIT;
                """)
            }
            if version < 11 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE reel_render_checkpoints(job_id TEXT PRIMARY KEY REFERENCES jobs(id), json BLOB NOT NULL);
                PRAGMA user_version=11;
                COMMIT;
                """)
            }
            if version < 12 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE highlight_selection(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                PRAGMA user_version=12;
                COMMIT;
                """)
            }
            if version < 13 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE folder_processing_settings(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                PRAGMA user_version=13;
                COMMIT;
                """)
            }
            if version < 14 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE access_accounts(id TEXT PRIMARY KEY, json BLOB NOT NULL);
                CREATE TABLE access_passkeys(id TEXT PRIMARY KEY, account_id TEXT NOT NULL REFERENCES access_accounts(id) ON DELETE CASCADE, json BLOB NOT NULL);
                CREATE INDEX access_passkeys_account ON access_passkeys(account_id);
                CREATE TABLE access_invites(digest TEXT PRIMARY KEY, account_id TEXT NOT NULL UNIQUE REFERENCES access_accounts(id) ON DELETE CASCADE, expires REAL NOT NULL);
                PRAGMA user_version=14;
                COMMIT;
                """)
            }
            if version < 15 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE finals_context_settings(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                PRAGMA user_version=15;
                COMMIT;
                """)
            }
            if version < 16 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE playscope_settings(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                CREATE TABLE recording_playscope_rounds(recording_id TEXT PRIMARY KEY REFERENCES recordings(id) ON DELETE CASCADE, json BLOB NOT NULL);
                PRAGMA user_version=16;
                COMMIT;
                """)
            }
            if version < 17 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE diagnostics(area TEXT NOT NULL, reference TEXT, time REAL NOT NULL, message TEXT NOT NULL, json BLOB NOT NULL);
                CREATE INDEX diagnostics_reference ON diagnostics(reference);
                PRAGMA user_version=17;
                COMMIT;
                """)
            }
            if version < 18 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE finals_match_history(player TEXT NOT NULL, match_id TEXT NOT NULL,
                    started REAL NOT NULL, ended REAL NOT NULL, json BLOB NOT NULL, PRIMARY KEY(player, match_id));
                CREATE INDEX finals_match_history_date ON finals_match_history(started, ended);
                PRAGMA user_version=18;
                COMMIT;
                """)
            }
            if version < 19 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE swiftbot_inbox(id INTEGER PRIMARY KEY CHECK(id=1), scope TEXT NOT NULL, json BLOB NOT NULL);
                PRAGMA user_version=19;
                COMMIT;
                """)
            }
            if version < 20 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE coaching_reviews(job_id TEXT PRIMARY KEY REFERENCES jobs(id), json BLOB NOT NULL);
                PRAGMA user_version=20;
                COMMIT;
                """)
            }
            if version < 21 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE coaching_external(id TEXT PRIMARY KEY, expires REAL NOT NULL, plan BLOB NOT NULL,
                    job_id TEXT UNIQUE REFERENCES jobs(id), report BLOB);
                PRAGMA user_version=21;
                COMMIT;
                """)
            }
            if version < 22 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE coaching_samples(job_id TEXT PRIMARY KEY REFERENCES jobs(id), json BLOB NOT NULL);
                PRAGMA user_version=22;
                COMMIT;
                """)
            }
            if version < 23 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE coaching_notes(recording_id TEXT PRIMARY KEY REFERENCES recordings(id), json BLOB NOT NULL);
                CREATE TABLE coaching_videos(job_id TEXT PRIMARY KEY REFERENCES jobs(id), review_id TEXT NOT NULL REFERENCES jobs(id), json BLOB NOT NULL);
                PRAGMA user_version=23;
                COMMIT;
                """)
            }
            if version < 24 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE clip_reviews(job_id TEXT NOT NULL REFERENCES reels(job_id), segment_index INTEGER NOT NULL,
                    json BLOB NOT NULL, PRIMARY KEY(job_id, segment_index));
                PRAGMA user_version=24;
                COMMIT;
                """)
            }
            if version < 25 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE voice_settings(id INTEGER PRIMARY KEY CHECK(id=1), json BLOB NOT NULL);
                CREATE TABLE voices(id TEXT PRIMARY KEY, json BLOB NOT NULL);
                CREATE TABLE voice_scans(recording_id TEXT PRIMARY KEY REFERENCES recordings(id) ON DELETE CASCADE, fingerprint TEXT NOT NULL);
                CREATE TABLE voice_sightings(voice_id TEXT NOT NULL REFERENCES voices(id) ON DELETE CASCADE,
                    recording_id TEXT NOT NULL REFERENCES recordings(id) ON DELETE CASCADE, json BLOB NOT NULL,
                    PRIMARY KEY(voice_id, recording_id));
                PRAGMA user_version=25;
                COMMIT;
                """)
            }
            if version < 26 {
                try Self.execute(handle, """
                BEGIN IMMEDIATE;
                CREATE TABLE voice_people(id INTEGER PRIMARY KEY CHECK(id=1), scope TEXT NOT NULL, json BLOB NOT NULL);
                PRAGMA user_version=26;
                COMMIT;
                """)
            }
        } catch { throw error }
    }

    public func accessAccounts() throws -> [AccountSummary] {
        try query("""
            SELECT json_object('account', json(a.json), 'passkeyCount',
                (SELECT count(*) FROM access_passkeys k WHERE k.account_id=a.id))
            FROM access_accounts a ORDER BY json_extract(a.json,'$.name') COLLATE NOCASE, a.id
            """).map { try decoder.decode(AccountSummary.self, from: $0) }
    }

    public func accessAccount(_ id: UUID) throws -> AccessAccount? {
        try query("SELECT json FROM access_accounts WHERE id=?", [id.uuidString]).first.map {
            try decoder.decode(AccessAccount.self, from: $0)
        }
    }

    public func setAccessAccountRole(_ id: UUID, role: AccountRole) throws {
        guard var account = try accessAccount(id) else { throw PlatformError.missing("Account not found.") }
        guard account.role != role else { return }
        account.role = role
        try write("UPDATE access_accounts SET json=? WHERE id=?", [try json(account), id.uuidString])
        changeContinuation.yield(())
    }

    public func saveInvitation(account: AccessAccount, digest: String, expires: Date, newAccount: Bool) throws {
        try transaction {
            if newAccount {
                try write("INSERT INTO access_accounts VALUES(?,?)", [account.id.uuidString, try json(account)])
            }
            try write("INSERT OR REPLACE INTO access_invites VALUES(?,?,?)",
                      [digest, account.id.uuidString, String(expires.timeIntervalSince1970)])
        }
    }

    public func invitedAccount(digest: String, now: Date) throws -> AccessAccount? {
        try query("""
            SELECT a.json FROM access_accounts a JOIN access_invites i ON i.account_id=a.id
            WHERE i.digest=? AND i.expires > CAST(? AS REAL)
            """, [digest, String(now.timeIntervalSince1970)]).first.map {
                try decoder.decode(AccessAccount.self, from: $0)
            }
    }

    public func enrollPasskey(_ passkey: StoredPasskey, invitation: String, now: Date) throws {
        try transaction {
            guard try invitedAccount(digest: invitation, now: now)?.id == passkey.accountID,
                  try storedPasskey(passkey.id) == nil else {
                throw PlatformError.invalid("The invitation or passkey is no longer available.")
            }
            try write("INSERT INTO access_passkeys VALUES(?,?,?)",
                      [passkey.id, passkey.accountID.uuidString, try json(passkey)])
            try write("DELETE FROM access_invites WHERE digest=?", [invitation])
        }
    }

    public func storedPasskey(_ id: String) throws -> StoredPasskey? {
        try query("SELECT json FROM access_passkeys WHERE id=?", [id]).first.map {
            try decoder.decode(StoredPasskey.self, from: $0)
        }
    }

    public func completePasskeySignIn(_ id: String, oldCount: UInt32, newCount: UInt32) throws -> AccessAccount? {
        guard var passkey = try storedPasskey(id), passkey.signCount == oldCount,
              let account = try accessAccount(passkey.accountID) else { return nil }
        passkey.signCount = max(oldCount, newCount)
        try write("UPDATE access_passkeys SET json=? WHERE id=?", [try json(passkey), id])
        return account
    }

    public func removeAccessAccount(_ id: UUID) throws {
        guard try accessAccount(id) != nil else { throw PlatformError.missing("Account not found.") }
        try transaction { try write("DELETE FROM access_accounts WHERE id=?", [id.uuidString]) }
    }
    private static func execute(_ db: OpaquePointer, _ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw PlatformError.database(String(cString: sqlite3_errmsg(db))) }
    }
    private func query(_ sql: String, _ values: [String] = []) throws -> [Data] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { throw PlatformError.database(String(cString: sqlite3_errmsg(db))) }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in values.enumerated() { _ = value.withCString { sqlite3_bind_text(stmt, Int32(i + 1), $0, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) } }
        var rows: [Data] = []
        while true {
            let result = sqlite3_step(stmt)
            if result == SQLITE_DONE { return rows }
            guard result == SQLITE_ROW else { throw PlatformError.database(String(cString: sqlite3_errmsg(db))) }
            let count = Int(sqlite3_column_bytes(stmt, 0))
            if let blob = sqlite3_column_blob(stmt, 0) { rows.append(Data(bytes: blob, count: count)) }
        }
    }
    private func write(_ sql: String, _ values: [String]) throws { _ = try query(sql, values) }
    private func json<T: Encodable>(_ value: T) throws -> String { String(decoding: try encoder.encode(value), as: UTF8.self) }
    private func transaction(_ body: () throws -> Void) throws {
        try Self.execute(db, "BEGIN IMMEDIATE")
        do {
            try body()
            try Self.execute(db, "COMMIT")
        } catch {
            try? Self.execute(db, "ROLLBACK")
            throw error
        }
        changeContinuation.yield(())
    }
    public func recordings() throws -> [Recording] { try query("SELECT json FROM recordings").map { try decoder.decode(Recording.self, from: $0) }.sorted { $0.importedAt > $1.importedAt } }
    public func jobs() throws -> [PersistentJob] { try query("SELECT json FROM jobs ORDER BY rowid DESC").map { try decoder.decode(PersistentJob.self, from: $0) } }
    public func recording(_ id: UUID) throws -> Recording? { try query("SELECT json FROM recordings WHERE id=?", [id.uuidString]).first.map { try decoder.decode(Recording.self, from: $0) } }

    public func sharedRecordings(before: UUID?) throws -> SharedRecordingPage {
        let limit = 60
        let rows: [Data]
        if let before {
            rows = try query("""
                SELECT r.json FROM recordings AS r JOIN recordings AS cursor ON cursor.id=?
                WHERE (json_extract(r.json,'$.recordedAt'),r.id) < (json_extract(cursor.json,'$.recordedAt'),cursor.id)
                ORDER BY json_extract(r.json,'$.recordedAt') DESC,r.id DESC LIMIT 61
                """, [before.uuidString])
        } else {
            rows = try query("""
                SELECT json FROM recordings ORDER BY json_extract(json,'$.recordedAt') DESC,id DESC LIMIT 61
                """)
        }
        let recordings = try rows.prefix(limit).map { data in
            let recording = try decoder.decode(Recording.self, from: data)
            return SharedRecording(recording: recording, highlight: try currentHighlight(recording.id))
        }
        return SharedRecordingPage(recordings: recordings, next: rows.count > limit ? recordings.last?.id : nil)
    }

    private func currentHighlight(_ recordingID: UUID) throws -> PersistentJob? {
        try query("""
            SELECT json FROM jobs WHERE recording_id=? AND json_extract(json,'$.type')='highlightReel'
            AND json_extract(json,'$.reelRemovedAt') IS NULL
            ORDER BY json_extract(json,'$.state') IN ('queued','running') DESC,rowid DESC LIMIT 1
            """, [recordingID.uuidString]).first.map { try decoder.decode(PersistentJob.self, from: $0) }
    }

    public func sharedRecordingDetail(_ id: UUID, hiding paths: [String]) throws -> SharedRecordingDetail? {
        guard let recording = try recording(id) else { return nil }
        let highlight = try currentHighlight(id)
        let job = try highlight ?? query("""
            SELECT json FROM jobs WHERE recording_id=? AND json_extract(json,'$.type')='mediaImport'
            ORDER BY rowid DESC LIMIT 1
            """, [id.uuidString]).first.map { try decoder.decode(PersistentJob.self, from: $0) }
        let latestExport = try query("""
            SELECT jobs.id FROM jobs JOIN clip_exports ON clip_exports.job_id=jobs.id
            WHERE jobs.recording_id=? AND json_extract(jobs.json,'$.type')='highlightReel'
              AND json_extract(jobs.json,'$.state')='completed' AND json_extract(jobs.json,'$.reelRemovedAt') IS NULL
            ORDER BY json_extract(jobs.json,'$.scanRange') IS NULL DESC, jobs.rowid DESC LIMIT 1
            """, [id.uuidString]).first.flatMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) }
        let logs = try job.map { try diagnostics(area: .processing, reference: $0.id.uuidString) } ?? []
        return SharedRecordingDetail(recording: .init(recording: recording, highlight: highlight),
                                     job: job.map { TroubleshootingJob($0, hiding: paths) },
                                     highlightID: latestExport, logs: logs.prefix(30).map { $0.forSupport(hiding: paths) })
    }
    public func job(_ id: UUID) throws -> PersistentJob? { try query("SELECT json FROM jobs WHERE id=?", [id.uuidString]).first.map { try decoder.decode(PersistentJob.self, from: $0) } }
    public func contains(path: String) throws -> Bool { !(try query("SELECT id FROM recordings WHERE path=?", [path])).isEmpty }

    public func watchedFolders(configured: [WatchedFolder]) throws -> [WatchedFolder] {
        let saved = try query("SELECT json FROM watch_folder_overrides ORDER BY rowid").map {
            try decoder.decode(FolderOverride.self, from: $0)
        }
        let overrides = Dictionary(uniqueKeysWithValues: saved.map { ($0.folder.id, $0.folder) })
        let ids = Set(configured.map(\.id))
        let startup = configured.map { original in
            var folder = original
            folder.paused = overrides[folder.id]?.paused ?? folder.paused
            folder.includeSubfolders = overrides[folder.id]?.includeSubfolders ?? folder.includeSubfolders
            return folder
        }
        return startup + saved.filter { $0.addedInWebUI && !ids.contains($0.folder.id) }.map(\.folder)
    }

    public func addWatchedFolder(_ folder: WatchedFolder, configured: [WatchedFolder]) throws {
        let existing = try watchedFolders(configured: configured)
        let path = folder.path
        let overlaps = existing.contains { saved in
            let root = URL(fileURLWithPath: saved.path).resolvingSymlinksInPath().standardizedFileURL.path
            return root == path || root.hasPrefix(path + "/") || path.hasPrefix(root + "/")
        }
        guard !overlaps else { throw PlatformError.invalid("That folder overlaps an existing watch folder.") }
        try saveFolder(FolderOverride(folder: folder, addedInWebUI: true))
    }

    public func setFolderPaused(_ id: String, paused: Bool, configured: [WatchedFolder]) throws -> WatchedFolder {
        guard var folder = try watchedFolders(configured: configured).first(where: { $0.id == id }) else {
            throw PlatformError.missing("Watch folder not found.")
        }
        if (folder.paused ?? false) != paused {
            folder.paused = paused
            try saveFolder(FolderOverride(folder: folder, addedInWebUI: !configured.contains(where: { $0.id == id })))
        }
        return folder
    }

    public func setFolderSubfolders(_ id: String, include: Bool, configured: [WatchedFolder]) throws {
        guard var folder = try watchedFolders(configured: configured).first(where: { $0.id == id }) else {
            throw PlatformError.missing("Watch folder not found.")
        }
        folder.includeSubfolders = include
        try saveFolder(FolderOverride(folder: folder, addedInWebUI: !configured.contains(where: { $0.id == id })))
    }

    private func saveFolder(_ entry: FolderOverride) throws {
        try write("""
            INSERT INTO watch_folder_overrides(id,json) VALUES(?,?)
            ON CONFLICT(id) DO UPDATE SET json=excluded.json
            """, [entry.folder.id, try json(entry)])
        changeContinuation.yield(())
    }

    public func importFromWatch(_ recording: Recording, configured: [WatchedFolder]) throws {
        guard let folder = try watchedFolders(configured: configured).first(where: { $0.id == recording.folderID }),
              folder.paused != true else { return }
        if folder.includeSubfolders == false {
            let parent = URL(fileURLWithPath: recording.sourcePath).deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path
            let root = URL(fileURLWithPath: folder.path).resolvingSymlinksInPath().standardizedFileURL.path
            guard parent == root else { return }
        }
        if try !query("SELECT 1 FROM clip_exports WHERE fingerprint=? LIMIT 1", [recording.fingerprint]).isEmpty {
            try markDiscovered(path: recording.sourcePath, size: recording.fileSize,
                               modified: recording.sourceModified, fingerprint: recording.fingerprint)
            return
        }
        try insert(recording)
        try markDiscovered(path: recording.sourcePath, size: recording.fileSize,
                           modified: recording.sourceModified, fingerprint: recording.fingerprint)
    }
    @discardableResult public func insert(_ recording: Recording) throws -> Bool {
        if !(try query("SELECT id FROM recordings WHERE fingerprint=? OR path=?", [recording.fingerprint, recording.sourcePath])).isEmpty { return false }
        try Self.execute(db, "BEGIN IMMEDIATE")
        do {
            try write("INSERT INTO recordings VALUES(?,?,?,?)", [recording.id.uuidString, recording.fingerprint, recording.sourcePath, try json(recording)])
            let job = PersistentJob(recordingID: recording.id)
            try write("INSERT INTO jobs VALUES(?,?,?)", [job.id.uuidString, recording.id.uuidString, try json(job)])
            try Self.execute(db, "COMMIT"); changeContinuation.yield(()); return true
        } catch { try Self.execute(db, "ROLLBACK"); throw error }
    }
    public func save(_ recording: Recording) throws { try write("UPDATE recordings SET json=? WHERE id=?", [try json(recording), recording.id.uuidString]); changeContinuation.yield(()) }
    public func save(_ input: PersistentJob) throws {
        var job = input
        // A review can be upgraded to a video while its worker is saving progress.
        if job.type == .coachingReview, job.coachingVideoRequested != true,
           try self.job(job.id)?.coachingVideoRequested == true { job.coachingVideoRequested = true }
        if job.state == .failed, let error = job.error {
            try transaction {
                try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
                let phase = job.reelProgress.map { " during \($0.phase.rawValue)" } ?? ""
                try appendDiagnostic(.init(area: .processing, level: .error, reference: job.id.uuidString,
                                           message: "\(job.type.rawValue) failed\(phase). \(error)"))
            }
        } else {
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            changeContinuation.yield(())
        }
    }

    public func appendDiagnostic(_ entry: DiagnosticEntry, repeatAfter seconds: TimeInterval = 0) throws {
        if seconds > 0, !(try query("""
            SELECT 1 FROM diagnostics WHERE area=? AND reference=? AND time >= ? AND message=? LIMIT 1
            """,
            [entry.area.rawValue, entry.reference ?? "", String(entry.time.timeIntervalSince1970 - seconds), entry.message])).isEmpty { return }
        try write("INSERT INTO diagnostics VALUES (?,?,?,?,?)",
                  [entry.area.rawValue, entry.reference ?? "", String(entry.time.timeIntervalSince1970), entry.message, try json(entry)])
        try write("DELETE FROM diagnostics WHERE rowid <= (SELECT MAX(rowid) - 1200 FROM diagnostics)", [])
    }

    public func diagnostics(area: DiagnosticEntry.Area?, reference: String?) throws -> [DiagnosticEntry] {
        let area = area?.rawValue ?? ""
        let reference = reference ?? ""
        return try query("""
            SELECT json FROM diagnostics WHERE (? = '' OR area=?) AND (? = '' OR reference=?)
            ORDER BY rowid DESC LIMIT 150
            """, [area, area, reference, reference]).map { try decoder.decode(DiagnosticEntry.self, from: $0) }
    }
    private func insertJob(_ job: PersistentJob) throws {
        try write("INSERT INTO jobs VALUES(?,NULLIF(?,''),?)", [job.id.uuidString, job.recordingID?.uuidString ?? "", try json(job)])
    }

    public func finishImport(_ imported: Recording, jobID: UUID, automaticHighlights: Bool) throws {
        try Task.checkCancellation()
        guard var job = try job(jobID), job.type == .mediaImport, job.state == .running,
              job.recordingID == imported.id, imported.state == .ready else {
            throw PlatformError.invalid("Import job is no longer running.")
        }
        job.state = .completed
        job.progress = 1
        job.completedAt = Date()
        var ready = imported
        if let current = try recording(ready.id) {
            ready.favorite = current.favorite
            ready.highlightProcessingSkipped = current.highlightProcessingSkipped
        }
        try transaction {
            try write("UPDATE recordings SET json=? WHERE id=?", [try json(ready), ready.id.uuidString])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), jobID.uuidString])
            if automaticHighlights, ready.game == "the-finals", ready.highlightProcessingSkipped != true,
               try activeReel(for: ready.id) == nil {
                _ = try insertReel(for: ready.id, range: nil, analysisSourceID: nil, selection: highlightSelection())
            }
            if ready.metadata?.audioTracks ?? 0 > 0, try voiceSettings().enabled {
                try insertJob(PersistentJob(recordingID: ready.id, priority: -2, type: .voiceScan))
            }
        }
    }

    public func highlightSelection() throws -> HighlightSelection {
        try query("SELECT json FROM highlight_selection WHERE id=1").first.map {
            try decoder.decode(HighlightSelection.self, from: $0)
        } ?? HighlightSelection()
    }

    public func voiceSettings() throws -> VoiceSettings {
        try query("SELECT json FROM voice_settings WHERE id=1").first.map {
            try decoder.decode(VoiceSettings.self, from: $0)
        } ?? VoiceSettings()
    }

    /// Turning voices off stops new scans. Saved voices stay until they are deleted.
    public func updateVoiceSettings(_ settings: VoiceSettings) throws {
        try transaction {
            try write("INSERT OR REPLACE INTO voice_settings(id,json) VALUES(1,?)", [try json(settings)])
            if !settings.enabled {
                try cancelQueuedVoiceScans()
                try write("DELETE FROM voice_people", [])
            }
        }
    }

    /// The scope says who sent the list, so one from an earlier pairing is never shown.
    public func voicePeople(scope: String) throws -> VoicePeople? {
        try query("SELECT json FROM voice_people WHERE id=1 AND scope=?", [scope]).first.map {
            try decoder.decode(VoicePeople.self, from: $0)
        }
    }

    public func saveVoicePeople(_ people: VoicePeople, scope: String) throws {
        try write("INSERT OR REPLACE INTO voice_people VALUES(1,?,?)", [scope, try json(people)])
    }

    public func deleteVoicePeople() throws { try write("DELETE FROM voice_people", []) }

    private func cancelQueuedVoiceScans() throws {
        for var job in try jobs() where job.type == .voiceScan && job.state == .queued {
            job.state = .cancelled
            job.completedAt = Date()
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
        }
    }

    public func voiceProfiles() throws -> [VoiceProfile] {
        try query("SELECT json FROM voices").map { try decoder.decode(VoiceProfile.self, from: $0) }.sorted { $0.number < $1.number }
    }

    private struct VoiceSighting: Codable { let voiceID: UUID; let recordingID: UUID; let voice: DetectedVoice }

    /// The voices changed by the last answer, as they were before it. Only kept in memory.
    private var voiceUndo: [VoiceProfile]?

    private func voiceSightings() throws -> [VoiceSighting] {
        try query("SELECT json FROM voice_sightings").map { try decoder.decode(VoiceSighting.self, from: $0) }
    }

    /// Recordings with sound whose current file has not been checked for voices, newest first.
    private func recordingsWithoutVoiceScan() throws -> [Recording] {
        let checked = Set(try voiceScans())
        return try recordings().filter { $0.state == .ready && $0.metadata?.audioTracks ?? 0 > 0 && !checked.contains($0.id) }
            .sorted { $0.recordedAt > $1.recordedAt }
    }

    private func voiceScans() throws -> [UUID] {
        try query("""
            SELECT voice_scans.recording_id FROM voice_scans JOIN recordings ON recordings.id=voice_scans.recording_id
            WHERE recordings.fingerprint=voice_scans.fingerprint
            """).compactMap { UUID(uuidString: String(decoding: $0, as: UTF8.self)) }
    }

    public func voiceLibrary(problem: String?, modelInstalled: Bool) throws -> VoiceLibrary {
        let sightings = Dictionary(grouping: try voiceSightings(), by: \.voiceID)
        let dates = Dictionary(uniqueKeysWithValues: try recordings().map { ($0.id, $0.recordedAt) })
        let voices = try voiceProfiles().map { profile in
            let heard = (sightings[profile.id] ?? []).sorted {
                (dates[$0.recordingID] ?? .distantPast) > (dates[$1.recordingID] ?? .distantPast)
            }
            return VoiceSummary(profile: profile, appearances: heard.map {
                VoiceAppearance(recordingID: $0.recordingID, seconds: $0.voice.seconds)
            }, samples: VoiceSample.pick(from: heard.map { ($0.recordingID, $0.voice.segments) }).count)
        }
        return try VoiceLibrary(enabled: voiceSettings().enabled, detail: problem, modelInstalled: modelInstalled, voices: voices,
                                checkedRecordings: voiceScans(), uncheckedRecordings: recordingsWithoutVoiceScan().count,
                                canUndo: voiceUndo != nil)
    }

    public func voiceSamples(_ id: UUID) throws -> [VoiceSample] {
        let dates = Dictionary(uniqueKeysWithValues: try recordings().map { ($0.id, $0.recordedAt) })
        return VoiceSample.pick(from: try voiceSightings().filter { $0.voiceID == id }.sorted {
            (dates[$0.recordingID] ?? .distantPast) > (dates[$1.recordingID] ?? .distantPast)
        }.map { ($0.recordingID, $0.voice.segments) })
    }

    public func enqueueVoiceScan(recordingID: UUID, expectedVoices: Int? = nil) throws -> PersistentJob {
        guard try voiceSettings().enabled else { throw PlatformError.invalid("Turn on voice recognition first.") }
        guard let recording = try recording(recordingID), recording.state == .ready, recording.metadata?.audioTracks ?? 0 > 0 else {
            throw PlatformError.invalid("Choose an imported recording with sound.")
        }
        guard expectedVoices.map(VoiceMatching.expectedVoices.contains) != false else {
            throw PlatformError.invalid("Choose between 1 and 12 voices.")
        }
        if let active = try jobs().first(where: {
            $0.type == .voiceScan && $0.recordingID == recordingID && [.queued, .running].contains($0.state)
        }) {
            guard active.expectedVoices == expectedVoices else {
                throw PlatformError.invalid("This recording is already being checked for voices.")
            }
            return active
        }
        var job = PersistentJob(recordingID: recordingID, priority: -2, type: .voiceScan)
        job.expectedVoices = expectedVoices
        try insertJob(job)
        changeContinuation.yield(())
        return job
    }

    /// Queues the newest unchecked recordings, a limited number at a time so other work is not buried.
    public func enqueueMissingVoiceScans(limit: Int = 50) throws -> Int {
        guard try voiceSettings().enabled else { throw PlatformError.invalid("Turn on voice recognition first.") }
        let active = Set(try jobs().filter { $0.type == .voiceScan && [.queued, .running].contains($0.state) }.compactMap(\.recordingID))
        let waiting = try recordingsWithoutVoiceScan().filter { !active.contains($0.id) }.prefix(limit)
        for recording in waiting { _ = try enqueueVoiceScan(recordingID: recording.id) }
        return waiting.count
    }

    /// Matches and saves in one step, so a voice deleted or renamed during the scan is never brought back.
    public func completeVoiceScan(_ jobID: UUID, fingerprint: String, heard: [DetectedVoice]) throws {
        try Task.checkCancellation()
        guard try voiceSettings().enabled else { throw CancellationError() }
        guard var job = try job(jobID), job.type == .voiceScan, job.state == .running, let recordingID = job.recordingID,
              try recording(recordingID)?.fingerprint == fingerprint else {
            throw PlatformError.invalid("The voice scan is no longer running.")
        }
        let known = Dictionary(grouping: try voiceSightings(), by: \.voiceID).mapValues { $0.map(\.voice.print) }
        var number = try voiceProfiles().last?.number ?? 0
        job.state = .completed
        job.progress = 1
        job.completedAt = Date()
        try transaction {
            try write("DELETE FROM voice_sightings WHERE recording_id=?", [recordingID.uuidString])
            for match in VoiceMatching.match(heard, to: known) {
                let voiceID: UUID
                if let profile = match.profile { voiceID = profile }
                else {
                    number += 1
                    let profile = VoiceProfile(number: number)
                    voiceID = profile.id
                    try write("INSERT INTO voices VALUES(?,?)", [voiceID.uuidString, try json(profile)])
                }
                try saveVoiceSighting(VoiceSighting(voiceID: voiceID, recordingID: recordingID, voice: match.voice))
            }
            try write("INSERT OR REPLACE INTO voice_scans VALUES(?,?)", [recordingID.uuidString, fingerprint])
            try write("DELETE FROM voices WHERE json_extract(json,'$.name') IS NULL AND id NOT IN (SELECT voice_id FROM voice_sightings)", [])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
        }
        voiceUndo = nil
    }

    private func saveVoiceSighting(_ sighting: VoiceSighting) throws {
        try write("INSERT INTO voice_sightings VALUES(?,?,?)",
                  [sighting.voiceID.uuidString, sighting.recordingID.uuidString, try json(sighting)])
    }

    private func voiceProfile(_ id: UUID) throws -> VoiceProfile {
        guard let profile = try voiceProfiles().first(where: { $0.id == id }) else { throw PlatformError.missing("Voice not found.") }
        return profile
    }

    /// Saves who some voices are. Voices stay separate and only share a person, so any answer can be changed later.
    public func answerVoices(_ ids: Set<UUID>, _ answer: VoiceAnswer) throws {
        let profiles = try voiceProfiles()
        guard !ids.isEmpty, ids.isSubset(of: profiles.map(\.id)) else { throw PlatformError.missing("Voice not found.") }
        let others = profiles.filter { !ids.contains($0.id) && $0.ignored != true }
        func same(_ profile: VoiceProfile, _ name: String) -> Bool { profile.name?.caseInsensitiveCompare(name) == .orderedSame }
        var name: String?
        var member: DiscordPlayerMember?
        var embarkID: String?
        var changed = ids
        switch answer {
        case .name(let input):
            guard let typed = try VoiceProfile.validatedName(input) else { throw PlatformError.invalid("Type a name first.") }
            let person = others.first { same($0, typed) }
            name = person?.name ?? typed
            let identity = person ?? profiles.first { ids.contains($0.id) && same($0, typed) }
            member = identity?.discord
            embarkID = identity?.embarkID
        case .discord(let tagged):
            guard let display = try VoiceProfile.validatedName(tagged.displayName) else { throw PlatformError.invalid("Type a name first.") }
            name = display
            member = tagged
            embarkID = profiles.first { $0.discord?.id == tagged.id }?.embarkID
            // The same member under an older name, or the same name typed by hand, is the same person.
            changed.formUnion(others.filter { $0.discord?.id == tagged.id || $0.discord == nil && same($0, display) }.map(\.id))
        case .player(let rawID, let tagged):
            let id = try MatchSnapshot.validatedEmbarkID(rawID)
            let linked = profiles.filter { $0.embarkID?.caseInsensitiveCompare(id) == .orderedSame }
            member = tagged ?? linked.first?.discord
            if let member, profiles.contains(where: {
                $0.discord?.id == member.id && $0.embarkID != nil && $0.embarkID?.caseInsensitiveCompare(id) != .orderedSame
            }) { throw PlatformError.invalid("This Discord account already belongs to another player.") }
            name = member?.displayName ?? String(id.prefix(while: { $0 != "#" }))
            embarkID = id
            changed.formUnion(linked.map(\.id))
            if let member { changed.formUnion(profiles.filter { $0.discord?.id == member.id }.map(\.id)) }
        case .sameAs(let id):
            guard let person = profiles.first(where: { $0.id == id }), person.name != nil, person.ignored != true else {
                throw PlatformError.missing("That person is no longer on the list.")
            }
            name = person.name
            member = person.discord
            embarkID = person.embarkID
        case .gameAnnouncer, .unknown: break
        }
        let before = profiles.filter { changed.contains($0.id) }
        try transaction {
            for var profile in before {
                profile.name = name
                profile.discord = member
                profile.embarkID = embarkID
                profile.ignored = answer == .gameAnnouncer ? true : nil
                try saveVoiceProfile(profile)
            }
        }
        voiceUndo = before
        changeContinuation.yield(())
    }

    private func saveVoiceProfile(_ profile: VoiceProfile) throws {
        try write("UPDATE voices SET json=? WHERE id=?", [try json(profile), profile.id.uuidString])
    }

    /// Takes back the last answer. A new scan or a deletion ends that chance.
    public func undoVoiceAnswer() throws {
        guard let before = voiceUndo else { throw PlatformError.invalid("There is nothing to undo any more.") }
        try transaction { for profile in before { try saveVoiceProfile(profile) } }
        voiceUndo = nil
        changeContinuation.yield(())
    }

    /// When each voice talks in one recording, for the names next to a clip.
    public func recordingVoices(_ recordingID: UUID) throws -> [RecordingVoice] {
        try voiceSightings().filter { $0.recordingID == recordingID }.map { RecordingVoice(voiceID: $0.voiceID, segments: $0.voice.segments) }
    }

    public func speakers(in recordings: Set<UUID>, people: VoicePeopleStatus) throws -> [UUID: [SpeakingPerson]] {
        guard try voiceSettings().enabled else { return [:] }
        let profiles = Dictionary(uniqueKeysWithValues: try voiceProfiles().map { ($0.id, $0) })
        var result: [UUID: [SpeakingPerson]] = [:]
        for sighting in try voiceSightings() where recordings.contains(sighting.recordingID) {
            guard let profile = profiles[sighting.voiceID], profile.ignored != true, let name = profile.name else { continue }
            let member = profile.discord ?? people.links.first {
                $0.embarkID.caseInsensitiveCompare(profile.embarkID ?? "") == .orderedSame
            }?.member
            let speaker = SpeakingPerson(name: name, segments: sighting.voice.segments, avatar: member.flatMap { people.avatars[$0.id] })
            result[sighting.recordingID, default: []].append(speaker)
        }
        return result
    }

    public func deleteVoice(_ id: UUID) throws {
        _ = try voiceProfile(id)
        try erasingVoices { try write("DELETE FROM voices WHERE id=?", [id.uuidString]) }
    }

    /// Forgets every voice and which recordings were checked, so a later scan starts again from nothing.
    public func deleteAllVoices() throws {
        try erasingVoices {
            try cancelQueuedVoiceScans()
            try write("DELETE FROM voices", [])
            try write("DELETE FROM voice_scans", [])
        }
    }

    /// Voiceprints identify people, so deleted ones are overwritten in the database file and its log.
    private func erasingVoices(_ body: () throws -> Void) throws {
        voiceUndo = nil
        try Self.execute(db, "PRAGMA secure_delete=ON")
        defer { try? Self.execute(db, "PRAGMA secure_delete=OFF") }
        try transaction(body)
        try Self.execute(db, "PRAGMA wal_checkpoint(TRUNCATE)")
    }

    public func finalsContextSettings() throws -> FinalsContextSettings {
        try query("SELECT json FROM finals_context_settings WHERE id=1").first.map {
            try decoder.decode(FinalsContextSettings.self, from: $0)
        } ?? FinalsContextSettings()
    }

    public func saveFinalsContextSettings(_ settings: FinalsContextSettings) throws {
        try write("INSERT OR REPLACE INTO finals_context_settings(id,json) VALUES(1,?)", [try json(settings)])
        changeContinuation.yield(())
    }

    public func playScopeSettings() throws -> PlayScopeSettings {
        try query("SELECT json FROM playscope_settings WHERE id=1").first.map {
            try decoder.decode(PlayScopeSettings.self, from: $0)
        } ?? PlayScopeSettings()
    }

    public func updatePlayScopeSettings(_ input: PlayScopeSettings) throws -> PlayScopeSettings {
        let settings = try input.validated()
        try write("INSERT OR REPLACE INTO playscope_settings(id,json) VALUES(1,?)", [try json(settings)])
        return settings
    }

    public func updateHighlightSelection(_ input: HighlightSelection) throws -> HighlightSelection {
        let selection = try input.validated()
        try write("INSERT OR REPLACE INTO highlight_selection(id,json) VALUES(1,?)", [try json(selection)])
        changeContinuation.yield(())
        return selection
    }

    public func folderProcessingSettings(defaults: FolderProcessingSettings) throws -> FolderProcessingSettings {
        try query("SELECT json FROM folder_processing_settings WHERE id=1").first.map {
            try decoder.decode(FolderProcessingSettings.self, from: $0)
        } ?? defaults
    }

    public func updateFolderProcessingSettings(_ input: FolderProcessingSettings) throws -> FolderProcessingSettings {
        let settings = try input.validated()
        try write("INSERT OR REPLACE INTO folder_processing_settings(id,json) VALUES(1,?)", [try json(settings)])
        changeContinuation.yield(())
        return settings
    }

    public func enqueueReel(recordingID: UUID, range: ScanRange?, analysisSourceID: UUID? = nil, rescan: Bool = false) throws -> PersistentJob {
        guard let recording = try recording(recordingID),
              recording.state == .ready, let metadata = recording.metadata else {
            throw PlatformError.invalid("Wait for the recording to finish importing.")
        }
        guard recording.game == "the-finals" else {
            throw PlatformError.invalid("Automatic highlights currently support THE FINALS.")
        }
        guard recording.highlightProcessingSkipped != true else {
            throw PlatformError.invalid("Resume highlight processing for this recording before building a reel.")
        }
        guard !rescan || analysisSourceID == nil else { throw PlatformError.invalid("Choose a fresh scan or a saved scan.") }
        let selection = try highlightSelection()
        var checkedRange = try range?.validated(for: metadata.duration)
        var savedScan = analysisSourceID
        if let analysisSourceID {
            guard range == nil, let originalJob = try job(analysisSourceID), originalJob.state == .completed,
                  let report = try reel(analysisSourceID), report.recordingID == recordingID,
                  report.sourceFingerprint == recording.fingerprint else {
                throw PlatformError.invalid("Choose a completed analysis of this recording without changing its scan range.")
            }
            checkedRange = try originalJob.scanRange?.validated(for: metadata.duration)
        }
        let previous = rescan ? nil : try latestReelJob(for: recordingID, range: checkedRange)
        if let previous, analysisSourceID == nil,
           try reel(previous.id)?.sourceFingerprint == recording.fingerprint {
            savedScan = previous.id
        }
        if let current = try activeReel(for: recordingID) {
            guard current.scanRange == checkedRange, current.analysisSourceID == savedScan,
                  (current.highlightSelection ?? selection) == selection else {
                throw PlatformError.invalid("A different highlight job is already queued for this recording.")
            }
            return current
        }
        let automaticFinals = try finalsContextSettings().automatic
        if let previous, previous.reelRemovedAt == nil, previous.reelOutcome == .noEligibleCues,
           previous.highlightSelection == selection,
           analysisSourceID == nil || analysisSourceID == previous.id || analysisSourceID == previous.analysisSourceID,
           let report = try reel(previous.id), report.sourceFingerprint == recording.fingerprint,
           report.editorVersion == ReelReport.currentEditorVersion,
           !selection.detectsVoiceReactions || recording.metadata?.audioTracks == 0 || report.voiceReactions != nil,
           !selection.usesDialogue || report.voiceReactions?.isEmpty != false || report.dialogueContexts != nil,
           !automaticFinals || report.finalsContext == .matched,
           !report.needsCashoutContextReview, !report.needsCashoutSequenceReview,
           !report.needsLaughterReview(for: selection), !report.needsFrustrationReview(for: selection) {
            return previous
        }
        let queued = try insertReel(for: recordingID, range: checkedRange, analysisSourceID: savedScan, selection: selection)
        changeContinuation.yield(())
        return queued
    }

    /// A recheck leaves previous exports available and joins existing work for the recording.
    public func enqueueRecordingRecheck(_ recordingID: UUID) throws -> Bool {
        if try activeReel(for: recordingID) != nil { return false }
        _ = try enqueueReel(recordingID: recordingID, range: nil, rescan: true)
        return true
    }

    private func insertReel(for recordingID: UUID, range: ScanRange?, analysisSourceID: UUID?,
                            selection: HighlightSelection) throws -> PersistentJob {
        var job = PersistentJob(recordingID: recordingID, priority: -1, type: .highlightReel, scanRange: range)
        job.analysisSourceID = analysisSourceID
        job.highlightSelection = selection
        try insertJob(job)
        return job
    }

    private func latestReelJob(for recordingID: UUID, range: ScanRange?) throws -> PersistentJob? {
        let jobs = try query("""
            SELECT jobs.json FROM jobs JOIN reels ON reels.job_id=jobs.id WHERE recording_id=?
            AND json_extract(jobs.json,'$.state')='completed' ORDER BY jobs.rowid DESC
            """, [recordingID.uuidString])
        for data in jobs {
            let job = try decoder.decode(PersistentJob.self, from: data)
            if job.scanRange == range { return job }
        }
        return nil
    }

    private func activeReel(for recordingID: UUID) throws -> PersistentJob? {
        try query("""
            SELECT json FROM jobs WHERE recording_id=? AND json_extract(json,'$.type')='highlightReel'
            AND json_extract(json,'$.state') IN ('queued','running') LIMIT 1
            """, [recordingID.uuidString]).first.map { try decoder.decode(PersistentJob.self, from: $0) }
    }

    public func setReelProgress(_ id: UUID, phase: ReelProcessingProgress.Phase, fraction: Double? = nil,
                                range: ScanRange? = nil, markers: [ReelProgressMarker]? = nil,
                                previewTime: Double? = nil) throws {
        guard var job = try job(id), job.state == .running else { return }
        let previous = job.reelProgress
        let value = fraction.flatMap { $0.isFinite ? min(1, max(0, $0)) : nil }
        let update = ReelProcessingProgress(phase: phase, fraction: value, range: range, markers: markers,
                                            previewTime: previewTime ?? previous?.previewTime)
        guard update != previous else { return }
        job.reelProgress = update
        job.progressUpdatedAt = Date()
        switch phase {
        case .recovering: job.progress = 0
        case .scanning: job.progress = (value ?? 0) * 0.8
        case .planning: job.progress = 0.8
        case .rendering: job.progress = 0.85 + (value ?? 0) * 0.12
        case .saving: job.progress = 0.97
        }
        try save(job)
    }

    public func completeReel(_ report: ReelReport) throws {
        try Task.checkCancellation()
        guard var job = try job(report.jobID), job.type == .highlightReel, job.state == .running,
              job.recordingID == report.recordingID else {
            throw PlatformError.invalid("Highlight job is no longer running.")
        }
        job.state = .completed
        job.progress = 1
        job.reelProgress = nil
        job.renderReady = nil
        job.completedAt = Date()
        job.reelOutcome = report.artifact == nil ? .noEligibleCues : .exported
        job.reelPosterTime = report.posterTime
        job.reelTitle = report.identity?.title
        if report.artifact != nil {
            job.highlightCounts = HighlightCounts(cues: report.cues, segments: report.segments)
        }
        let source = try recording(report.recordingID)
        let detectedMode = report.pointBreakHUD == true || source?.detectedGameMode == "Point Break"
            ? "Point Break" : HUDCue.inferredFinalsMode(from: report.cues)
        try transaction {
            try write("INSERT INTO reels(job_id,json) VALUES(?,?)", [report.jobID.uuidString, try json(report)])
            try write("DELETE FROM reel_render_checkpoints WHERE job_id=?", [job.id.uuidString])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            if var updated = source {
                if let detectedMode { updated.detectedGameMode = detectedMode }
                if job.scanRange == nil {
                    updated.detectedEliminations = HUDCue.detectedPlayerEliminations(in: report.cues)
                    updated.loadoutSightings = report.loadoutSightings ?? updated.loadoutSightings
                }
                if updated != source {
                    try write("UPDATE recordings SET json=? WHERE id=?", [try json(updated), updated.id.uuidString])
                }
            }
        }
    }

    private func clipReviews() throws -> [ClipReview] {
        try query("SELECT json FROM clip_reviews").map { try decoder.decode(ClipReview.self, from: $0) }
    }

    public func clipPreferences() throws -> ClipPreferences {
        ClipPreferences(reviews: try clipReviews())
    }

    public func clipReviewQueue() throws -> [ClipReviewItem] {
        let reviews = Dictionary(grouping: try clipReviews(), by: \.jobID)
        var seen = Set<UUID>()
        var result: [ClipReviewItem] = []
        for job in try jobs() where job.type == .highlightReel && job.state == .completed &&
            job.reelRemovedAt == nil && job.reelOutcome == .exported {
            guard let recordingID = job.recordingID else { continue }
            let latest = seen.insert(recordingID).inserted
            guard latest || reviews[job.id] != nil, let report = try reel(job.id), report.artifact != nil else { continue }
            var offset = 0.0
            for index in report.segments.indices {
                let review = reviews[job.id]?.first { $0.index == index }
                let item = ClipReviewItem(report: report, index: index, offset: offset, review: review)
                offset = item.playback.end
                if latest || review != nil { result.append(item) }
            }
        }
        return result
    }

    public func saveClipReview(jobID: UUID, index: Int, rating: Int, comment: String) throws -> ClipReview {
        let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...5).contains(rating), text.utf8.count <= 4000 else {
            throw PlatformError.invalid("Choose a rating from 1 to 5 and keep comments under 4,000 bytes.")
        }
        guard let job = try job(jobID), job.state == .completed, job.type == .highlightReel, job.reelRemovedAt == nil,
              let report = try reel(jobID), report.artifact != nil, report.segments.indices.contains(index) else {
            throw PlatformError.missing("This highlight play is unavailable.")
        }
        let item = ClipReviewItem(report: report, index: index, offset: 0, review: nil)
        let review = ClipReview(jobID: jobID, index: index, rating: rating, comment: text,
            patterns: item.patterns, recordingID: report.recordingID, source: item.source)
        try write("""
            INSERT INTO clip_reviews(job_id, segment_index, json) VALUES (?,?,?)
            ON CONFLICT(job_id, segment_index) DO UPDATE SET json=excluded.json
            """, [jobID.uuidString, String(index), try json(review)])
        changeContinuation.yield(())
        return review
    }

    public func reel(_ jobID: UUID) throws -> ReelReport? {
        try query("SELECT json FROM reels WHERE job_id=?", [jobID.uuidString]).first.map {
            try decoder.decode(ReelReport.self, from: $0)
        }
    }

    private func latestRecordingAnalysis(_ recording: Recording, fullOnly: Bool = false) throws -> ReelReport? {
        try query("""
            SELECT reels.json FROM reels JOIN jobs ON reels.job_id=jobs.id
            WHERE jobs.recording_id=? AND json_extract(jobs.json,'$.state')='completed'
            AND json_extract(reels.json,'$.sourceFingerprint')=?
            AND (?='no' OR json_extract(jobs.json,'$.scanRange') IS NULL)
            ORDER BY json_extract(jobs.json,'$.scanRange') IS NOT NULL, jobs.rowid DESC LIMIT 1
            """, [recording.id.uuidString, recording.fingerprint, fullOnly ? "yes" : "no"]).first.map {
                try decoder.decode(ReelReport.self, from: $0)
            }
    }

    public func recordingTimeline(_ id: UUID) throws -> RecordingTimeline? {
        guard let recording = try recording(id), let report = try latestRecordingAnalysis(recording) else { return nil }
        return RecordingTimeline(range: report.range, cues: report.cues, reactions: report.voiceReactions ?? [])
    }

    public func recordingMatchCues(_ recording: Recording) throws -> [HUDCue] {
        try latestRecordingAnalysis(recording)?.cues ?? []
    }

    public func coachingRecordingIDs() throws -> [UUID] {
        try recordings().filter { recording in
            guard recording.state == .ready, recording.game == "the-finals" else { return false }
            return try latestRecordingAnalysis(recording, fullOnly: true) != nil
        }.map(\.id)
    }

    public func enqueueCoaching(recordingID: UUID, regenerate: Bool = false, renderVideo: Bool = false) throws -> PersistentJob {
        guard let recording = try recording(recordingID), recording.state == .ready,
              recording.game == "the-finals", let analysis = try latestRecordingAnalysis(recording, fullOnly: true) else {
            throw PlatformError.invalid("Complete a full gameplay scan before starting a coaching review.")
        }
        let existing = try jobs().filter { $0.type == .coachingReview && $0.recordingID == recordingID }
        if var active = existing.first(where: { $0.state == .queued || $0.state == .running }) {
            guard active.scanRange == nil else { throw PlatformError.invalid("A clip review is already running for this recording.") }
            if renderVideo, active.coachingVideoRequested != true {
                active.coachingVideoRequested = true; try save(active)
            }
            return active
        }
        if !regenerate, let completed = existing.first(where: { $0.state == .completed && $0.scanRange == nil && $0.analysisSourceID == analysis.jobID }),
           try coachingReview(completed.id)?.chapters.contains(where: { $0.sourceRange != nil }) == true {
            return renderVideo ? try enqueueCoachingVideo(reviewID: completed.id) : completed
        }
        var job = PersistentJob(recordingID: recordingID, priority: -2, type: .coachingReview)
        job.analysisSourceID = analysis.jobID
        job.coachingVideoRequested = renderVideo
        try insertJob(job)
        changeContinuation.yield(())
        return job
    }

    public func enqueueCoachingSample(recordingID: UUID, range: ScanRange, frameTimes: [Double]) throws -> PersistentJob {
        guard let source = try recording(recordingID), source.state == .ready, source.game == "the-finals",
              let duration = source.metadata?.duration, let analysis = try latestRecordingAnalysis(source, fullOnly: true) else {
            throw PlatformError.invalid("Complete a full gameplay scan before reviewing a clip.")
        }
        let checked = try range.validated(for: duration)
        guard checked.duration >= 2, checked.duration <= 20, frameTimes.count == 3,
              Set(frameTimes).count == 3, frameTimes == frameTimes.sorted(),
              frameTimes.allSatisfy({ $0.isFinite && $0 >= checked.start && $0 < checked.end }) else {
            throw PlatformError.invalid("Choose a 2–20 second clip with three distinct frame timestamps inside it.")
        }
        if let active = try jobs().first(where: { $0.type == .coachingReview && $0.recordingID == recordingID &&
            ($0.state == .queued || $0.state == .running) }) {
            guard active.scanRange == checked, active.coachingFrameTimes == frameTimes else {
                throw PlatformError.invalid("A different review is already running for this recording.")
            }
            return active
        }
        var job = PersistentJob(recordingID: recordingID, priority: -2, type: .coachingReview, scanRange: checked)
        job.analysisSourceID = analysis.jobID; job.coachingFrameTimes = frameTimes
        try insertJob(job); changeContinuation.yield(())
        return job
    }

    public func coachingSample(_ reviewID: UUID) throws -> CoachingVisualSample? {
        try query("SELECT json FROM coaching_samples WHERE job_id=?", [reviewID.uuidString]).first.map {
            try decoder.decode(CoachingVisualSample.self, from: $0)
        }
    }

    public func coachingReviews() throws -> [CoachingReview] {
        try query("SELECT coaching_reviews.json FROM coaching_reviews JOIN jobs ON jobs.id=coaching_reviews.job_id ORDER BY jobs.rowid DESC LIMIT 100")
            .map { try decoder.decode(CoachingReview.self, from: $0) }
    }

    public func coachingReview(_ id: UUID) throws -> CoachingReview? {
        guard let job = try job(id), job.state == .completed else { return nil }
        if let row = try query("SELECT json FROM coaching_reviews WHERE job_id=?", [id.uuidString]).first {
            return try decoder.decode(CoachingReview.self, from: row)
        }
        if let row = try query("SELECT report FROM coaching_external WHERE job_id=? AND report IS NOT NULL", [id.uuidString]).first {
            return try decoder.decode(CoachingExternalReview.self, from: row).structuredReview
        }
        return nil
    }

    public func allCoachingReviews() throws -> [CoachingReview] {
        let external = try externalCoachingReviews().compactMap(\.structuredReview).filter { try job($0.jobID)?.state == .completed }
        return (try coachingReviews() + external).sorted { $0.createdAt > $1.createdAt }
    }

    public func coachingNotes() throws -> [CoachingMatchNote] {
        try query("SELECT json FROM coaching_notes").map { try decoder.decode(CoachingMatchNote.self, from: $0) }
    }

    @discardableResult public func saveCoachingNote(recordingID: UUID, text: String) throws -> CoachingMatchNote {
        guard try recording(recordingID) != nil else { throw PlatformError.missing("Recording not found.") }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.utf8.count <= 4_000 else { throw PlatformError.invalid("Keep match notes under 4,000 bytes.") }
        let note = CoachingMatchNote(recordingID: recordingID, text: cleaned)
        if cleaned.isEmpty { try write("DELETE FROM coaching_notes WHERE recording_id=?", [recordingID.uuidString]) }
        else { try write("INSERT OR REPLACE INTO coaching_notes(recording_id,json) VALUES(?,?)", [recordingID.uuidString, try json(note)]) }
        changeContinuation.yield(())
        return note
    }

    public func coachingHistory(for recording: Recording, embarkID: String?) throws -> (count: Int, notes: Int, text: String) {
        let notes = Dictionary(uniqueKeysWithValues: try coachingNotes().map { ($0.recordingID, $0.text) })
        var seen = Set<UUID>()
        var history: [CoachingReview] = []
        if let embarkID {
            let local = try query("""
                SELECT coaching_reviews.json FROM coaching_reviews JOIN jobs ON jobs.id=coaching_reviews.job_id
                WHERE json_extract(coaching_reviews.json, '$.embarkID') = ? COLLATE NOCASE
                AND json_extract(jobs.json, '$.state') = 'completed'
                """, [embarkID]).map { try decoder.decode(CoachingReview.self, from: $0) }
            let external = try query("""
                SELECT coaching_external.report FROM coaching_external JOIN jobs ON jobs.id=coaching_external.job_id
                WHERE json_extract(coaching_external.report, '$.structuredReview.embarkID') = ? COLLATE NOCASE
                AND json_extract(jobs.json, '$.state') = 'completed'
                """, [embarkID]).compactMap { try decoder.decode(CoachingExternalReview.self, from: $0).structuredReview }
            history = (local + external).sorted {
                $0.recordedAt == $1.recordedAt ? $0.createdAt > $1.createdAt : $0.recordedAt > $1.recordedAt
            }
        }
        let prior = history.filter { review in
            review.sampleRange == nil && review.recordingID != recording.id && review.recordedAt < recording.recordedAt &&
                seen.insert(review.recordingID).inserted
        }.prefix(5)
        var lines: [String] = []
        var noteCount = 0
        if let current = notes[recording.id], !current.isEmpty {
            lines.append("Player's current match notes: \(String(current.prefix(800)))"); noteCount += 1
        }
        for review in prior {
            let date = review.recordedAt.formatted(date: .abbreviated, time: .omitted)
            lines.append("Prior review \(date). Priorities: \(review.priorities.prefix(2).map { String($0.prefix(200)) }.joined(separator: "; "))")
            if let strength = review.strengths.first { lines.append("Observed strength: \(strength.prefix(200))") }
            if let practice = review.practice.first { lines.append("Practice target: \(practice.prefix(180))") }
            if let note = notes[review.recordingID], !note.isEmpty {
                lines.append("Player's notes for \(date): \(String(note.prefix(500)))"); noteCount += 1
            }
        }
        return (prior.count, noteCount, lines.joined(separator: "\n"))
    }

    public func estimateRecordingCoaching(recordingID: UUID, model: String?, renderVideo: Bool, roster: [String], cliAvailable: Bool,
                                          now: Date = Date()) throws -> CoachingExternalEstimate {
        guard let source = try recording(recordingID), source.state == .ready, source.game == "the-finals",
              let analysis = try latestRecordingAnalysis(source, fullOnly: true) else {
            throw PlatformError.invalid("Complete a full gameplay scan before estimating a Codex review.")
        }
        let candidates = CoachingCandidate.select(cues: analysis.cues, duration: analysis.range.end,
            sightings: analysis.loadoutSightings ?? source.loadoutSightings ?? [], player: source.player, requireFirstPersonEvidence: true)
        guard !candidates.isEmpty else {
            throw PlatformError.invalid("This recording has no confirmed first-person HUD evidence for a Codex review. Choose a recording with the player's own gameplay.")
        }
        let matching = WatchRoster.lookupIDs(roster).filter { WatchRoster.handle($0) == WatchRoster.handle(source.player) }
        let identity = WatchRoster.lookupIDs([source.player]).first ?? (matching.count == 1 ? matching.first : nil)
        let history = try coachingHistory(for: source, embarkID: identity)
        let evidence = CoachingDirectEvidence(recording: source, analysis: analysis, embarkID: identity, candidates: candidates,
            previousReviews: history.count, notesIncluded: history.notes, renderVideo: renderVideo)
        let plan = try CoachingExternalPlan(recording: source, analysis: analysis, evidence: evidence, prior: history.text,
            model: model, now: now, overhead: try coachingOverhead(model: model))
        return try saveCoachingEstimate(plan, cliAvailable: cliAvailable, now: now)
    }

    private func coachingOverhead(model: String?) throws -> Int {
        let requested = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalized = requested.flatMap { $0.isEmpty ? nil : $0 }
        var overhead = CoachingExternalPlan.initialCLIOverhead
        for receipt in try externalCoachingReviews().filter({ $0.model == normalized }).prefix(5) {
            if let previousPlan = try externalCoachingPlan(receipt.jobID) {
                overhead = max(overhead, receipt.inputTokens - previousPlan.estimatedPayloadTokens + 1_000)
            }
        }
        return overhead
    }

    private func saveCoachingEstimate(_ plan: CoachingExternalPlan, cliAvailable: Bool, now: Date) throws -> CoachingExternalEstimate {
        try transaction {
            try write("DELETE FROM coaching_external WHERE job_id IS NULL AND expires<?", [String(now.timeIntervalSince1970)])
            try write("INSERT INTO coaching_external(id,expires,plan) VALUES(?,?,?)",
                      [plan.id.uuidString, String(plan.expiresAt.timeIntervalSince1970), try json(plan)])
        }
        return CoachingExternalEstimate(plan: plan, cliAvailable: cliAvailable)
    }

    public func estimateExternalCoaching(reviewIDs: [UUID], model: String?, cliAvailable: Bool, visual: Bool = false,
                                          now: Date = Date()) throws -> CoachingExternalEstimate {
        let ids = Set(reviewIDs)
        let selected = try coachingReviews().filter { ids.contains($0.jobID) }
        guard !selected.isEmpty, selected.count <= 20, selected.count == ids.count else {
            throw PlatformError.invalid("Select up to 20 completed local coaching reviews.")
        }
        let overhead = try coachingOverhead(model: model)
        let plan: CoachingExternalPlan
        if visual {
            guard selected.count == 1, let review = selected.first, let sample = try coachingSample(review.jobID) else {
                throw PlatformError.invalid("Select one completed clip review with three saved stills.")
            }
            plan = try CoachingExternalPlan(review: review, sample: sample, model: model, now: now, overhead: overhead)
        } else { plan = try CoachingExternalPlan(reviews: selected, model: model, now: now, overhead: overhead) }
        return try saveCoachingEstimate(plan, cliAvailable: cliAvailable, now: now)
    }

    public func approveExternalCoaching(_ id: UUID, now: Date = Date()) throws -> PersistentJob {
        if let existing = try query("SELECT jobs.json FROM coaching_external JOIN jobs ON jobs.id=coaching_external.job_id WHERE coaching_external.id=?",
                                    [id.uuidString]).first { return try decoder.decode(PersistentJob.self, from: existing) }
        guard let data = try query("SELECT plan FROM coaching_external WHERE id=? AND job_id IS NULL AND expires>=?",
                                   [id.uuidString, String(now.timeIntervalSince1970)]).first else {
            throw PlatformError.invalid("This estimate expired or was declined. Create a new estimate.")
        }
        let plan = try decoder.decode(CoachingExternalPlan.self, from: data)
        var job = PersistentJob(recordingID: plan.directEvidence?.recordingID, priority: -2, type: .coachingExternal)
        job.analysisSourceID = plan.directEvidence?.analysisID
        job.coachingVideoRequested = plan.directEvidence?.renderVideo
        try transaction {
            try insertJob(job)
            try write("UPDATE coaching_external SET job_id=? WHERE id=?", [job.id.uuidString, plan.id.uuidString])
        }
        return job
    }

    public func declineExternalCoaching(_ id: UUID) throws {
        try write("DELETE FROM coaching_external WHERE id=? AND job_id IS NULL", [id.uuidString])
    }

    public func externalCoachingPlan(_ jobID: UUID) throws -> CoachingExternalPlan? {
        try query("SELECT plan FROM coaching_external WHERE job_id=?", [jobID.uuidString]).first.map {
            try decoder.decode(CoachingExternalPlan.self, from: $0)
        }
    }

    public func externalCoachingReviews() throws -> [CoachingExternalReview] {
        try query("SELECT report FROM coaching_external WHERE report IS NOT NULL ORDER BY rowid DESC LIMIT 30")
            .map { try decoder.decode(CoachingExternalReview.self, from: $0) }
    }

    public func checkpointExternalCoaching(_ review: CoachingExternalReview) throws {
        guard let job = try job(review.jobID), job.type == .coachingExternal, job.state == .running,
              let plan = try externalCoachingPlan(job.id), plan.reviewIDs == review.reviewIDs else {
            throw PlatformError.invalid("External coaching job is no longer running.")
        }
        try write("UPDATE coaching_external SET report=? WHERE job_id=?", [try json(review), job.id.uuidString])
        changeContinuation.yield(())
    }

    public func completeExternalCoaching(_ review: CoachingExternalReview) throws {
        try Task.checkCancellation()
        guard var job = try job(review.jobID), job.type == .coachingExternal, job.state == .running,
              let plan = try externalCoachingPlan(job.id), plan.reviewIDs == review.reviewIDs else {
            throw PlatformError.invalid("External coaching job is no longer running.")
        }
        job.state = .completed; job.progress = 1; job.completedAt = Date()
        try transaction {
            try write("UPDATE coaching_external SET report=? WHERE job_id=?", [try json(review), job.id.uuidString])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            if job.coachingVideoRequested == true, let structured = review.structuredReview {
                try insertJob(makeCoachingVideoJob(structured))
            }
        }
    }

    public func completeCoaching(_ review: CoachingReview, sample: CoachingVisualSample? = nil) throws {
        try Task.checkCancellation()
        guard var job = try job(review.jobID), job.type == .coachingReview, job.state == .running,
              job.recordingID == review.recordingID, job.analysisSourceID == review.analysisID else {
            throw PlatformError.invalid("Coaching job is no longer running.")
        }
        if let sample {
            guard job.scanRange == sample.range, review.sampleRange == sample.range,
                  job.recordingID == sample.recordingID, sample.frames.count == 3 else {
                throw PlatformError.invalid("The saved clip evidence does not match the queued review.")
            }
        }
        job.state = .completed; job.progress = 1; job.completedAt = Date()
        try transaction {
            try write("INSERT INTO coaching_reviews(job_id,json) VALUES(?,?)", [review.jobID.uuidString, try json(review)])
            if let sample {
                try write("INSERT INTO coaching_samples(job_id,json) VALUES(?,?)", [review.jobID.uuidString, try json(sample)])
            }
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            if job.coachingVideoRequested == true { try insertJob(makeCoachingVideoJob(review)) }
        }
    }

    private func makeCoachingVideoJob(_ review: CoachingReview) -> PersistentJob {
        var job = PersistentJob(recordingID: review.recordingID, priority: -2, type: .coachingVideo)
        job.coachingReviewID = review.jobID; job.analysisSourceID = review.analysisID
        return job
    }

    public func enqueueCoachingVideo(reviewID: UUID, regenerate: Bool = false) throws -> PersistentJob {
        guard let review = try coachingReview(reviewID), !review.chapters.isEmpty else {
            throw PlatformError.invalid("Choose a completed coaching review with evidence chapters.")
        }
        let matching = try jobs().filter { $0.type == .coachingVideo && $0.coachingReviewID == reviewID }
        if let active = matching.first(where: { $0.state == .queued || $0.state == .running }) { return active }
        if !regenerate, let finished = matching.first(where: { $0.state == .completed }), try coachingVideo(finished.id) != nil { return finished }
        let job = makeCoachingVideoJob(review)
        try insertJob(job); changeContinuation.yield(())
        return job
    }

    public func coachingVideo(_ id: UUID) throws -> CoachingVideoReport? {
        try query("SELECT json FROM coaching_videos WHERE job_id=?", [id.uuidString]).first.map {
            try decoder.decode(CoachingVideoReport.self, from: $0)
        }
    }

    public func coachingVideos() throws -> [CoachingVideoReport] {
        try query("SELECT coaching_videos.json FROM coaching_videos JOIN jobs ON jobs.id=coaching_videos.job_id ORDER BY jobs.rowid DESC LIMIT 100")
            .map { try decoder.decode(CoachingVideoReport.self, from: $0) }
    }

    public func completeCoachingVideo(_ report: CoachingVideoReport) throws {
        try Task.checkCancellation()
        guard var job = try job(report.jobID), job.type == .coachingVideo, job.state == .running,
              job.coachingReviewID == report.reviewID, job.recordingID == report.recordingID,
              report.artifact.audioTracks > 0, !report.chapters.isEmpty, report.chapterStarts.count == report.chapters.count else {
            throw PlatformError.invalid("The coaching video job is no longer running.")
        }
        job.state = .completed; job.progress = 1; job.completedAt = Date(); job.reelTitle = report.title
        try transaction {
            try write("INSERT INTO coaching_videos(job_id,review_id,json) VALUES(?,?,?)", [report.jobID.uuidString, report.reviewID.uuidString, try json(report)])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
        }
    }

    public func visibleReel(_ jobID: UUID) throws -> ReelReport? {
        guard let job = try job(jobID), job.reelRemovedAt == nil else { return nil }
        return try reel(jobID)
    }

    public func removeReel(_ id: UUID, action: HighlightRemovalAction = .delete) throws {
        guard var job = try job(id), job.type == .highlightReel, job.state == .completed else {
            throw PlatformError.missing("The finished highlight is unavailable.")
        }
        guard job.reelRemovedAt == nil else { return }
        guard let recordingID = job.recordingID else { throw PlatformError.missing("Recording not found.") }
        job.reelRemovedAt = Date()
        try transaction {
            switch action {
            case .delete:
                break
            case .skip:
                guard let source = try recording(recordingID) else { throw PlatformError.missing("Recording not found.") }
                _ = try writeHighlightProcessing(source, skipped: true)
            case .reprocess:
                guard let source = try recording(recordingID), source.state == .ready, let metadata = source.metadata,
                      let report = try reel(id), report.sourceFingerprint == source.fingerprint else {
                    throw PlatformError.invalid("The saved scan no longer matches this recording.")
                }
                guard try activeReel(for: recordingID) == nil else {
                    throw PlatformError.invalid("A highlight job is already queued or running for this recording.")
                }
                _ = try writeHighlightProcessing(source, skipped: false)
                _ = try insertReel(for: recordingID, range: job.scanRange?.validated(for: metadata.duration),
                                   analysisSourceID: id, selection: highlightSelection())
            }
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
        }
    }

    public func setHighlightProcessing(_ id: UUID, skipped: Bool) throws -> Recording {
        guard var source = try recording(id) else { throw PlatformError.missing("Recording not found.") }
        guard source.game == "the-finals" else { throw PlatformError.invalid("This recording does not support highlight processing.") }
        guard !skipped || source.state == .ready else { throw PlatformError.invalid("Wait for the recording to finish importing.") }
        try transaction { source = try writeHighlightProcessing(source, skipped: skipped) }
        return source
    }

    private func writeHighlightProcessing(_ source: Recording, skipped: Bool) throws -> Recording {
        guard (source.highlightProcessingSkipped == true) != skipped else { return source }
        if skipped, var active = try activeReel(for: source.id) {
            guard active.state == .queued else {
                throw PlatformError.invalid("Cancel or finish the running highlight job before skipping this recording.")
            }
            active.state = .cancelled
            active.completedAt = Date()
            active.error = "Highlight processing was skipped for this recording."
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(active), active.id.uuidString])
        }
        var updated = source
        updated.highlightProcessingSkipped = skipped ? true : nil
        try write("UPDATE recordings SET json=? WHERE id=?", [try json(updated), updated.id.uuidString])
        return updated
    }

    public func backfillReelCounts() throws {
        let jobs = try query("""
            SELECT jobs.json FROM jobs JOIN reels ON reels.job_id=jobs.id
            WHERE json_extract(jobs.json, '$.reelOutcome')='exported'
            AND (json_extract(jobs.json, '$.highlightCounts') IS NULL OR json_extract(jobs.json, '$.reelTitle') IS NULL)
            """)
        guard !jobs.isEmpty else { return }
        try transaction {
            for data in jobs {
                var job = try decoder.decode(PersistentJob.self, from: data)
                guard var report = try reel(job.id), report.artifact != nil else { continue }
                if job.highlightCounts == nil {
                    job.highlightCounts = HighlightCounts(cues: report.cues, segments: report.segments)
                }
                if report.identity == nil, let recording = try recording(report.recordingID) {
                    report.identity = ReelIdentity(recording: recording, cues: report.cues, segments: report.segments)
                    try write("UPDATE reels SET json=? WHERE job_id=?", [try json(report), job.id.uuidString])
                }
                job.reelTitle = report.identity?.title
                try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            }
        }
    }

    public func backfillRecordingModes() throws {
        for var recording in try recordings() where recording.game == "the-finals" {
            var changed = false
            let linked = try recordingMatch(recording.id)?.mode?.trimmingCharacters(in: .whitespacesAndNewlines)
            let mode = linked?.isEmpty == false ? linked : nil
            if recording.linkedGameMode != mode {
                recording.linkedGameMode = mode
                changed = true
            }
            if recording.detectedGameMode == nil {
                let data = try query("""
                    SELECT json_extract(reels.json, '$.cues') FROM reels JOIN jobs ON jobs.id=reels.job_id
                    WHERE jobs.recording_id=? AND EXISTS (
                        SELECT 1 FROM json_each(reels.json, '$.cues')
                        WHERE json_extract(value, '$.kind') IN ('cashoutComplete','cashoutSteal','stealStopped')
                    ) ORDER BY jobs.rowid DESC
                    """, [recording.id.uuidString])
                for cues in data {
                    if let inferred = try HUDCue.inferredFinalsMode(from: decoder.decode([HUDCue].self, from: cues)) {
                        recording.detectedGameMode = inferred
                        changed = true
                        break
                    }
                }
            }
            if recording.detectedEliminations == nil, let report = try latestRecordingAnalysis(recording, fullOnly: true) {
                recording.detectedEliminations = HUDCue.detectedPlayerEliminations(in: report.cues)
                changed = true
            }
            if changed { try save(recording) }
        }
    }

    public func hudProfiles() throws -> [HUDProfile] {
        try query("SELECT json FROM hud_profiles ORDER BY id").map { try decoder.decode(HUDProfile.self, from: $0) }
    }

    public func saveHUDProfile(_ profile: HUDProfile) throws {
        try profile.validateDraft()
        try write("INSERT INTO hud_profiles(id,json) VALUES(?,?) ON CONFLICT(id) DO UPDATE SET json=excluded.json",
                  [profile.id, try json(profile)])
    }

    public func recordingMatch(_ id: UUID) throws -> MatchSnapshot? {
        try query("SELECT json FROM recording_matches WHERE recording_id=?", [id.uuidString]).first.map {
            try decoder.decode(MatchSnapshot.self, from: $0)
        }
    }

    public func saveFinalsHistory(_ matches: [MatchSnapshot]) throws {
        try transaction {
            for match in matches where match.source == .finalsID {
                guard let id = match.providerMatchID, let start = match.startedAt, let end = match.endedAt else { continue }
                let checked = try match.validated()
                try write("""
                    INSERT INTO finals_match_history(player,match_id,started,ended,json)
                    VALUES(?,?,CAST(? AS REAL),CAST(? AS REAL),?)
                    ON CONFLICT(player,match_id) DO UPDATE SET started=excluded.started,ended=excluded.ended,json=excluded.json
                    """, [checked.embarkID.lowercased(), id, String(start.timeIntervalSince1970),
                          String(end.timeIntervalSince1970), try json(checked)])
            }
        }
    }

    public func finalsHistory(in window: DateInterval) throws -> [MatchSnapshot] {
        let rows = try query("""
            SELECT json FROM finals_match_history WHERE started < CAST(? AS REAL) AND ended > CAST(? AS REAL)
            ORDER BY started DESC, player, match_id LIMIT 512
            """, [String(window.end.timeIntervalSince1970), String(window.start.timeIntervalSince1970)])
        let saved = try rows.map { try decoder.decode(MatchSnapshot.self, from: $0) }
        let linked = try query("SELECT json FROM recording_matches WHERE json_extract(json,'$.source')='finalsID'")
            .map { try decoder.decode(MatchSnapshot.self, from: $0) }.filter { row in
                row.startedAt.map { $0 < window.end } == true && row.endedAt.map { $0 > window.start } == true
            }
        var seen = Set<String>()
        return (saved + linked).filter { row in
            guard let id = row.providerMatchID else { return false }
            return seen.insert(row.embarkID.lowercased() + "/" + id).inserted
        }
    }

    public func gameRecordings(in window: DateInterval) throws -> [Recording] {
        try recordings().filter { recording in
            let clock = RecordingMatchClock(recording: recording)
            return recording.game == "the-finals" && recording.state == .ready && clock.duration > 0 && clock.duration.isFinite &&
                clock.timestamp.addingTimeInterval(-clock.duration) < window.end &&
                clock.timestamp.addingTimeInterval(clock.duration) > window.start
        }
    }

    public func recordingPlayScopeRound(_ id: UUID) throws -> PlayScopeRound? {
        try query("SELECT json FROM recording_playscope_rounds WHERE recording_id=?", [id.uuidString]).first.map {
            try decoder.decode(PlayScopeRound.self, from: $0)
        }
    }

    public func linkPlayScopeRound(_ round: PlayScopeRound, to id: UUID, dashboard: URL) throws -> PlayScopeRound {
        guard try playScopeSettings().dashboardURL == dashboard else {
            throw PlatformError.invalid("The PlayScope address changed. Look up the recording again.")
        }
        try write("""
            INSERT INTO recording_playscope_rounds(recording_id,json) VALUES(?,?)
            ON CONFLICT(recording_id) DO UPDATE SET json=excluded.json
            """, [id.uuidString, try json(round)])
        return round
    }

    public func unlinkPlayScopeRound(from id: UUID) throws {
        try write("DELETE FROM recording_playscope_rounds WHERE recording_id=?", [id.uuidString])
    }

    public func linkFinalsMatch(_ match: MatchSnapshot, via round: PlayScopeRound, to id: UUID) throws -> MatchSnapshot {
        guard try recordingPlayScopeRound(id) == round, round.identifies(match) else {
            throw PlatformError.invalid("The linked PlayScope round changed. Review it and try again.")
        }
        if let existing = try recordingMatch(id), !round.identifies(existing) {
            throw PlatformError.invalid("Unlink the existing match before linking finals.id stats for this round.")
        }
        return try linkMatch(match, to: id)
    }

    public func linkMatch(_ match: MatchSnapshot, to id: UUID) throws -> MatchSnapshot {
        let validated = try match.validated()
        guard var recording = try recording(id) else { throw PlatformError.missing("Recording unavailable.") }
        let mode = validated.mode?.trimmingCharacters(in: .whitespacesAndNewlines)
        recording.linkedGameMode = mode?.isEmpty == false ? mode : nil
        try transaction {
            try write("""
                INSERT INTO recording_matches(recording_id,json) VALUES(?,?)
                ON CONFLICT(recording_id) DO UPDATE SET json=excluded.json
                """, [id.uuidString, try json(validated)])
            try write("UPDATE recordings SET json=? WHERE id=?", [try json(recording), id.uuidString])
        }
        return validated
    }

    public func unlinkMatch(from id: UUID) throws {
        guard var recording = try recording(id) else { throw PlatformError.missing("Recording unavailable.") }
        recording.linkedGameMode = nil
        try transaction {
            try write("DELETE FROM recording_matches WHERE recording_id=?", [id.uuidString])
            try write("UPDATE recordings SET json=? WHERE id=?", [try json(recording), id.uuidString])
        }
    }

    public func setRecordingTitle(_ id: UUID, title: String) throws -> Recording {
        guard var recording = try recording(id) else { throw PlatformError.missing("Recording unavailable.") }
        guard recording.state == .ready else { throw PlatformError.invalid("Wait for the recording to finish importing.") }
        let clean = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !clean.isEmpty, clean.utf8.count <= 300,
              !clean.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw PlatformError.invalid("Enter a recording name of up to 300 bytes.")
        }
        recording.title = clean
        recording.usesCustomTitle = true
        try save(recording)
        return recording
    }

    public func updateRankedPlayer(_ id: UUID, snapshot: RankedPlayerSnapshot?, removingName: String? = nil) throws -> Recording {
        guard var recording = try recording(id) else { throw PlatformError.missing("Recording unavailable.") }
        guard recording.state == .ready, recording.game == "the-finals" else {
            throw PlatformError.invalid("Ranked overlays require a ready THE FINALS recording.")
        }
        var snapshots = recording.rankedPlayers ?? []
        if var replacement = try snapshot?.validated() {
            replacement.capturedAt = Date()
            if let index = snapshots.firstIndex(where: { $0.nameKey == replacement.nameKey }) {
                snapshots[index] = replacement
            } else {
                guard snapshots.count < 32 else {
                    throw PlatformError.invalid("A recording can have up to 32 ranked player snapshots.")
                }
                snapshots.append(replacement)
            }
        } else if let removingName {
            let key = removingName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            snapshots.removeAll { $0.nameKey == key }
        }
        recording.rankedPlayers = snapshots.isEmpty ? nil : snapshots
        try save(recording)
        return recording
    }

    private func sessionRecordings(in window: DateInterval, dateBasis: MontageDateBasis) throws -> [Recording] {
        try recordings().filter { recording in
            let date = dateBasis == .recorded ? recording.recordedAt : recording.importedAt
            return recording.game == "the-finals" && date >= window.start && date < window.end
        }
    }

    public func recordingsForRecheck(on day: RecordingRecheckDay) throws -> [Recording] {
        try sessionRecordings(in: day.window(), dateBasis: .recorded)
    }

    public func sessionProcessingPending(in window: DateInterval, dateBasis: MontageDateBasis) throws -> Bool {
        let recordings = try sessionRecordings(in: window, dateBasis: dateBasis)
        if recordings.contains(where: { [.queued, .processing].contains($0.state) }) { return true }
        guard !recordings.isEmpty else { return false }
        let ids = Set(recordings.map(\.id))
        return try jobs().contains {
            $0.type == .highlightReel && [.queued, .running].contains($0.state) && $0.recordingID.map(ids.contains) == true
        }
    }

    public func montageSources(in window: DateInterval, dateBasis: MontageDateBasis, publishedOnly: Bool = false,
                               considerOverlap: Bool = false) throws -> [MontageSource] {
        let recordings = try considerOverlap && dateBasis == .recorded ? gameRecordings(in: window) : sessionRecordings(in: window, dateBasis: dateBasis)
        return try recordings.compactMap { recording in
            guard recording.state == .ready else { return nil }
            // Prefer a whole-recording analysis. A manual partial scan must not replace it.
            let rows = try query("""
                SELECT reels.json FROM reels JOIN jobs ON reels.job_id=jobs.id
                WHERE jobs.recording_id=? AND json_extract(jobs.json,'$.reelRemovedAt') IS NULL
                  AND json_extract(reels.json,'$.sourceFingerprint')=?
                  AND json_array_length(json_extract(reels.json,'$.segments')) > 0
                  AND (? = '0' OR (json_extract(jobs.json,'$.state')='completed'
                    AND EXISTS (SELECT 1 FROM clip_exports WHERE clip_exports.job_id=jobs.id)))
                ORDER BY json_extract(jobs.json,'$.scanRange') IS NULL DESC, jobs.rowid DESC LIMIT 1
                """, [recording.id.uuidString, recording.fingerprint, publishedOnly ? "1" : "0"])
            guard let data = rows.first else { return nil }
            return MontageSource(recording: recording, report: try decoder.decode(ReelReport.self, from: data))
        }
    }

    public func montageAngleSources(in window: DateInterval, dateBasis: MontageDateBasis) throws -> [MontageSource] {
        let recordings = try dateBasis == .recorded ? gameRecordings(in: window) : sessionRecordings(in: window, dateBasis: dateBasis)
        return try recordings.prefix(64).compactMap { recording in
            guard recording.state == .ready, let report = try latestRecordingAnalysis(recording) else { return nil }
            return MontageSource(recording: recording, report: report)
        }
    }

    public func enqueueMontage(_ plan: DailyMontagePlan, rebuilding: Bool = false) throws -> PersistentJob {
        try enqueueMontage(plan, schedule: nil, rebuilding: rebuilding)
    }

    public func discordSessionDelivery(day: String, webhookID: String, requestedManually: Bool = false,
                                       cadence: ReelCadence = .daily) throws -> DiscordDelivery? {
        guard var delivery = try discordDelivery(cadence.deliveryID(day: day)) else { return nil }
        if requestedManually, delivery.webhookID == webhookID, delivery.state == .queued, delivery.requestedManually != true {
            delivery.requestedManually = true
            try updateDiscordDelivery(delivery)
        }
        return delivery
    }

    public func scheduleDiscordMontage(_ plan: DailyMontagePlan, day: String, webhookID: String, now: Date,
                                       requestedManually: Bool = false, cadence: ReelCadence = .daily) throws -> DiscordDelivery {
        if let existing = try discordSessionDelivery(day: day, webhookID: webhookID, requestedManually: requestedManually,
                                                     cadence: cadence) {
            return existing
        }
        _ = try enqueueMontage(plan, schedule: (day, webhookID, now, requestedManually, cadence))
        guard let delivery = try discordDelivery(cadence.deliveryID(day: day)) else {
            throw PlatformError.database("Discord delivery was not saved.")
        }
        return delivery
    }

    private func enqueueMontage(_ plan: DailyMontagePlan,
                                schedule: (day: String, webhook: String, now: Date, manual: Bool, cadence: ReelCadence)?,
                                rebuilding: Bool = false) throws -> PersistentJob {
        guard !plan.clips.isEmpty else { throw PlatformError.invalid("No analyzed clips are available on that day.") }
        let active = try query("""
            SELECT json FROM jobs WHERE json_extract(json,'$.type')='dailyMontage'
            AND json_extract(json,'$.state') IN ('queued','running') ORDER BY rowid DESC
            """).map { try decoder.decode(PersistentJob.self, from: $0) }
        func insertDelivery(for job: PersistentJob) throws {
            if let schedule {
                try insertDiscordDelivery(DiscordDelivery(reelID: job.id, day: schedule.day, webhookID: schedule.webhook,
                    scheduled: true, now: schedule.now, kind: .daily, title: plan.request.title,
                    requestedManually: schedule.manual ? true : nil, cadence: schedule.cadence))
            }
        }
        if let current = try active.first(where: {
            guard $0.montageRequest == plan.request, ($0.montageRebuild == true) == rebuilding else { return false }
            if schedule == nil && !rebuilding { return true }
            return try montagePlan($0.id) == plan
        }) {
            if schedule != nil { try transaction { try insertDelivery(for: current) } }
            return current
        }
        var job = PersistentJob(recordingID: nil, priority: -1, type: .dailyMontage)
        job.montageRequest = plan.request
        job.montageRebuild = rebuilding ? true : nil
        try transaction {
            try insertJob(job)
            try write("INSERT INTO montages(job_id,plan) VALUES(?,?)", [job.id.uuidString, try json(plan)])
            try insertDelivery(for: job)
        }
        return job
    }

    public func discordDelivery(_ id: String) throws -> DiscordDelivery? {
        try query("SELECT json FROM discord_deliveries WHERE id=?", [id]).first.map {
            try decoder.decode(DiscordDelivery.self, from: $0)
        }
    }

    public func discordDeliveries(pending: Bool = false) throws -> [DiscordDelivery] {
        let sql = pending
            ? "SELECT json FROM discord_deliveries WHERE json_extract(json,'$.state')='queued' ORDER BY rowid"
            : "SELECT json FROM discord_deliveries ORDER BY rowid DESC LIMIT 25"
        return try query(sql).map { try decoder.decode(DiscordDelivery.self, from: $0) }
    }

    public func discordDeliveries(for reelID: UUID) throws -> [DiscordDelivery] {
        try query("SELECT json FROM discord_deliveries WHERE reel_id=? ORDER BY rowid DESC LIMIT 25",
                  [reelID.uuidString]).map { try decoder.decode(DiscordDelivery.self, from: $0) }
    }

    public func latestDiscordPost() throws -> DiscordDelivery? {
        try query("""
            SELECT json FROM discord_deliveries WHERE json_extract(json,'$.state')='posted'
            AND json_extract(json,'$.messageID') IS NOT NULL
            ORDER BY json_extract(json,'$.postedAt') DESC, rowid DESC LIMIT 1
            """).first.map { try decoder.decode(DiscordDelivery.self, from: $0) }
    }

    public func recentDiscordPosts(webhookID: String, since: Date) throws -> [DiscordDelivery] {
        let start = ISO8601DateFormatter().string(from: since)
        return try query("""
            SELECT json FROM discord_deliveries WHERE json_extract(json,'$.state')='posted'
            AND json_extract(json,'$.webhookID')=? AND json_extract(json,'$.postedAt')>=?
            AND json_extract(json,'$.messageID') IS NOT NULL
            ORDER BY json_extract(json,'$.postedAt') DESC, rowid DESC LIMIT 40
            """, [webhookID, start]).map { try decoder.decode(DiscordDelivery.self, from: $0) }
    }

    public func swiftBotInbox(scope: String) throws -> SwiftBotReplySnapshot? {
        try query("SELECT json FROM swiftbot_inbox WHERE id=1 AND scope=?", [scope]).first.map {
            try decoder.decode(SwiftBotReplySnapshot.self, from: $0)
        }
    }

    public func recordSwiftBotScan(scope: String, currentPostIDs: Set<String>, scannedPostIDs: Set<String>,
                                   oldestSeenID: UInt64?, unreadable: Bool, replies: [SwiftBotReply], now: Date) throws {
        let existing = try swiftBotInbox(scope: scope)?.replies ?? []
        let retained = existing.filter { reply in
            guard currentPostIDs.contains(reply.postID) else { return false }
            guard scannedPostIDs.contains(reply.postID), !unreadable else { return true }
            return oldestSeenID.map { floor in UInt64(reply.id).map { $0 < floor } ?? false } ?? false
        }
        var combined: [String: SwiftBotReply] = [:]
        for reply in retained + replies { combined[reply.id] = reply }
        let latest = combined.values.sorted { (UInt64($0.id) ?? 0) > (UInt64($1.id) ?? 0) }.prefix(60)
        let snapshot = SwiftBotReplySnapshot(checkedAt: now, unreadableReplies: unreadable, replies: Array(latest))
        try write("INSERT INTO swiftbot_inbox VALUES (1,?,?) ON CONFLICT(id) DO UPDATE SET scope=excluded.scope, json=excluded.json",
                  [scope, try json(snapshot)])
    }

    public func enqueueDiscordDelivery(_ delivery: DiscordDelivery) throws -> DiscordDelivery {
        let existing = try query("""
            SELECT json FROM discord_deliveries WHERE reel_id=? AND json_extract(json,'$.webhookID')=? ORDER BY rowid
            """, [delivery.reelID.uuidString, delivery.webhookID]).first.map { try decoder.decode(DiscordDelivery.self, from: $0) }
        if let existing { return existing }
        try transaction { try insertDiscordDelivery(delivery) }
        return delivery
    }

    private func insertDiscordDelivery(_ delivery: DiscordDelivery) throws {
        try write("INSERT INTO discord_deliveries VALUES (?,?,?)",
                  [delivery.id, delivery.reelID.uuidString, try json(delivery)])
    }

    public func updateDiscordDelivery(_ delivery: DiscordDelivery) throws {
        try transaction {
            try write("UPDATE discord_deliveries SET json=? WHERE id=?", [try json(delivery), delivery.id])
            if let detail = delivery.detail {
                let level: DiagnosticEntry.Level = [.failed, .uncertain].contains(delivery.state) ? .error : .warning
                try appendDiagnostic(.init(area: .publishing, level: level, reference: delivery.id, message: detail))
            }
        }
    }

    public func recoverDiscordDeliveries() throws {
        for row in try query("SELECT json FROM discord_deliveries WHERE json_extract(json,'$.state')='sending'") {
            var delivery = try decoder.decode(DiscordDelivery.self, from: row)
            delivery.state = .uncertain
            delivery.detail = "The app stopped during delivery. Check the Discord channel for the post."
            try updateDiscordDelivery(delivery)
        }
    }

    public func montagePlan(_ id: UUID) throws -> DailyMontagePlan? {
        try query("SELECT plan FROM montages WHERE job_id=?", [id.uuidString]).first.map {
            try decoder.decode(DailyMontagePlan.self, from: $0)
        }
    }

    public func removeMontage(_ id: UUID) throws {
        guard var job = try job(id), job.type == .dailyMontage, job.state == .completed, job.reelRemovedAt == nil else {
            throw PlatformError.missing("The finished reel is unavailable.")
        }
        job.reelRemovedAt = Date()
        try transaction {
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), id.uuidString])
            try write("DELETE FROM clip_exports WHERE job_id=?", [id.uuidString])
        }
        changeContinuation.yield(())
    }

    public func montage(_ id: UUID) throws -> MontageReport? {
        guard try job(id)?.reelRemovedAt == nil else { return nil }
        return try query("SELECT report FROM montages WHERE job_id=? AND report IS NOT NULL", [id.uuidString]).first.map {
            try decoder.decode(MontageReport.self, from: $0)
        }
    }

    public func prepareMontagePlan(_ plan: DailyMontagePlan, jobID: UUID) throws -> DailyMontagePlan {
        try Task.checkCancellation()
        guard let job = try job(jobID), job.type == .dailyMontage, job.state == .running,
              let original = try montagePlan(jobID), original.request == plan.request, original.contextPrepared != true,
              try renderCheckpoint(jobID) == nil else {
            throw PlatformError.invalid("The daily reel plan can no longer be updated.")
        }
        let data = try encoder.encode(plan)
        // The renderer and completion check must use the same stored date precision.
        let saved = try decoder.decode(DailyMontagePlan.self, from: data)
        try write("UPDATE montages SET plan=? WHERE job_id=?", [String(decoding: data, as: UTF8.self), jobID.uuidString])
        return saved
    }

    public func completeMontage(_ report: MontageReport) throws {
        try Task.checkCancellation()
        guard var job = try job(report.jobID), job.type == .dailyMontage, job.state == .running,
              try montagePlan(job.id) == report.plan else {
            throw PlatformError.invalid("The daily reel job is no longer running.")
        }
        job.state = .completed
        job.progress = 1
        job.reelProgress = nil
        job.renderReady = nil
        job.completedAt = Date()
        try transaction {
            try write("UPDATE montages SET report=? WHERE job_id=?", [try json(report), job.id.uuidString])
            try write("DELETE FROM reel_render_checkpoints WHERE job_id=?", [job.id.uuidString])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
        }
    }

    public func clipExportSettings() throws -> ClipExportSettings {
        try query("SELECT json FROM clip_export_settings WHERE id=1").first.map {
            try decoder.decode(ClipExportSettings.self, from: $0)
        } ?? ClipExportSettings()
    }

    @discardableResult
    public func saveClipExportSettings(_ input: ClipExportSettings) throws -> ClipExportSettings {
        let existing = try clipExportSettings()
        let settings = ClipExportSettings(destination: input.destination, customPath: input.customPath,
                                          presentation: input.presentation ?? existing.presentation,
                                          frameStyle: input.frameStyle ?? existing.frameStyle)
        try write("INSERT OR REPLACE INTO clip_export_settings(id,json) VALUES(1,?)", [try json(settings)])
        changeContinuation.yield(())
        return settings
    }

    public func publishedClip(_ id: UUID) throws -> PublishedClip? {
        try query("SELECT json FROM clip_exports WHERE job_id=?", [id.uuidString]).first.map {
            try decoder.decode(PublishedClip.self, from: $0)
        }
    }

    public func registerClip(_ clip: PublishedClip, jobID: UUID) throws {
        guard let job = try job(jobID), job.state == .running, job.type != .mediaImport else {
            throw PlatformError.invalid("The export job is no longer running.")
        }
        try write("INSERT OR REPLACE INTO clip_exports(job_id,fingerprint,json) VALUES(?,?,?)",
                  [jobID.uuidString, clip.fingerprint, try json(clip)])
    }

    public func refreshClipModified(_ id: UUID, verified original: PublishedClip, modified: Double) throws {
        guard let current = try publishedClip(id), current.directory == original.directory,
              current.filename == original.filename, current.fingerprint == original.fingerprint,
              current.artifact.fileSize == original.artifact.fileSize,
              current.modified == original.modified || current.modified == modified else {
            throw PlatformError.missing("The saved reel changed while being verified.")
        }
        guard current.modified != modified else { return }
        let verified = PublishedClip(directory: current.directory, filename: current.filename,
                                     fingerprint: current.fingerprint, modified: modified, artifact: current.artifact)
        try write("UPDATE clip_exports SET json=? WHERE job_id=?", [try json(verified), id.uuidString])
    }

    public func renderCheckpoint(_ id: UUID) throws -> ReelRenderCheckpoint? {
        try query("SELECT json FROM reel_render_checkpoints WHERE job_id=?", [id.uuidString]).first.map {
            try decoder.decode(ReelRenderCheckpoint.self, from: $0)
        }
    }

    public func saveRenderCheckpoint(_ checkpoint: ReelRenderCheckpoint, jobID: UUID) throws {
        guard var job = try job(jobID), job.state == .running, job.type != .mediaImport else {
            throw PlatformError.invalid("The export job is no longer running.")
        }
        job.renderReady = true
        try transaction {
            try write("INSERT INTO reel_render_checkpoints(job_id,json) VALUES(?,?)", [jobID.uuidString, try json(checkpoint)])
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), jobID.uuidString])
        }
    }
    public func observe(path: String, size: Int64, modified: Double, now: Double, stability: Double) throws -> Bool {
        // Compare native SQLite numeric values. json_object() rounds doubles and cannot
        // safely round-trip nanosecond file mtimes for exact stability comparisons.
        let rows = try query("SELECT CAST(stable_since AS TEXT) FROM observations WHERE path=? AND size=? AND modified=?", [path, String(size), String(modified)])
        if let data = rows.first, let since = Double(String(decoding: data, as: UTF8.self)) {
            return size > 0 && now - since >= stability && now - modified >= stability
        }
        try write("INSERT OR REPLACE INTO observations VALUES(?,?,?,?)", [path, String(size), String(modified), String(now)])
        return false
    }
    public func knownUnchanged(path: String, size: Int64, modified: Double) throws -> Bool {
        !(try query("SELECT fingerprint FROM discovery_results WHERE path=? AND size=? AND modified=?", [path, String(size), String(modified)])).isEmpty
    }
    public func markDiscovered(path: String, size: Int64, modified: Double, fingerprint: String) throws {
        try write("INSERT OR REPLACE INTO discovery_results VALUES(?,?,?,?)", [path, String(size), String(modified), fingerprint])
    }
    public func claimNext() throws -> PersistentJob? {
        guard let data = try query("SELECT json FROM jobs WHERE json_extract(json, '$.state')='queued' ORDER BY CAST(json_extract(json, '$.priority') AS INTEGER) DESC, json_extract(json, '$.createdAt') ASC, rowid ASC LIMIT 1").first else { return nil }
        var job = try decoder.decode(PersistentJob.self, from: data)
        job.state = .running; job.startedAt = Date(); job.error = nil; job.reelProgress = nil; job.progressUpdatedAt = nil
        try save(job)
        return job
    }
    public func recover() throws {
        for var job in try jobs() where job.state == .running {
            if job.type == .coachingExternal {
                job.state = .failed; job.completedAt = Date()
                job.error = "External coaching was interrupted. Request a new estimate before spending usage again."
            } else { job.state = .queued; job.progress = 0; job.startedAt = nil }
            try save(job)
        }
        for var recording in try recordings() where recording.state == .processing { recording.state = .queued; try save(recording) }
    }
    public func retry(_ id: UUID) throws {
        guard var job = try job(id), [.failed, .cancelled].contains(job.state) else { throw PlatformError.invalid("Only failed or cancelled jobs can be retried") }
        guard job.type != .coachingExternal else { throw PlatformError.invalid("Request a new estimate before retrying external coaching.") }
        if job.type == .highlightReel, let recordingID = job.recordingID {
            guard try recording(recordingID)?.highlightProcessingSkipped != true else {
                throw PlatformError.invalid("Resume highlight processing for this recording before retrying.")
            }
            guard try activeReel(for: recordingID) == nil else {
                throw PlatformError.invalid("A highlight job is already queued for this recording.")
            }
        }
        if job.type == .coachingReview, let recordingID = job.recordingID {
            guard try !jobs().contains(where: {
                $0.type == .coachingReview && $0.recordingID == recordingID && ($0.state == .queued || $0.state == .running)
            }) else { throw PlatformError.invalid("A coaching review is already queued for this recording.") }
        }
        job.state = .queued; job.progress = 0; job.error = nil; job.completedAt = nil; job.startedAt = nil; job.retryCount += 1
        try transaction {
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            try appendDiagnostic(.init(area: .processing, level: .info, reference: job.id.uuidString,
                                       message: "Retry \(job.retryCount) queued for \(job.type.rawValue)."))
            if job.type == .mediaImport, let recordingID = job.recordingID, var r = try recording(recordingID) {
                r.state = .queued; r.error = nil
                try write("UPDATE recordings SET json=? WHERE id=?", [try json(r), r.id.uuidString])
            }
        }
    }

    public func cancelQueuedJob(_ id: UUID) throws {
        guard var job = try job(id), job.state == .queued else { throw PlatformError.invalid("Job is not cancellable") }
        job.state = .cancelled
        job.completedAt = Date()
        try transaction {
            try write("UPDATE jobs SET json=? WHERE id=?", [try json(job), job.id.uuidString])
            if job.type == .mediaImport, let recordingID = job.recordingID, var recording = try recording(recordingID) {
                recording.state = .failed
                recording.error = "Import cancelled. Retry to resume."
                try write("UPDATE recordings SET json=? WHERE id=?", [try json(recording), recording.id.uuidString])
            }
        }
    }
    public func setFavorite(_ id: UUID, value: Bool) throws -> Recording {
        guard var recording = try recording(id) else { throw PlatformError.missing("Recording not found") }; recording.favorite = value; try save(recording); return recording
    }
}
