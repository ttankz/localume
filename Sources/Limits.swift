// Plan limits and the alerts about them. No UI, no network of its own.
import Foundation

/// How much of a plan's allowance is used, in one of its windows.
struct Limit: Equatable {
    var tool: String, minutes: Double, used: Double, resets: Double?, at: Double   // used in percent; at = when the tool said so
    var model = ""   // set if it only counts one model
    var window: String { minutes == 300 ? "5 hours" : minutes == 10080 ? "Week" : minutes >= 1440 ? "\(Int(minutes / 1440)) days" : "\(Int((minutes / 60).rounded())) hours" }
    var name: String { tool + " " + window + (model.isEmpty ? "" : " " + model) }
    /// As it stands now: once the window is over, the allowance is full again.
    func now(_ time: Double) -> Limit {
        guard let r = resets, r <= time else { return self }
        var l = self; l.used = 0; l.resets = nil; return l
    }
}

private func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

/// The limits in one line of a Codex log. Limits for a single model or feature are left out.
func codexLimits(_ line: Data) -> [Limit]? {
    guard let d = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let p = d["payload"] as? [String: Any], p["type"] as? String == "token_count",
          let all = p["rate_limits"] as? [String: Any], (all["limit_id"] as? String ?? "codex") == "codex", let at = epoch(d["timestamp"] as? String) else { return nil }
    let out = ["primary", "secondary"].compactMap { k -> Limit? in
        guard let w = all[k] as? [String: Any], let used = number(w["used_percent"]), let minutes = number(w["window_minutes"]), minutes > 0 else { return nil }
        return Limit(tool: "Codex", minutes: minutes, used: used, resets: number(w["resets_at"]) ?? number(w["resets_in_seconds"]).map { at + $0 }, at: at)
    }
    return out.isEmpty ? nil : out.sorted { $0.minutes < $1.minutes }
}

/// The newest limits near the end of any of these logs.
func newestCodexLimits(_ files: [String]) -> [Limit] {
    var best: [Limit] = []
    for f in files {
        guard let h = FileHandle(forReadingAtPath: f) else { continue }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0, from = size > 400_000 ? size - 400_000 : 0
        guard (try? h.seek(toOffset: from)) != nil, let data = try? h.readToEnd() else { continue }
        for line in data.split(separator: 10).reversed() where line.range(of: Data("\"token_count\"".utf8)) != nil {
            guard let l = codexLimits(Data(line)) else { continue }
            if l[0].at > best.first?.at ?? 0 { best = l }
            break
        }
    }
    return best
}

// MARK: - Claude Code

/// What Claude Code last heard about its limits. It keeps that in its own settings file; nothing else in there is used.
/// Empty if it has none, nil if the file can't be read.
func claudeLimits(_ data: Data?) -> [Limit]? {
    guard let data, let file = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
    guard let saved = file["cachedUsageUtilization"] as? [String: Any], let at = number(saved["fetchedAtMs"]), let all = saved["utilization"] as? [String: Any] else { return [] }
    func limit(_ minutes: Double, _ used: Any?, _ resets: Any?, _ model: String = "") -> Limit? {
        number(used).map { Limit(tool: "Claude Code", minutes: minutes, used: $0, resets: epoch(resets as? String), at: at / 1000, model: model) }
    }
    let rows = (all["limits"] as? [[String: Any]] ?? []).compactMap { r -> Limit? in
        switch r["kind"] as? String {
        case "session": return limit(300, r["percent"], r["resets_at"])
        case "weekly_all": return limit(10080, r["percent"], r["resets_at"])
        case "weekly_scoped": return limit(10080, r["percent"], r["resets_at"], label(r["scope"]) ?? "One model")
        default: return nil
        }
    }
    if !rows.isEmpty { return rows }
    return [("five_hour", 300.0), ("seven_day", 10080.0)].compactMap { key, minutes in (all[key] as? [String: Any]).flatMap { limit(minutes, $0["utilization"], $0["resets_at"]) } }
}

/// The first readable name in there.
private func label(_ v: Any?) -> String? {
    if let s = v as? String { return s.isEmpty ? nil : s }
    guard let d = v as? [String: Any] else { return nil }
    return ["display_name", "label", "name", "model", "id"].lazy.compactMap { label(d[$0]) }.first
}

/// Is it time to ask again? Soon while someone is looking, seldom otherwise, and ever less often if it doesn't help.
func askDue(age: Double, sinceLast: Double, misses: Int, looking: Bool, needed: Bool) -> Bool {
    sinceLast >= 180 * Double(1 << min(misses, 4)) && (looking ? age >= 180 : needed && age >= 900)
}

/// Where Claude Code may be installed: an app doesn't get the Terminal's search path. The desktop app has a copy of its own.
func claudeCommands() -> [String] {
    let files = FileManager.default
    func inside(_ folder: String) -> [String] {
        ((try? files.contentsOfDirectory(atPath: folder)) ?? []).sorted { $0.compare($1, options: .numeric) == .orderedDescending }.map { folder + "/" + $0 }
    }
    func found(_ folders: [String]) -> [String] { folders.map { $0 + "/claude" }.filter { files.isExecutableFile(atPath: $0) } }
    let usual = found([home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", home + "/.claude/local", home + "/.npm-global/bin", home + "/.bun/bin", home + "/.volta/bin"] + inside(home + "/.nvm/versions/node").map { $0 + "/bin" })
    return usual.isEmpty ? found(inside(home + "/Library/Application Support/Claude/claude-code").flatMap(inside).map { $0 + "/claude.app/Contents/MacOS" }) : usual
}

/// Has Claude Code look up its limits again, as typing /usage in it does. That uses no tokens, and it signs in by itself: Localume never sees the login.
final class ClaudeAsker {
    private let file: String, commands: () -> [String], lock = NSLock()
    private var running = false, last = Date.distantPast, misses = 0
    init(file: String, commands: @escaping () -> [String] = claudeCommands) { self.file = file; self.commands = commands }
    var isAsking: Bool { lock.lock(); defer { lock.unlock() }; return running }

    /// Asks in the background if it is time to, and returns whether it did. The answer ends up in the file.
    @discardableResult func ask(_ have: [Limit], looking: Bool, needed: Bool, at now: Date = Date()) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let time = now.timeIntervalSince1970, over = have.contains { $0.resets.map { $0 <= time } ?? false }   // over: a window has ended since
        let age = have.isEmpty || over ? .infinity : time - (have.map(\.at).max() ?? 0)
        guard !running, askDue(age: age, sinceLast: now.timeIntervalSince(last), misses: misses, looking: looking, needed: needed) else { return false }
        running = true; last = now
        let turn = misses
        DispatchQueue.global(qos: .utility).async {
            let all = self.commands(), before = self.newest
            if !all.isEmpty { Self.run(all[turn % all.count]) }   // another copy next time, if this one doesn't help
            let fresh = self.newest > before
            self.lock.lock(); self.running = false; self.misses = fresh ? 0 : self.misses + 1; self.lock.unlock()
        }
        return true
    }
    private var newest: Double { claudeLimits(FileManager.default.contents(atPath: file))?.map(\.at).max() ?? 0 }

    /// Without hooks, plugins or a saved session. Versions too old for safe mode stop at once instead of taking /usage for a question.
    private static func run(_ command: String) {
        let p = Process(), mine = ProcessInfo.processInfo.environment
        p.executableURL = URL(fileURLWithPath: command)
        p.arguments = ["-p", "/usage", "--safe-mode", "--no-session-persistence"]
        var env = ["HOME": home, "PATH": (command as NSString).deletingLastPathComponent + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin", "DISABLE_AUTOUPDATER": "1"]
        for k in ["USER", "LOGNAME", "TMPDIR", "LANG", "CLAUDE_CONFIG_DIR"] { env[k] = mine[k] }
        p.environment = env
        try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        p.currentDirectoryURL = URL(fileURLWithPath: supportDir, isDirectory: true)   // not in anyone's project
        p.standardInput = FileHandle.nullDevice; p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return }
        let late = DispatchWorkItem { p.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 20, execute: late)
        p.waitUntilExit(); late.cancel()
    }
}

// MARK: - Alerts

struct Notice: Equatable { var title: String, body: String }

/// Decides when something is worth a notification. Each thing is said once.
struct Alerts: Codable {
    struct Told: Codable { var level: Double, resets: Double }
    var told: [String: Told] = [:]
    private var began: Double?, ended: Double?, model = "", asked: Set<String> = []
    enum CodingKeys: CodingKey { case told }   // the rest is about right now

    mutating func limits(_ all: [Limit], at time: Double) -> [Notice] {
        var out: [Notice] = []
        for l in all {
            let key = l.name, name = l.tool + (l.minutes == 10080 ? "'s weekly" : "'s \(l.window.replacingOccurrences(of: " hours", with: "-hour"))") + (l.model.isEmpty ? "" : " " + l.model) + " limit"
            if let t = told[key], t.resets <= time {
                told[key] = nil
                out.append(Notice(title: name + " has reset", body: "Your full allowance is back."))
            }
            guard let r = l.resets, r > time else { continue }
            // The reset time can wobble by a few seconds from one report to the next
            let before = told[key].flatMap { abs($0.resets - r) < 900 ? $0.level : nil } ?? 0
            if let level = [95.0, 80.0].first(where: { l.used >= $0 }), level > before {
                told[key] = Told(level: level, resets: r)
                out.append(Notice(title: "\(Int(l.used))% of \(name) is used", body: "It resets in \(span(r - time))."))
            }
        }
        return out
    }

    /// Work in one go: gaps of under 20 seconds are an agent between two requests.
    mutating func work(busy: Bool, model name: String, at time: Double) -> [Notice] {
        if busy { if began == nil { began = time }; ended = nil; if !name.isEmpty { model = name }; return [] }
        guard let b = began else { return [] }
        guard let e = ended else { ended = time; return [] }
        guard time - e >= 20 else { return [] }
        began = nil; ended = nil
        return e - b >= 60 ? [Notice(title: (model.isEmpty ? "Your local model" : model) + " has finished", body: "It worked for \(span(e - b)).")] : []
    }

    mutating func questions(_ waiting: [String]) -> [Notice] {
        let new = waiting.filter { !asked.contains($0) }
        asked = Set(waiting)
        return new.map { Notice(title: "Waiting for you", body: $0) }
    }
}

/// "3 days", "5 h 10 min", "4 min"
func span(_ seconds: Double) -> String {
    let m = max(1, Int((seconds / 60).rounded()))
    if m >= 2880 { return "\(Int((Double(m) / 1440).rounded())) days" }
    if m >= 1440 { let h = m / 60 - 24; return h > 0 ? "1 day \(h) h" : "1 day" }
    return m >= 60 ? "\(m / 60) h" + (m % 60 > 0 ? " \(m % 60) min" : "") : "\(m) min"
}
