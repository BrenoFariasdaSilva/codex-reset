import Foundation
import SQLite3

/// SQLite 的 SQLITE_TRANSIENT 是 C 宏，Swift 里需手动定义
private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// 从本地 sqlite 定位「因用量用光而暂停」的对话
struct PausedThread {
    let threadId: String
    let title: String
    let cwd: String
    /// 错误消息里的恢复提示原文，如 "try again at 1:17 PM"
    let recoveryHint: String?
    /// 该失败轮次时间（Unix 秒）
    let failedAt: Int
    var failedTurnId: String? = nil
    var hasRecoveryMetadata = false
}

final class SQLiteReader {
    let codexHome: String

    init(codexHome: String) {
        self.codexHome = codexHome
    }

    private var threadHistoryPath: String { codexHome + "/thread_history_1.sqlite" }
    private var stateDbPath: String { codexHome + "/state_5.sqlite" }

    /// Only the latest rollout turn may establish an unresolved interruption.
    /// Turn identifiers are opaque; rollout order, not lexical UUID order, is authoritative.
    func interruptionSnapshot(command: String = "") -> [PausedThread]? {
        guard let rows = queryRows(path: threadHistoryPath, sql: """
            SELECT t.thread_id, t.turn_id, t.error_json, t.started_at
            FROM thread_turns t
            WHERE t.status = 'failed' AND typeof(t.rollout_ordinal) = 'integer'
              AND t.rollout_ordinal >= 0 AND NOT EXISTS (
                SELECT 1 FROM thread_turns newer WHERE newer.thread_id = t.thread_id
                AND newer.rowid != t.rowid
                AND (typeof(newer.rollout_ordinal) != 'integer' OR newer.rollout_ordinal >= t.rollout_ordinal)
              )
            ORDER BY t.started_at DESC
            """) else { return nil }
        let failures = rows.compactMap { row -> (id: String, turn: String, error: String, time: Int)? in
            guard let id = row[0] as? String, !id.isEmpty,
                  let turn = row[1] as? String, !turn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let time = row[3] as? Int, time > 0,
                  let error = row[2] as? String,
                  let json = try? JSONSerialization.jsonObject(with: Data(error.utf8)) as? [String: Any],
                  json["codexErrorInfo"] as? String == "usageLimitExceeded" else { return nil }
            return (id, turn, error, time)
        }
        guard let metadata = threadMetadata(ids: failures.map { $0.id }, limit: failures.count, command: command) else { return nil }
        let byID = Dictionary(grouping: metadata, by: \.threadId)
        return failures.compactMap { failure in
            guard let matches = byID[failure.id], matches.count == 1, let state = matches.first else { return nil }
            return PausedThread(threadId: failure.id, title: state.title, cwd: state.cwd,
                                recoveryHint: Self.extractRecoveryHint(from: failure.error),
                                failedAt: failure.time, failedTurnId: failure.turn,
                                hasRecoveryMetadata: state.hasRecoveryMetadata)
        }
    }

    /// Missing ownership/schema information is not permission to resume.
    func recoveryCandidate(threadId: String, accountId: String, userId: String, context: String, manual: Bool = false) -> RecoveryCandidate? {
        guard let state = queryRow(path: stateDbPath, sql: """
            SELECT cwd, archived, source, model_provider, creator_account_id, attached_thread_parent_id, creator_user_id
            FROM threads WHERE id = ?
            """, args: [threadId]),
              let cwd = state[0] as? String, !cwd.isEmpty, state[1] as? Int == 0,
              let source = state[2] as? String, !source.contains("subagent"),
              state[3] as? String == "openai", state[4] as? String == accountId, state[5] == nil, state[6] as? String == userId,
              let turn = queryRow(path: threadHistoryPath, sql: """
                SELECT turn_id, status, error_json FROM thread_turns WHERE thread_id = ?
                ORDER BY rollout_ordinal DESC LIMIT 1
                """, args: [threadId]), let turnId = turn[0] as? String,
              let status = turn[1] as? String else { return nil }
        let error = (turn[2] as? String)?.data(using: .utf8)
        let json = error.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let interrupted = status == "failed" && json?["codexErrorInfo"] as? String == "usageLimitExceeded"
        guard interrupted || (manual && ["completed", "failed", "interrupted"].contains(status)) else { return nil }
        return RecoveryCandidate(episode: RecoveryEpisode(context: context, threadId: threadId, failedTurnId: turnId), cwd: cwd)
    }

    /// Resolve both lists from a fresh snapshot per refresh. Never cache by thread
    /// timestamp: a rename need not change the last conversation activity.
    private func threadMetadata(ids: [String]? = nil, limit: Int, command: String) -> [PausedThread]? {
        if ids?.isEmpty == true { return [] }
        guard let schema = queryRows(path: stateDbPath, sql: "PRAGMA table_info(threads)") else { return nil }
        let columns = Set(schema.compactMap { $0[1] as? String })
        guard columns.isSuperset(of: ["id", "cwd", "source", "archived"]) else { return nil }
        let name = columns.contains("name") ? "name" : "NULL"
        let title = columns.contains("title") ? "title" : "NULL"
        let updated = columns.contains("updated_at") ? "updated_at" : "NULL"
        let order = columns.contains("updated_at_ms") ? "updated_at_ms" : updated
        let filter = ids.map { "AND id IN (\(placeholders($0)))" } ?? ""
        let ownership = ["model_provider", "creator_account_id", "creator_user_id", "attached_thread_parent_id"]
        let recovery = columns.isSuperset(of: ownership) ? """
            model_provider = 'openai' AND length(trim(creator_account_id)) > 0
            AND length(trim(creator_user_id)) > 0 AND attached_thread_parent_id IS NULL
            AND source IN ('cli', 'vscode', '{"custom":"atlas"}', '{"custom":"chatgpt"}')
            """ : "0"
        guard let rows = queryRows(path: stateDbPath, sql: """
            SELECT id, \(name), \(title), cwd, \(updated), source, \(recovery) FROM threads
            WHERE archived = 0 AND source NOT LIKE '{"subagent"%' \(filter)
            ORDER BY \(order) DESC LIMIT ?
            """, args: (ids ?? []).map { $0 as Any } + [limit]) else { return nil }

        let resolver = ConversationTitle(command: command)
        let legacy = columns.contains("name") ? [:] : legacyNames()
        var titles: [String: String] = [:]
        var missing: [String] = []
        for row in rows {
            guard let id = row[0] as? String, !id.isEmpty else { continue }
            titles[id] = resolver.name(row[1] as? String ?? legacy[id]) ?? resolver.preview(row[2] as? String)
            if titles[id] == nil { missing.append(id) }
        }
        fillFromHistory(&titles, missing: missing, resolver: resolver)
        return rows.compactMap { row in
            guard let id = row[0] as? String, !id.isEmpty,
                  let source = row[5] as? String, ids == nil || !source.lowercased().contains("subagent") else { return nil }
            let title = titles[id] ?? (L("未命名对话", "Untitled chat") + " · " + id.suffix(8))
            let cwd = row[3] as? String ?? ""
            return PausedThread(threadId: id, title: title, cwd: cwd,
                                recoveryHint: nil, failedAt: row[4] as? Int ?? 0,
                                hasRecoveryMetadata: row[6] as? Int == 1 && !cwd.isEmpty)
        }
    }

    private func fillFromHistory(_ titles: inout [String: String], missing: [String], resolver: ConversationTitle) {
        // Limit history reads even for long conversations with no usable preview.
        if !missing.isEmpty, let messages = queryRows(path: threadHistoryPath, sql: """
            WITH wanted(id) AS (VALUES \(missing.map { _ in "(?)" }.joined(separator: ",")))
            SELECT wanted.id, item_json FROM wanted JOIN thread_items ON thread_items.rowid IN (
                SELECT rowid FROM thread_items WHERE thread_id = wanted.id AND item_type = 'userMessage'
                ORDER BY rollout_ordinal LIMIT 4
            ) WHERE length(CAST(item_json AS BLOB)) <= 16384 ORDER BY rollout_ordinal
            """, args: missing) {
            for message in messages {
                if let id = message[0] as? String, titles[id] == nil, let json = message[1] as? String {
                    titles[id] = resolver.message(json)
                }
            }
        }
    }

    private func placeholders(_ ids: [String]) -> String {
        Array(repeating: "?", count: ids.count).joined(separator: ",")
    }

    // The append-only index can outlive a cleared name. Only consult it on
    // schemas without a name column, keeping the last complete entry per ID.
    private func legacyNames() -> [String: String] {
        let url = URL(fileURLWithPath: codexHome).appendingPathComponent("session_index.jsonl")
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return [:] }
        var names: [String: String] = [:]
        for line in data.split(separator: 10) {
            if let entry = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
               let id = entry["id"] as? String, let name = entry["thread_name"] as? String {
                names[id] = name
            }
        }
        return names
    }

    func allThreads(limit: Int = 1000, command: String = "") -> [PausedThread] {
        threadMetadata(limit: limit, command: command) ?? []
    }

    /// 从错误 JSON 中提取 "try again at ..." 恢复提示
    static func extractRecoveryHint(from errorJson: String) -> String? {
        guard let data = errorJson.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let message = obj["message"] as? String else {
            return nil
        }
        if let range = message.range(of: "try again at ") {
            return String(message[range.upperBound...])
        }
        return nil
    }

    // MARK: - 通用查询

    private func queryRow(path: String, sql: String, args: [Any] = []) -> [Any?]? {
        queryRows(path: path, sql: sql, args: args, timeout: 5000)?.first
    }

    /// 多行查询
    private func queryRows(path: String, sql: String, args: [Any] = [], timeout: Int32 = 50) -> [[Any?]]? {
        guard let db = open(path) else {
            #if DEBUG
            FileHandle.standardError.write("[SQLITE-OPEN-FAIL] \(path)\n".data(using: .utf8)!)
            #endif
            return nil
        }
        defer { sqlite3_close(db) }
        sqlite3_busy_timeout(db, timeout)

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            #if DEBUG
            let err = sqlite3_errmsg(db).flatMap { String(cString: $0) } ?? "?"
            FileHandle.standardError.write("[SQLITE-PREPARE-FAIL] \(err)\n".data(using: .utf8)!)
            #endif
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        for (i, arg) in args.enumerated() {
            let idx = Int32(i + 1)
            if let s = arg as? String {
                sqlite3_bind_text(stmt, idx, s, -1, SQLITE_TRANSIENT)
            } else if let n = arg as? Int {
                sqlite3_bind_int64(stmt, idx, Int64(n))
            }
        }

        let count = sqlite3_column_count(stmt)
        var rows: [[Any?]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_ROW {
                var row: [Any?] = []
                for i in 0..<count {
                    switch sqlite3_column_type(stmt, i) {
                    case SQLITE_INTEGER:
                        row.append(Int(sqlite3_column_int64(stmt, i)))
                    case SQLITE_TEXT:
                        if let c = sqlite3_column_text(stmt, i) {
                            row.append(String(cString: c))
                        } else {
                            row.append(nil)
                        }
                    case SQLITE_NULL:
                        row.append(nil)
                    case SQLITE_FLOAT:
                        row.append(sqlite3_column_double(stmt, i))
                    default:
                        if let c = sqlite3_column_text(stmt, i) {
                            row.append(String(cString: c))
                        } else {
                            row.append(nil)
                        }
                    }
                }
                rows.append(row)
            } else if rc == SQLITE_DONE {
                break
            } else {
                #if DEBUG
                let err = sqlite3_errmsg(db).flatMap { String(cString: $0) } ?? "rc=\(rc)"
                FileHandle.standardError.write("[SQLITE-STEP-FAIL] \(err)\n".data(using: .utf8)!)
                #endif
                return nil
            }
        }
        return rows
    }

    private func open(_ path: String) -> OpaquePointer? {
        var db: OpaquePointer?
        // Codex metadata is always opened read-only, including WAL databases.
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        guard rc == SQLITE_OK else {
            let msg = (db.flatMap { sqlite3_errmsg($0) }).flatMap { String(cString: $0) } ?? "rc=\(rc)"
            #if DEBUG
            FileHandle.standardError.write("[SQLITE-OPEN-ERR] \(path): \(msg)\n".data(using: .utf8)!)
            #endif
            if let db { sqlite3_close(db) }
            return nil
        }
        return db
    }
}

// MARK: - config.toml 读取

/// 读取 ~/.codex/config.toml 中的相关配置
struct CodexConfig {
    let remoteControlEnabled: Bool

    static func load(codexHome: String) -> CodexConfig {
        let path = codexHome + "/config.toml"
        guard let content = try? String(contentsOfFile: path, encoding: .utf8) else {
            return CodexConfig(remoteControlEnabled: false)
        }
        var remoteControl = false
        var inFeatures = false
        for rawLine in content.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") {
                inFeatures = (line == "[features]")
                continue
            }
            if inFeatures && line.hasPrefix("remote_control") {
                remoteControl = line.lowercased().contains("true")
            }
        }
        return CodexConfig(remoteControlEnabled: remoteControl)
    }

    /// 写入 [features] remote_control = true/false（保留原有内容；需重启 Codex 桌面 app 生效）
    /// 注意：必须复用已有的 [features] 段，不能重复定义，否则 TOML 报 duplicate key
    @discardableResult
    static func setRemoteControl(codexHome: String, enabled: Bool) -> Bool {
        let path = codexHome + "/config.toml"
        let content = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
        var lines = content.components(separatedBy: "\n")
        let value = enabled ? "true" : "false"

        // 找到所有段标题行（以 [ 开头 ] 结尾）
        let sectionIndices = lines.indices.filter {
            let t = lines[$0].trimmingCharacters(in: .whitespaces)
            return t.hasPrefix("[") && t.hasSuffix("]")
        }
        // 定位 [features] 段
        var featuresStart: Int?
        for idx in sectionIndices where lines[idx].trimmingCharacters(in: .whitespaces) == "[features]" {
            featuresStart = idx
            break
        }

        var modified = false
        if let start = featuresStart {
            // 段范围：start ..< 下一个段标题（或文件末尾）
            let end = sectionIndices.first(where: { $0 > start }) ?? lines.count
            var inserted = false
            for i in start..<end {
                if lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("remote_control") {
                    lines[i] = "remote_control = \(value)"
                    inserted = true
                    modified = true
                    break
                }
            }
            if !inserted {
                // 在段内末尾插入
                lines.insert("remote_control = \(value)", at: end)
                modified = true
            }
        } else {
            // 完全没有 [features] 段才追加新段
            while let last = lines.last, last.trimmingCharacters(in: .whitespaces).isEmpty {
                lines.removeLast()
            }
            lines.append("")
            lines.append("[features]")
            lines.append("remote_control = \(value)")
            modified = true
        }

        guard modified else { return true }
        do {
            try lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
            return true
        } catch {
            return false
        }
    }
}
