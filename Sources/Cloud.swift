// Codex and Claude Code: reading token counts from the logs they keep on this Mac. No UI, no network.
// Only times, model names, project folder names and token counts are kept; the conversations in those logs are never stored.
import Foundation
import SQLite3

/// What one online request used. `input` includes `cached` and `wrote`; `wrote` includes `long`.
struct CloudUse {
    var time: Double, id: String? = nil, model: String
    var input = 0.0, cached = 0.0, wrote = 0.0, long = 0.0, output = 0.0   // long = cache writes kept for an hour
    var project = ""
}

// MARK: - Model names

/// "us.anthropic.claude-haiku-4-5-20251001-v1:0" -> "claude-haiku-4.5"
private func plainID(_ id: String) -> String {
    var s = id.lowercased()
    if let r = s.range(of: "claude-") { s = String(s[r.lowerBound...]) }
    for p in ["\\[.*\\]$", "(:|-)cloud$", "-v[0-9]+(:[0-9]+)?$", "@.*$", "-latest$", "-[0-9]{8}$", "-[0-9]{4}-[0-9]{2}-[0-9]{2}$"] {
        s = s.replacingOccurrences(of: p, with: "", options: .regularExpression)
    }
    return s.hasPrefix("claude-") ? s.replacingOccurrences(of: "([0-9])-([0-9])", with: "$1.$2", options: .regularExpression) : s
}

func cloudName(_ id: String) -> String {
    let s = plainID(id)
    var words = s.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }
    if s.hasPrefix("claude-") {
        words.removeFirst()
        let numbers = words.filter { $0.first?.isNumber == true }
        return (words.filter { $0.first?.isNumber != true } + numbers).joined(separator: " ")
    }
    if s.hasPrefix("gpt-"), words.count > 1 { return (["GPT-" + words[1]] + words.dropFirst(2)).joined(separator: " ") }
    return words.joined(separator: " ")
}

/// The tool an online model belongs to.
func cloudTool(_ id: String) -> String {
    let s = plainID(id)
    return s.hasPrefix("claude-") ? "Claude Code" : s.hasPrefix("gpt-") || s.contains("codex") ? "Codex" : "Other"
}

/// The model's OpenRouter id, for its price.
func cloudPrice(_ id: String) -> String? {
    let s = plainID(id)
    return s.hasPrefix("claude-") ? "anthropic/" + s : s.hasPrefix("gpt-") && !s.hasPrefix("gpt-oss") ? "openai/" + s : nil
}

/// Both tools can also be pointed at a model on this Mac. Those are counted with the engine that runs them.
func isCloud(_ model: String, provider: String?) -> Bool {
    let s = model.lowercased()
    if s.hasSuffix(":cloud") || s.hasSuffix("-cloud") { return true }
    if s.contains("gpt-oss") { return false }
    if s.hasPrefix("claude-") || s.contains("anthropic.claude-") || s.hasPrefix("anthropic/claude-") { return true }
    if s.contains(":") || s.contains("/") { return false }
    return provider == "openai" || s.hasPrefix("gpt-")
}

/// The project a folder belongs to: the name of the repository it is in, or its own. Scratch folders are all one.
func projectName(_ folder: String, home: String, isRepository: (String) -> Bool = { FileManager.default.fileExists(atPath: $0 + "/.git") }) -> String {
    var f = folder
    for mark in ["/.claude/worktrees/", "/.codex/worktrees/"] { if let r = f.range(of: mark) { f = String(f[..<r.lowerBound]) } }
    let scratch = ["/tmp", "/private/", "/var/", home + "/Library/", home + "/.codex", home + "/.claude"]
    if f.isEmpty || f == "/" || f == home || scratch.contains(where: { f.hasPrefix($0) }) { return "No project" }
    var up = f
    while up.count > 1, up != home {
        if isRepository(up) { f = up; break }
        up = (up as NSString).deletingLastPathComponent
    }
    return (f as NSString).lastPathComponent
}

// MARK: - Reading lines

private let isoPlain = ISO8601DateFormatter()
private let isoFractions: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions.insert(.withFractionalSeconds); return f }()
func epoch(_ text: String?) -> Double? {
    guard let text else { return nil }
    return (isoFractions.date(from: text) ?? isoPlain.date(from: text))?.timeIntervalSince1970
}

private func number(_ v: Any?) -> Double { max(0, (v as? NSNumber)?.doubleValue ?? 0) }
private func object(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }

/// A line of a Claude Code log, if it is a reply from an online model. One reply can fill several lines with the same id.
func claudeUse(_ line: Data) -> CloudUse? {
    guard let d = object(line), d["type"] as? String == "assistant", let m = d["message"] as? [String: Any], let u = m["usage"] as? [String: Any],
          let model = m["model"] as? String, isCloud(model, provider: nil), let time = epoch(d["timestamp"] as? String),
          let id = m["id"] as? String ?? d["uuid"] as? String else { return nil }
    let cached = number(u["cache_read_input_tokens"]), wrote = number(u["cache_creation_input_tokens"])
    let long = min(wrote, number((u["cache_creation"] as? [String: Any])?["ephemeral_1h_input_tokens"]))
    return CloudUse(time: time, id: id, model: model, input: number(u["input_tokens"]) + cached + wrote, cached: cached, wrote: wrote, long: long, output: number(u["output_tokens"]), project: d["cwd"] as? String ?? "")
}

/// Where reading got to in one log, and what earlier lines said that later ones depend on.
struct LogPlace {
    var offset = 0.0, provider = "", model = "", started = 0.0, total = -1.0
    var newest = 0.0   // time of the last request counted
    var folder = ""

    /// A line of a Codex log: who answers, which model, or what a request used.
    mutating func codexUse(_ line: Data) -> CloudUse? {
        guard let d = object(line), let p = d["payload"] as? [String: Any] else { return nil }
        switch d["type"] as? String {
        case "session_meta":   // a forked session repeats its parent's after its own
            if started == 0 { started = epoch(d["timestamp"] as? String) ?? 0; provider = p["model_provider"] as? String ?? "openai"; folder = p["cwd"] as? String ?? "" }
        case "turn_context":
            if let m = p["model"] as? String { model = m }
            if let f = p["cwd"] as? String { folder = f }
        case "event_msg":
            guard p["type"] as? String == "token_count", let info = p["info"] as? [String: Any],
                  let all = info["total_token_usage"] as? [String: Any], let u = info["last_token_usage"] as? [String: Any],
                  let time = epoch(d["timestamp"] as? String) else { return nil }
            // The same total again is a status update, not a request
            let now = number(all["total_tokens"]), same = now == total
            total = now
            // A continued session starts by repeating where the last one ended, in its first moment
            if same || time < started + 1 || time <= newest { return nil }
            let id = model.isEmpty ? "codex" : model
            guard isCloud(id, provider: provider) else { return nil }
            newest = time
            let input = number(u["input_tokens"]), cached = min(input, number(u["cached_input_tokens"]))
            return CloudUse(time: time, model: id, input: input, cached: cached, wrote: min(input - cached, number(u["cache_write_input_tokens"])), output: number(u["output_tokens"]), project: folder)
        default: break
        }
        return nil
    }
}

/// Hands over each whole line after `offset` that `wanted` picks. Returns where the last whole line ended, or nil if the file can't be read.
func readLines(_ path: String, from offset: Double, wanted: (UnsafeRawBufferPointer) -> Bool, _ use: (Data) -> Void) -> Double? {
    guard let f = FileHandle(forReadingAtPath: path) else { return nil }
    defer { try? f.close() }
    guard (try? f.seek(toOffset: UInt64(offset))) != nil else { return nil }
    var left = Data(), looked = 0, end = offset, failed = false, more = true
    while more {
        autoreleasepool {
            do {
                guard let chunk = try f.read(upToCount: 1 << 20), !chunk.isEmpty else { more = false; return }
                left.append(chunk)
            } catch { failed = true; more = false; return }
            var start = 0
            left.withUnsafeBytes { all in
                while let at = memchr(all.baseAddress! + looked, 10, all.count - looked) {
                    let stop = all.baseAddress!.distance(to: UnsafeRawPointer(at))
                    let line = UnsafeRawBufferPointer(rebasing: all[start..<stop])
                    if !line.isEmpty, wanted(line) { use(Data(line)) }
                    start = stop + 1; looked = start
                    if looked == all.count { break }
                }
                looked = all.count
            }
            if start > 0 { left = Data(left.dropFirst(start)); looked -= start; end += Double(start) }
        }
    }
    return failed ? nil : end
}

func contains(_ line: UnsafeRawBufferPointer, _ word: StaticString) -> Bool {
    memmem(line.baseAddress!, line.count, word.utf8Start, word.utf8CodeUnitCount) != nil
}

// MARK: - The ledger

/// Online usage, added up in Localume's own small database so it outlives the logs (Claude Code deletes old ones).
final class CloudLedger {
    private let path: String, claude: [String], codex: [String]
    private var db: OpaquePointer?
    private var sizes: [String: Int] = [:]      // as they were when last read
    private var latest: [Record]?
    private(set) var found = false              // is either tool used on this Mac?
    private var tools: Set<String> = [], limits: [Limit] = []   // limits: Codex's, as last logged
    private let lock = NSLock(); private var shown: (tools: Set<String>, limits: [Limit], claude: Date, logs: [(file: String, codex: Bool, at: Double)]) = ([], [], .distantPast, [])
    var seenTools: Set<String> { lock.lock(); defer { lock.unlock() }; return shown.tools }   // safe while a scan is running
    var seenLimits: [Limit] { lock.lock(); defer { lock.unlock() }; return shown.limits }
    var claudeUsed: Date { lock.lock(); defer { lock.unlock() }; return shown.claude }   // when Claude Code last wrote to a log
    var seenLogs: [(file: String, codex: Bool, at: Double)] { lock.lock(); defer { lock.unlock() }; return shown.logs }   // the newest few
    private var projects: [String: String] = [:]

    init(path: String, claude: [String], codex: [String]) { self.path = path; self.claude = claude; self.codex = codex }
    deinit { sqlite3_close(db) }

    static func standard() -> CloudLedger {
        let env = ProcessInfo.processInfo.environment, codex = env["CODEX_HOME"] ?? home + "/.codex"
        return CloudLedger(path: supportDir + "/ledger.sqlite",
                           claude: [(env["CLAUDE_CONFIG_DIR"] ?? home + "/.claude") + "/projects", home + "/.config/claude/projects"],
                           codex: [codex + "/sessions", codex + "/archived_sessions"])
    }

    /// Reads whatever is new in the logs and returns all usage so far, or nil if the ledger can't be used right now.
    func scan() -> [Record]? {
        if let r = attempt() { return r }
        let code = sqlite3_errcode(db)
        sqlite3_close(db); db = nil; sizes = [:]; latest = nil
        guard code == SQLITE_NOTADB || code == SQLITE_CORRUPT else { return nil }
        // Damaged: put it aside instead of writing over it, and count the logs again
        guard (try? FileManager.default.moveItem(atPath: path, toPath: path + ".damaged-\(Int(Date().timeIntervalSince1970))")) != nil else { return nil }
        try? FileManager.default.removeItem(atPath: path + "-journal")
        return attempt()
    }

    private func attempt() -> [Record]? {
        guard open() else { return nil }
        var changed = latest == nil, recent: [(String, Date)] = [], news = false, used = Date.distantPast, newest: [(file: String, codex: Bool, at: Double)] = []
        for (folders, isCodex) in [(claude, false), (codex, true)] {
            for folder in folders {
                for (file, size, date) in logs(in: folder) {
                    found = true; tools.insert(isCodex ? "Codex" : "Claude Code")
                    newest.append((file, isCodex, date.timeIntervalSince1970))
                    if isCodex { recent.append((file, date)) } else { used = max(used, date) }
                    if sizes[file] == size { continue }
                    if isCodex { news = true }
                    guard let counted = read(file, size: size, codex: isCodex) else { return nil }
                    sizes[file] = size
                    if counted { changed = true }
                }
            }
        }
        if news {
            let l = newestCodexLimits(recent.sorted { $0.1 > $1.1 }.prefix(5).map(\.0))
            if !l.isEmpty { limits = l }
        }
        if changed {
            guard let all = select("select slot,model,input,cached,wrote,long,output,requests,project from usage", []) else { return nil }
            latest = all.map { r in
                let n = { (i: Int) in Double(r[i]) ?? 0 }
                return Record(time: n(0), model: r[1], input: n(2), cached: n(3), output: n(6), requests: n(7), seconds: 0, wrote: n(4), long: n(5), project: r[8])
            }
            if latest?.isEmpty == false { found = true }
        }
        lock.lock(); shown = (tools, limits, used, Array(newest.sorted { $0.at > $1.at }.prefix(24))); lock.unlock()
        return latest
    }

    private func logs(in folder: String) -> [(String, Int, Date)] {
        let root = URL(fileURLWithPath: folder).resolvingSymlinksInPath(), keys: Set<URLResourceKey> = [.fileSizeKey, .isRegularFileKey, .contentModificationDateKey]
        guard let all = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys)) else { return [] }
        var out: [(String, Int, Date)] = []
        for case let u as URL in all where u.pathExtension == "jsonl" {
            if let v = try? u.resourceValues(forKeys: keys), v.isRegularFile == true, let size = v.fileSize { out.append((u.path, size, v.contentModificationDate ?? .distantPast)) }
        }
        return out
    }

    private func open() -> Bool {
        if db != nil { return true }
        try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { return false }
        sqlite3_busy_timeout(db, 5000)
        return sqlite3_exec(db, """
            create table if not exists logs(name text primary key, offset real, provider text, model text, started real, total real, newest real, folder text) without rowid;
            create table if not exists usage(slot integer, model text, project text, input real, cached real, wrote real, long real, output real, requests real, primary key(slot, model, project)) without rowid;
            create table if not exists seen(id integer primary key, slot integer, input real, cached real, wrote real, long real, output real);
            """, nil, nil, nil) == SQLITE_OK
    }

    /// Runs one statement. nil means it failed.
    private func select(_ sql: String, _ values: [Any]) -> [[String]]? {
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return nil }
        for (i, v) in values.enumerated() {
            let n = Int32(i + 1)
            switch v {
            case let v as Int64: sqlite3_bind_int64(st, n, v)
            case let v as Double: sqlite3_bind_double(st, n, v)
            default: sqlite3_bind_text(st, n, "\(v)", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
        }
        var out: [[String]] = [], code = sqlite3_step(st)
        while code == SQLITE_ROW {
            out.append((0..<sqlite3_column_count(st)).map { sqlite3_column_text(st, $0).map { String(cString: $0) } ?? "" })
            code = sqlite3_step(st)
        }
        return code == SQLITE_DONE ? out : nil
    }

    /// Counts what is new in one log. The counts and the place reached are saved together, so nothing is lost or counted twice.
    private func read(_ file: String, size: Int, codex: Bool) -> Bool? {
        // Codex moves logs when a session is archived, but keeps their unique names
        let name = codex ? (file as NSString).lastPathComponent : file
        guard select("begin immediate", []) != nil else { return nil }
        var done = false
        defer { if !done { sqlite3_exec(db, "rollback", nil, nil, nil) } }
        guard let kept = select("select offset,provider,model,started,total,newest,folder from logs where name=?", [name]) else { return nil }
        var place = LogPlace()
        if let r = kept.first {
            place = LogPlace(offset: Double(r[0]) ?? 0, provider: r[1], model: r[2], started: Double(r[3]) ?? 0, total: Double(r[4]) ?? -1, newest: Double(r[5]) ?? 0, folder: r[6])
            if Double(size) < place.offset { place = LogPlace(newest: place.newest) }   // rewritten: start over, past what was counted
        }
        var counted = false, failed = false
        let wanted: (UnsafeRawBufferPointer) -> Bool = codex ? { line in
            // The type comes first; the rest of a long line is conversation
            let head = UnsafeRawBufferPointer(rebasing: line.prefix(4096))
            return contains(head, "\"token_count\"") || contains(head, "\"turn_context\"") || contains(head, "\"session_meta\"")
        } : { contains($0, "\"usage\"") && contains($0, "\"assistant\"") }
        let end = readLines(file, from: place.offset, wanted: wanted) { line in
            guard !failed, let u = codex ? place.codexUse(line) : claudeUse(line), u.input + u.output > 0 else { return }
            if self.add(u) { counted = true } else { failed = true }
        }
        if failed { return nil }
        guard let end else { done = true; sqlite3_exec(db, "rollback", nil, nil, nil); return false }   // can't be opened: leave it
        place.offset = end
        guard select("insert or replace into logs values(?,?,?,?,?,?,?,?)", [name, place.offset, place.provider, place.model, place.started, place.total, place.newest, place.folder]) != nil,
              select("commit", []) != nil else { return nil }
        done = true
        return counted
    }

    private func add(_ use: CloudUse) -> Bool {
        var u = use, requests = 1.0
        var slot = Int64((u.time / 900).rounded(.down)) * 900   // quarter hours, so days are right in every time zone
        if let id = u.id {
            // The same reply again, maybe longer: add only what grew
            var hash: UInt64 = 0xcbf29ce484222325
            for b in id.utf8 { hash = (hash ^ UInt64(b)) &* 0x100000001b3 }
            let key = Int64(bitPattern: hash)
            guard let old = select("select slot,input,cached,wrote,long,output from seen where id=?", [key]) else { return false }
            var most = [u.input, u.cached, u.wrote, u.long, u.output]
            if let r = old.first {
                let before = r.dropFirst().map { Double($0) ?? 0 }
                most = zip(most, before).map { max($0, $1) }
                let grew = zip(most, before).map { $0 - $1 }
                if !grew.contains(where: { $0 > 0 }) { return true }
                slot = Int64(r[0]) ?? slot; requests = 0
                u.input = grew[0]; u.cached = grew[1]; u.wrote = grew[2]; u.long = grew[3]; u.output = grew[4]
            }
            guard select("insert or replace into seen values(?,?,?,?,?,?,?)", [key, slot] + most) != nil else { return false }
        }
        let project = projects[u.project] ?? projectName(u.project, home: home)
        projects[u.project] = project
        return select("""
            insert into usage values(?,?,?,?,?,?,?,?,?) on conflict(slot, model, project) do update set input=input+excluded.input, cached=cached+excluded.cached,
            wrote=wrote+excluded.wrote, long=long+excluded.long, output=output+excluded.output, requests=requests+excluded.requests
            """, [slot, u.model, project, u.input, u.cached, u.wrote, u.long, u.output, requests]) != nil
    }
}
