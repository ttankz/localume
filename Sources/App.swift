import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications

let priceFile = supportDir + "/prices.json"
let configFile = supportDir + "/config.json"

/// The settings file. Looked at again whenever it changes.
final class Settings {
    static let shared = Settings()
    private let lock = NSLock(); private var value = Config(), bad = false, at = Date.distantPast
    init() { _ = reload() }
    var config: Config { lock.lock(); defer { lock.unlock() }; return value }
    var broken: Bool { lock.lock(); defer { lock.unlock() }; return bad }
    /// True if it changed since the last look.
    func reload() -> Bool {
        let now = modified(configFile)
        lock.lock(); defer { lock.unlock() }
        if now == at { return false }
        at = now
        let data = FileManager.default.contents(atPath: configFile), read = data.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
        value = read ?? Config(); bad = data != nil && read == nil
        return true
    }
    func save(_ c: Config) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        try e.encode(c).write(to: URL(fileURLWithPath: configFile).resolvingSymlinksInPath(), options: .atomic)
    }
}
var config: Config { Settings.shared.config }
var rules: [ModelRule] { config.models ?? [] }
var automaticCurrency: String { (config.currency ?? Locale.current.currency?.identifier ?? "USD").uppercased() }
// Chosen in Settings; empty means automatic
var currency: String {
    let chosen = UserDefaults.standard.string(forKey: "currency") ?? ""
    return chosen.isEmpty ? automaticCurrency : chosen
}

// Where oMLX is listening, from its own settings file. Read each time, as its port can change
func omlxAddress() -> (url: String, key: String) {
    let saved = FileManager.default.contents(atPath: home + "/.omlx/settings.json").flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    let port = config.port ?? (saved?["server"] as? [String: Any])?["port"] as? Int ?? 8000
    let key = (saved?["auth"] as? [String: Any])?["api_key"] as? String ?? ""
    return ("http://127.0.0.1:\(port)", key.isEmpty ? "local" : key)
}

enum Phase: String { case off = "Engine off", empty = "No model loaded", idle = "Ready", loading = "Loading model", reading = "Reading", writing = "Writing", working = "Working" }

struct Snap: Equatable {
    var model = "", engine = "", uncensored = false, phase = Phase.off, memory = 0.0, since: Date? = nil, waiting = 0
    var tasks: [String] = [], speed = 0.0, lastOut = 0.0, firstToken = 0.0
    var totals = Totals(), order: [String] = [], cloud: Totals? = nil, cloudOrder: [String] = []   // cloud: Codex and Claude Code, if used
    var pricedAs: [String: String] = [:]   // local model -> the frontier model it is priced as
    var id = "", unload: Unload? = nil, extra = 0.0   // extra: what is being written right now is worth, not yet in the totals
    var limits: [Limit] = [], tools: Set<String> = [], toolOf: [String: String] = [:], locals: [LocalModel] = [], ends: [String: Double] = [:]   // ends: when a limit runs out at this pace
      // toolOf: online model -> Codex or Claude Code
    var freeRAM = 0, rate = 1.0, money = "USD"
    var busy: Bool { phase == .loading || phase == .reading || phase == .writing || phase == .working }
}

struct LocalModel: Equatable, Identifiable { var id: String, name: String, match: String, uncensored: Bool }

/// How to ask an engine to let go of its model.
struct Unload: Equatable { var url: String, key = "", body: [String: String] = [:], numbers: [String: Int] = [:] }

/// Sends the request and returns whether the engine agreed.
func send(_ u: Unload) -> Bool {
    guard let url = URL(string: u.url) else { return false }
    var r = URLRequest(url: url, timeoutInterval: 20); r.httpMethod = "POST"
    if !u.key.isEmpty { r.setValue("Bearer \(u.key)", forHTTPHeaderField: "Authorization") }
    r.setValue("application/json", forHTTPHeaderField: "Content-Type")
    r.httpBody = try? JSONSerialization.data(withJSONObject: (u.body as [String: Any]).merging(u.numbers) { $1 })
    let done = DispatchSemaphore(value: 0); var ok = false
    URLSession.shared.dataTask(with: r) { _, a, _ in ok = (200..<300).contains((a as? HTTPURLResponse)?.statusCode ?? 0); done.signal() }.resume()
    return done.wait(timeout: .now() + 21) == .success && ok
}
func escaped(_ id: String) -> String { id.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? id }

struct Prices: Codable { var at = 0.0, rate = 1.0, currency = "USD", list: [String: Price] = [:], unknown: [String]? = nil }   // unknown: asked for, but not on the list

func fetch(_ url: String, _ seconds: Double = 2, key: String? = nil) -> [String: Any]? {
    guard let u = URL(string: url) else { return nil }
    var r = URLRequest(url: u, timeoutInterval: seconds)
    if let key { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
    let done = DispatchSemaphore(value: 0); var out: [String: Any]?
    URLSession.shared.dataTask(with: r) { d, _, _ in
        if let d { out = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] }
        done.signal()
    }.resume()
    return done.wait(timeout: .now() + seconds + 1) == .success ? out : nil
}

/// A local page as text, or nil if nothing answers. Quick to give up: most people run only one engine.
func page(_ url: String, _ seconds: Double = 0.7) -> String? {
    guard let u = URL(string: url) else { return nil }
    let done = DispatchSemaphore(value: 0); var out: String?
    URLSession.shared.dataTask(with: URLRequest(url: u, timeoutInterval: seconds)) { d, r, _ in
        if let d, (r as? HTTPURLResponse)?.statusCode == 200 { out = String(decoding: d, as: UTF8.self) }
        done.signal()
    }.resume()
    return done.wait(timeout: .now() + seconds + 0.5) == .success ? out : nil
}
func parsed(_ text: String?) -> Any? { text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) } }

/// What `ps` prints. Starting it is the dearest thing in a look, so an answer is used for ten seconds. Only for the store's own queue.
private var printed: [String: (at: Date, lines: [Substring])] = [:]
func ps(_ column: String) -> [Substring] {
    if let p = printed[column], Date().timeIntervalSince(p.at) < 10 { return p.lines }
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axww", "-o", column + "="]; p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [] }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    let lines = String(decoding: d, as: UTF8.self).split(separator: "\n")
    printed[column] = (Date(), lines)
    return lines
}
/// The command line of everything running.
func processes() -> [Substring] { ps("args") }

/// Ollama starts a llama.cpp server on a random port for each model; find those ports.
func ollamaRunnerPorts() -> [Int] {
    processes()
        .filter { $0.lowercased().contains("ollama") && $0.contains("llama-server") }
        .compactMap { pick($0, "--port ([0-9]+)").flatMap { Int($0) } }
}

/// One of Ollama, llama.cpp or LM Studio, as it looks right now.
struct Other { var engine: String, model: String, memory = 0.0, phase = Phase.idle, speed = 0.0, unload: Unload? = nil }

let historyFile = supportDir + "/history.json"

/// Watches the engines that don't keep their own usage records, and keeps them here.
final class Others {
    var history: [Record] = {
        guard let data = FileManager.default.contents(atPath: historyFile) else { return [] }
        if let kept = try? JSONDecoder().decode([Record].self, from: data) { return kept }
        // Unreadable: put it aside instead of writing over it
        try? FileManager.default.moveItem(atPath: historyFile, toPath: historyFile + ".damaged-\(Int(Date().timeIntervalSince1970))")
        return []
    }()
    private var watches: [String: SlotWatch] = [:], totals: [String: [String: Double]] = [:], expires: [String: String] = [:]
    private var changed = false

    private func record(_ a: Added, _ model: String) { add(a, model: model, at: Date().timeIntervalSince1970, to: &history); changed = true }

    private func watch(_ key: String, _ base: String, _ query: String, _ model: String, counting: Bool) -> SlotWatch? {
        guard let json = parsed(page(base + "/slots" + query)) else { return nil }
        var w = watches[key] ?? SlotWatch()
        let done = w.see(slots(json), at: Date().timeIntervalSince1970)
        if counting { done.forEach { record($0, model) } }
        watches[key] = w
        return w
    }

    func look() -> [Other] {
        var out: [Other] = []
        let ollama = "http://127.0.0.1:\(config.ollamaPort ?? 11434)"
        if let loaded = ollamaLoaded(parsed(page(ollama + "/api/ps")) as? [String: Any]), let first = loaded.first {
            var o = Other(engine: "Ollama", model: first.model, memory: first.memory, unload: Unload(url: ollama + "/api/generate", body: ["model": first.model], numbers: ["keep_alive": 0]))
            let ports = ollamaRunnerPorts()
            var seen = false
            for port in ports {
                guard let w = watch("ollama\(port)", "http://127.0.0.1:\(port)", "", first.model, counting: true) else { continue }
                seen = true
                if w.busy { o.phase = w.reading ? .reading : .writing }
                if w.speed > 0 { o.speed = w.speed }
            }
            // No slots to look at: the unload time moves while a request is running
            if !seen, let old = expires[first.model], old != first.expires { o.phase = .working }
            expires[first.model] = first.expires
            out.append(o)
        }
        for port in config.llamaPort.map({ [$0] }) ?? [8080, 9931] {
            let base = "http://127.0.0.1:\(port)"
            guard let found = llamaModels(parsed(page(base + "/v1/models")) as? [String: Any]) else { continue }
            for id in found.ids {
                let q = found.router ? "?autoload=false&model=" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? id) : ""
                let key = "llama\(port) \(id)"
                let m = page(base + "/metrics" + q).map(metrics) ?? [:]
                // Running totals are exact; the slots are the fallback when metrics are switched off
                if !m.isEmpty, let old = totals[key], let a = added(from: old, to: m) { record(a, id) }
                if !m.isEmpty { totals[key] = m }
                let w = watch(key, base, q, id, counting: m.isEmpty)
                var o = Other(engine: "llama.cpp", model: id, unload: found.router ? Unload(url: base + "/models/unload", body: ["model": id]) : nil)
                if let w, w.busy { o.phase = w.reading ? .reading : .writing }
                o.speed = w?.speed ?? 0
                out.append(o)
            }
        }
        let studio = "http://127.0.0.1:\(config.lmStudioPort ?? 1234)/api/v1/models"
        if let loaded = lmStudioLoaded(parsed(page(studio)) as? [String: Any]), let first = loaded.first {
            out.append(Other(engine: "LM Studio", model: first.model, memory: first.memory, unload: first.instance.isEmpty ? nil : Unload(url: studio + "/unload", body: ["instance_id": first.instance])))
        }
        if changed {
            changed = false
            try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
            try? JSONEncoder().encode(history).write(to: URL(fileURLWithPath: historyFile), options: .atomic)
        }
        return out
    }
}

func tail(_ path: String, _ bytes: UInt64 = 16000) -> [Substring] {
    guard let f = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? f.close() }
    let size = (try? f.seekToEnd()) ?? 0
    try? f.seek(toOffset: size > bytes ? size - bytes : 0)
    return String(decoding: (try? f.readToEnd()) ?? Data(), as: UTF8.self).split(separator: "\n")
}

var made: [String: NSRegularExpression] = [:]
func pick(_ line: Substring, _ pattern: String) -> String? {
    if made[pattern] == nil { made[pattern] = try? NSRegularExpression(pattern: pattern) }
    let s = String(line)
    guard let m = made[pattern]?.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)), let r = Range(m.range(at: 1), in: s) else { return nil }
    return String(s[r]).replacingOccurrences(of: ",", with: "")
}

let omlxUsage = home + "/.omlx/usage.sqlite3"
let magnitudeUsage = home + "/.magnitude/serving-usage.sqlite"

final class Collector {
    var prices = Prices(), began: Date?, wasBusy = false, saved = Totals(), order: [String] = []
    var counted = Date.distantPast, looked = Date.distantPast, tried = Date.distantPast, asked = ""
    let ledger = CloudLedger.standard(), cloudQueue = DispatchQueue(label: "localume.cloud", qos: .utility)
    var cloudRecords: [Record]?, cloudPrices: Set<String> = [], cloudTotals: Totals?, cloudOrder: [String] = [], cloudKey = ""
    var localPrices: Set<String> = [], pricedAs: [String: String] = [:]
    let others = Others()
    var locals: [LocalModel] = [], matches: [String: String] = [:], extra = 0.0, last = Date(), stopped = Date()
    var speeds: [String: Double] = [:], good: [String: [Record]] = [:]
    let asker = ClaudeAsker(file: claudeFile)
    private var pace = Pace()
    private var claude: [Limit] = [], claudeAt = Date.distantPast, toolOf: [String: String] = [:], watched = false
    let once: Bool   // one look for --text and --render, so wait for the prices
    private let lock = NSLock(); private var arrived: Prices?, downloading = false
    private var scanned: [Record]?, scanning = false   // scanned: a finished look at the cloud logs, waiting to be picked up
    init(once: Bool = false) { self.once = once; if let d = FileManager.default.contents(atPath: priceFile), let p = try? JSONDecoder().decode(Prices.self, from: d) { prices = p } }

    var wanted: Set<String> { localPrices.union(cloudPrices) }

    var readsCloud: Bool { UserDefaults.standard.object(forKey: "readCloud") == nil || UserDefaults.standard.bool(forKey: "readCloud") }

    /// Looks through the Codex and Claude Code logs in the background, as the first time can take a while.
    func lookAtCloud() {
        guard readsCloud else { cloudRecords = nil; return }
        if once { if let r = ledger.scan(), ledger.found { use(r) }; return }
        lock.lock(); let busy = scanning; scanning = true; lock.unlock()
        if busy { return }
        cloudQueue.async {
            let r = self.ledger.scan(), found = self.ledger.found
            self.lock.lock(); if found, let r { self.scanned = r }; self.scanning = false; self.lock.unlock()
        }
    }
    /// Takes over a finished look. The first one is counted straight away.
    func pickUp() {
        lock.lock(); let new = scanned; scanned = nil; lock.unlock()
        guard let new, readsCloud else { return }
        if cloudRecords == nil { counted = .distantPast }
        use(new)
    }
    private func use(_ records: [Record]) {
        cloudRecords = records
        cloudPrices = Set(Set(records.map(\.model)).compactMap(cloudPriceID))
    }

    /// Claude Code's limits as it last saved them. If they are old and wanted, it is asked for new ones.
    func claudeNow() -> [Limit] {
        guard readsCloud else { return [] }
        let at = modified(claudeFile), d = UserDefaults.standard
        if at != claudeAt, let new = claudeLimits(FileManager.default.contents(atPath: claudeFile)) { claude = new; claudeAt = at }
        if !once, ledger.seenTools.contains("Claude Code") {
            let used = ledger.claudeUsed.timeIntervalSince1970 > claude.map(\.at).max() ?? 0
            asker.ask(claude, looking: panelOpen, needed: used && (d.bool(forKey: "notifyLimits") || d.string(forKey: "barShows") == "limit"))
        }
        return claude
    }
    func cloudPriceID(_ model: String) -> String? { rule(model, rules)?.price ?? cloudPrice(model) }

    /// Public price lists, once a day; nothing about you is sent. Fetched in the background so a slow connection can't freeze the panel.
    func refreshPrices() {
        lock.lock(); let new = arrived, busy = downloading; arrived = nil; lock.unlock()
        if let new { prices = new; counted = .distantPast }
        if busy { return }
        let money = currency, wanted = wanted, ask = money + wanted.sorted().joined(separator: " ")
        let stale = Date().timeIntervalSince1970 - prices.at > 86400 || prices.currency != money || !wanted.isSubset(of: Set(prices.list.keys).union(prices.unknown ?? []))
        guard stale, asked != ask || Date().timeIntervalSince(tried) > 1800 else { return }
        tried = Date(); asked = ask
        let old = prices
        if once { if let p = Self.download(old, wanted, money) { prices = p }; return }
        lock.lock(); downloading = true; lock.unlock()
        DispatchQueue.global(qos: .utility).async {
            let p = Self.download(old, wanted, money)
            self.lock.lock(); self.arrived = p; self.downloading = false; self.lock.unlock()
        }
    }

    static func download(_ old: Prices, _ wanted: Set<String>, _ currency: String) -> Prices? {
        guard let all = fetch("https://openrouter.ai/api/v1/models", 15)?["data"] as? [[String: Any]] else { return nil }
        var p = old
        for x in all {
            guard let id = x["id"] as? String, wanted.contains(id), let price = x["pricing"] as? [String: Any] else { continue }
            func v(_ n: String) -> Double? { (price[n] as? String).flatMap(Double.init) }
            if let i = v("prompt"), let o = v("completion") { p.list[id] = Price(i: i, o: o, c: v("input_cache_read") ?? i, w: v("input_cache_write")) }
        }
        let listed = Set(all.compactMap { $0["id"] as? String })
        p.unknown = wanted.subtracting(listed).sorted()
        if currency == "USD" { p.rate = 1; p.currency = "USD" }
        else if let r = (fetch("https://api.frankfurter.dev/v1/latest?base=USD&symbols=\(currency)", 10)?["rates"] as? [String: Any])?[currency] as? Double { p.rate = r; p.currency = currency }
        else { p.rate = 1; p.currency = "USD" }   // no exchange rate: show dollars, not wrong numbers
        p.at = Date().timeIntervalSince1970
        try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        try? JSONEncoder().encode(p).write(to: URL(fileURLWithPath: priceFile))
        return p
    }

    /// A database that can't be read keeps its last good figures and never holds up the others.
    func records() -> [Record] {
        var all: [Record] = others.history
        for (path, sql) in [
            (omlxUsage, "select timestamp_hour,model_id,prompt_tokens,cached_tokens,completion_tokens,requests,generation_seconds from model_usage_hourly"),
            (magnitudeUsage, "select completed_at/1000,model,ifnull(input,0),ifnull(cached,0),ifnull(output,0),1,ifnull(generation_ms,0)/1000.0 from usage")
        ] where FileManager.default.fileExists(atPath: path) {
            if let r = rows(path, sql) {
                good[path] = r.compactMap { r in
                    guard r.count == 7, let t = Double(r[0]) else { return nil }
                    let n = { (i: Int) in Double(r[i]) ?? 0 }
                    return Record(time: t, model: r[1], input: n(2), cached: n(3), output: n(4), requests: n(5), seconds: n(6))
                }
            }
            all += good[path] ?? []
        }
        return all
    }

    private func cost(_ r: Record, _ id: String?) -> Double? {
        id.flatMap { prices.list[$0] }.map { $0.cost(r) * prices.rate }
    }

    /// The whole history as a spreadsheet.
    func export() -> String {
        let fallback = config.compareModel, rules = rules
        return csv([("Local", records(), { modelName($0.model, rules) }, { self.cost($0, equivalent($0.model, rules, fallback: fallback)?.id) }),
                    ("Cloud", cloudRecords ?? [], { rule($0.model, rules)?.name ?? cloudName($0.model) }, { self.cost($0, self.cloudPriceID($0.model)) })], currency: prices.currency)
    }

    /// Everything that could take over: what the engines offer, by the names used here and with how much each was used. Asks the engines, so not on the main queue.
    static func stands(_ locals: [LocalModel], _ totals: Totals) -> [Stand] {
        func get(_ url: String) -> [String: Any]? { parsed(page(url)) as? [String: Any] }
        let omlx = omlxAddress(), ollama = "http://127.0.0.1:\(config.ollamaPort ?? 11434)", studio = "http://127.0.0.1:\(config.lmStudioPort ?? 1234)"
        var all = omlxStands(fetch(omlx.url + "/v1/models/status", 1, key: omlx.key), url: omlx.url, key: omlx.key)
        if let live = get(ollama + "/api/ps") { all += ollamaStands(loaded: live, all: get(ollama + "/api/tags"), url: ollama) }
        all += lmStudioStands(get(studio + "/api/v1/models"), url: studio)
        for port in config.llamaPort.map({ [$0] }) ?? [8080, 9931] {
            let base = "http://127.0.0.1:\(port)"
            guard let found = llamaModels(get(base + "/v1/models")) else { continue }
            let room = ((get(base + "/props")?["default_generation_settings"] as? [String: Any])?["n_ctx"] as? NSNumber)?.doubleValue
            all += found.ids.map { Stand(engine: "llama.cpp", id: $0, name: $0, url: base, context: found.router ? nil : room, loaded: true) }
        }
        let known = Set(locals.map(\.id))
        return bestStands(all.map { var s = $0; s.name = modelName(s.id, rules); s.used = known.contains(s.id) ? totals.models[2][s.name]?.total ?? 0 : 0; return s })
    }

    func count() {
        let all = records(), rules = rules
        let models = Set(all.map(\.model)), match = Dictionary(uniqueKeysWithValues: models.map { ($0, equivalent($0, rules, fallback: config.compareModel)) })
        localPrices = Set(match.values.compactMap { $0?.id })
        pricedAs = match.reduce(into: [:]) { if let e = $1.value { $0[modelName($1.key, rules)] = e.name } }
        locals = models.map { id in LocalModel(id: id, name: modelName(id, rules), match: match[id].flatMap { $0 }?.name ?? "", uncensored: isUncensored(id, rules)) }.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
        matches = match.compactMapValues { $0?.id }
        let before = saved.usage[2].output
        saved = aggregate(all, rules: rules) { cost($0, match[$0.model].flatMap { $0 }?.id) }
        order = Self.ranked(saved)
        if saved.usage[2].output != before { extra = 0 }   // the real figures have arrived
        // The cloud history can be long, so add it up only when something in it, the prices or the hour changed
        guard let cloud = cloudRecords else { cloudTotals = nil; cloudKey = ""; return }
        let u = cloud.reduce(into: Usage()) { $0.input += $1.input; $0.output += $1.output }
        let key = "\(cloud.count) \(u.total) \(prices.at) \(prices.currency) \(Int(Date().timeIntervalSince1970 / 900))"
        if key == cloudKey { return }
        cloudKey = key
        cloudTotals = aggregate(cloud, name: { rule($0, rules)?.name ?? cloudName($0) }) { cost($0, self.cloudPriceID($0.model)) }
        cloudOrder = Self.ranked(cloudTotals!)
        toolOf = Set(cloud.map(\.model)).reduce(into: [:]) { $0[rule($1, rules)?.name ?? cloudName($1)] = cloudTool($1) }
    }

    /// Colours follow all-time tokens, so a model keeps its colour across Today, 7 Days and All
    static func ranked(_ t: Totals) -> [String] {
        var sum: [String: Double] = [:]
        for b in t.series[2] { sum.merge(b.models, uniquingKeysWith: +) }
        return sum.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
    }

    func tasks() -> [String] {   // optional: shown only if Hermes or T3 Code is installed
        let now = Date().timeIntervalSince1970
        var out = (rows(home + "/.hermes/state.db", "select coalesce(s.title,''),s.source from session_turn_leases l left join sessions s on s.id=l.conversation_id where l.expires_at>\(now) limit 3") ?? []).map { r -> String in
            let from = r[1] == "cron" ? "Scheduled job" : "Hermes"
            return r[0].isEmpty ? from : "\(from): \(r[0])"
        }
        out += (rows(home + "/.t3/userdata/statev2.sqlite", "select t.title, exists(select 1 from orchestration_v2_projection_runtime_requests q where q.thread_id=r.thread_id and q.status='pending') from orchestration_v2_projection_runs r join orchestration_v2_projection_threads t on t.thread_id=r.thread_id where r.status in ('preparing','starting','running','waiting') and t.deleted_at is null order by 2 limit 4") ?? []).map { ($0[1] == "1" ? "Needs your OK · T3 Code: " : "T3 Code: ") + ($0[0].isEmpty ? "untitled" : $0[0]) }
        return out
    }

    func magnitudeRunning() -> Bool {
        guard FileManager.default.fileExists(atPath: magnitudeUsage) else { return false }
        return ps("comm").filter { $0.hasSuffix("/magnitude-inference") }.count > 1
    }

    func snap() -> Snap {
        if Settings.shared.reload() { counted = .distantPast; cloudKey = "" }
        // Nobody is looking most of the time, so most of the time there is little to do. Opening the panel brings everything up to date
        if panelOpen != watched { watched = panelOpen; if watched { looked = .distantPast; counted = .distantPast } }
        let pause = watched ? 12.0 : 60.0
        if Date().timeIntervalSince(looked) > (watched ? 5 : 30) { looked = Date(); lookAtCloud() }
        pickUp()
        if once { count() }   // to know which prices to fetch
        refreshPrices()
        let engine = omlxAddress()
        var s = Snap(), id = "", magnitude = false
        if let st = fetch(engine.url + "/api/status", key: engine.key), st["loaded_models"] != nil {
            s.phase = .empty
            let active = st["active_requests"] as? Int ?? 0
            s.waiting = st["waiting_requests"] as? Int ?? 0
            id = (st["loaded_models"] as? [String])?.first ?? ""
            if !id.isEmpty { s.phase = active > 0 ? .writing : .idle; s.memory = (st["model_memory_used"] as? Double ?? 0) / 1_073_741_824 }
            else if (st["models_loading"] as? Int ?? 0) > 0 {
                s.phase = .loading
                let all = fetch(engine.url + "/v1/models/status", key: engine.key)?["models"] as? [[String: Any]]
                id = all?.first { $0["is_loading"] as? Bool == true }?["id"] as? String ?? ""
            }
        }
        if s.phase == .empty || s.phase == .off {
            let live = ((try? FileManager.default.contentsOfDirectory(atPath: home + "/.hermes/plugin-data/one-model")) ?? []).contains { $0.hasPrefix("deepseek-") && $0.hasSuffix(".live") }
            let up = magnitudeRunning()
            if up || live {
                magnitude = true
                id = rows(magnitudeUsage, "select model from usage where model!='unknown' order by completed_at desc limit 1")?.first?.first ?? ""
                s.memory = up ? config.magnitudeMemoryGB ?? 0 : 0
                s.phase = up ? (live ? .working : .idle) : .loading
                if let r = rows(magnitudeUsage, "select output,generation_ms,first_token_ms from usage where output>=20 and generation_ms>0 order by completed_at desc limit 1")?.first {
                    s.lastOut = Double(r[0]) ?? 0; s.speed = s.lastOut / ((Double(r[1]) ?? 1) / 1000); s.firstToken = (Double(r[2]) ?? 0) / 1000
                }
            }
        }
        if !magnitude, !id.isEmpty, s.phase != .loading { s.unload = Unload(url: engine.url + "/v1/models/\(escaped(id))/unload", key: engine.key) }
        if magnitude { s.engine = "Magnitude" } else if s.phase != .off { s.engine = servedBySplash(id, processes: processes()) ? "Splash" : "oMLX" }
        // Ollama, llama.cpp and LM Studio: show a busy one over an idle engine, and a loaded one over nothing
        let found = others.look()
        let vacant = s.phase == .off || s.phase == .empty
        if let o = found.first(where: { $0.phase != .idle && !s.busy }) ?? (vacant ? found.first : nil) {
            s.phase = o.phase; s.engine = o.engine; id = o.model; s.unload = o.unload; s.memory = o.memory / 1_073_741_824; s.waiting = 0
            if o.speed > 0 { speeds[o.engine] = o.speed }
            s.speed = speeds[o.engine] ?? 0; s.lastOut = s.speed > 0 ? 1 : 0; s.firstToken = -1
            magnitude = true   // its oMLX log, if any, is about something else
        }
        // Speed of the last answer, and whether oMLX is still reading the prompt (from its per-model log, if there is one)
        let dir = home + "/.omlx/logs/splash/"
        if !magnitude, !id.isEmpty, let file = (try? FileManager.default.contentsOfDirectory(atPath: dir))?
            .filter({ $0.hasSuffix(".log") && $0.contains(id) })
            .max(by: { modified(dir + $0) < modified(dir + $1) }) {
            var open: [String: Bool] = [:]
            for l in tail(dir + file) {
                if l.contains(" Loading · ") { open = [:] }
                else if l.contains("Started · request"), let n = pick(l, "request ([0-9,]+)") { open[n] = false }
                else if l.contains("TTFT of request"), let n = pick(l, "request ([0-9,]+)") { if open[n] != nil { open[n] = true } }
                else if l.contains(" · request"), let n = pick(l, "request ([0-9,]+)") {
                    open[n] = nil
                    if l.contains("Done · "), let v = pick(l, "([0-9.,]+) tok/s").flatMap(Double.init), let o = pick(l, "output ([0-9,]+)").flatMap(Double.init), o >= 20 {
                        s.speed = v; s.lastOut = o; s.firstToken = pick(l, "TTFT ([0-9.,]+)s").flatMap(Double.init) ?? 0
                    }
                }
            }
            if s.phase == .writing, !open.isEmpty, !open.values.contains(true) { s.phase = .reading }
        }
        s.model = modelName(id, rules); s.uncensored = isUncensored(id, rules)
        s.tasks = tasks().filter { s.busy || $0.hasPrefix("Needs") }
        if s.busy != wasBusy {
            began = s.busy ? Date() : nil
            if !s.busy { stopped = Date(); counted = min(counted, Date() - pause + 2) }   // count soon: the engine needs a moment to save
        }
        if !s.busy, extra > 0, Date().timeIntervalSince(stopped) > 30 { extra = 0 }   // the engine saved nothing
        wasBusy = s.busy; s.since = began
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 { s.freeRAM = Int(level) }
        if Date().timeIntervalSince(counted) > pause { counted = Date(); count() }
        // While it writes, count what that is worth; the exact figures replace it once the engine has saved them
        let gap = min(5, Date().timeIntervalSince(last)); last = Date()
        if !id.isEmpty, matches[id] == nil, let m = equivalent(id, rules, fallback: config.compareModel)?.id { matches[id] = m; localPrices.insert(m) }   // its first answer
        if s.phase == .writing, s.speed > 0, let p = matches[id].flatMap({ prices.list[$0] }) { extra += gap * s.speed * p.o * prices.rate }
        s.extra = extra; s.id = id; s.locals = locals
        s.limits = claudeNow()
        if cloudRecords != nil { s.limits += ledger.seenLimits; s.tools = ledger.seenTools; s.toolOf = toolOf }
        let time = Date().timeIntervalSince1970
        s.limits = s.limits.map { $0.now(time) }
        pace.see(s.limits)
        s.ends = s.limits.reduce(into: [:]) { $0[$1.name] = runsOut($1, before: pace.before($1), at: time) }
        s.totals = saved; s.order = order; s.cloud = cloudTotals; s.cloudOrder = cloudOrder; s.pricedAs = pricedAs; s.rate = prices.rate; s.money = prices.currency
        return s
    }
}

func modified(_ path: String) -> Date { (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast }

let claudeFile = (ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"] ?? home) + "/.claude.json"

var panelOpen = false   // set by the panel, read by the loop below

final class Store: ObservableObject {
    @Published var s = Snap()
    @Published var unloading = false
    let c = Collector(), q = DispatchQueue(label: "localume")
    private var alerts = UserDefaults.standard.data(forKey: "alerts").flatMap { try? JSONDecoder().decode(Alerts.self, from: $0) } ?? Alerts()
    func start() { q.async { self.loop() } }
    func loop() {
        let n = c.snap()
        notify(n)
        DispatchQueue.main.async {
            if self.s != n { self.s = n }   // the same again needs no redrawing
            if panelOpen { self.seek() }
        }
        let again = DispatchWorkItem { [weak self] in self?.loop() }
        next = again
        q.asyncAfter(deadline: .now() + (panelOpen ? 1 : n.busy ? 2 : 3), execute: again)
    }
    private var next: DispatchWorkItem?
    /// Looks now instead of at the next turn.
    func wake() { q.async { self.next?.cancel(); self.loop() } }

    // MARK: Carrying on here

    /// What you could carry on with, and on which model.
    struct Takeover: Equatable { var work: [Work] = [], model: Stand?, claude = "", looked = false }
    @Published var takeover = Takeover()
    private let side = DispatchQueue(label: "localume.takeover", qos: .userInitiated)
    private var sought = Date.distantPast
    /// Looks up recent projects and local models, while the panel is open.
    func seek() {
        guard c.readsCloud, Date().timeIntervalSince(sought) > 15 else { return }
        sought = Date()
        let logs = c.ledger.seenLogs, locals = s.locals, totals = s.totals
        side.async {
            let t = Takeover(work: recentWork(logs, home: home), model: Collector.stands(locals, totals).first, claude: claudeCommands().first ?? "", looked: true)
            DispatchQueue.main.async { if t != self.takeover { self.takeover = t } }
        }
    }
    /// Opens the project in Claude Code on the local model, in a new Terminal window. wait: the limit to tell you about when it is back.
    func carryOn(_ w: Work, wait: Limit?) {
        let t = takeover
        guard let m = t.model, !t.claude.isEmpty else { return }
        if m.engine != "Ollama", let room = m.context, room < leastContext {
            return say("\(m.name) needs more room", "\(m.engine) gives it \(Int(room / 1024))K tokens of context, and Claude Code needs at least 64K. Raise the context length in \(m.engine), load the model again, then try once more.")
        }
        side.async {
            do {
                let folder = supportDir + "/start", mark = UUID().uuidString.prefix(8), note = folder + "/\(mark).txt", script = folder + "/\(w.project.replacingOccurrences(of: "/", with: "-")) \(mark).command"
                let files = FileManager.default
                try? files.removeItem(atPath: folder)   // whatever never got to run
                try files.createDirectory(atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let text = handover(w, lastWords(w.file, codex: w.tool == "Codex"))
                guard files.createFile(atPath: note, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]),
                      files.createFile(atPath: script, contents: Data(startScript(claude: t.claude, folder: w.folder, model: m, message: note).utf8), attributes: [.posixPermissions: 0o700]) else { throw CocoaError(.fileWriteUnknown) }
                DispatchQueue.main.async {
                    if !openScript(URL(fileURLWithPath: script)) { try? files.removeItem(atPath: folder); return say("Terminal couldn't be opened", "Nothing has changed.") }
                    if let wait, let r = wait.resets { UserDefaults.standard.set(["tool": wait.tool, "resets": r], forKey: "cameFrom"); Notifier.allow { _ in } }
                }
            } catch { DispatchQueue.main.async { say("It couldn't be started", error.localizedDescription) } }
        }
    }
    /// Once the plan you came from is back, says so, whether or not notifications are on: you asked for it by carrying on here.
    private func back(at time: Double) -> [Notice] {
        guard let d = UserDefaults.standard.dictionary(forKey: "cameFrom"), let tool = d["tool"] as? String, let r = d["resets"] as? Double, r <= time else { return [] }
        UserDefaults.standard.removeObject(forKey: "cameFrom")
        return time - r < 43200 ? [Notice(title: "\(tool) is back", body: "Your limit has reset, so you can switch back from your local model.")] : []
    }

    private func notify(_ n: Snap) {
        let time = Date().timeIntervalSince1970, old = alerts.told.mapValues(\.level)
        for x in back(at: time) { Notifier.send(x) }
        // Followed even while notifications are off, so switching them on doesn't bring up old news
        let limits = alerts.limits(n.limits, at: time), done = alerts.work(busy: n.busy, model: n.model, at: time), asks = alerts.questions(n.tasks.filter { $0.hasPrefix("Needs") })
        if old != alerts.told.mapValues(\.level) { UserDefaults.standard.set(try? JSONEncoder().encode(alerts), forKey: "alerts") }
        for x in (wants("notifyLimits") ? limits : []) + (wants("notifyDone") ? done + asks : []) { Notifier.send(x) }
    }
    private func wants(_ key: String) -> Bool { UserDefaults.standard.bool(forKey: key) }

    /// Frees the memory the model is using. It loads again by itself the next time it is asked something.
    func unload() {
        guard let u = s.unload, !s.busy, !unloading else { return }
        unloading = true
        q.async {
            let ok = send(u), n = self.c.snap()
            DispatchQueue.main.async {
                self.unloading = false; self.s = n
                if !ok { say("The model couldn't be unloaded", "\(n.engine.isEmpty ? "The engine" : n.engine) didn't accept the request. Nothing has changed.") }
            }
        }
    }
    func edit(_ id: String, name: String?, equivalent: String?, uncensored: Bool?) {
        guard !Settings.shared.broken else { return say("The settings file has a mistake in it", "Fix it first, so nothing in it is lost. You'll find it under Advanced in Settings.") }
        do { try Settings.shared.save(edited(config, id, name: name, equivalent: equivalent, uncensored: uncensored)) }
        catch { return say("The change couldn't be saved", error.localizedDescription) }
        q.async { let n = self.c.snap(); DispatchQueue.main.async { self.s = n } }
    }
    func export(_ done: @escaping (String) -> Void) { q.async { let t = self.c.export(); DispatchQueue.main.async { done(t) } } }
}

var openScript: (URL) -> Bool = { NSWorkspace.shared.open($0) }   // the tests only look at it

func say(_ title: String, _ text: String) {
    let a = NSAlert(); a.messageText = title; a.informativeText = text
    NSApp.activate(ignoringOtherApps: true); a.runModal()
}

enum Notifier {
    static var send: (Notice) -> Void = { n in
        let c = UNMutableNotificationContent(); c.title = n.title; c.body = n.body; c.sound = .default
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
    /// Asks the first time; afterwards says what was decided.
    static func allow(_ done: @escaping (Bool) -> Void) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { ok, _ in DispatchQueue.main.async { done(ok) } }
    }
}

// MARK: - Updating

let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
let repository = Bundle.main.infoDictionary?["LocalumeRepository"] as? String ?? ""

/// Starts the app again once this copy has gone. Quit straight after calling it.
func reopen(_ app: URL) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-c", "sleep 2; /usr/bin/open \"$0\"", app.path]
    try p.run()
}

@MainActor final class Updater: ObservableObject {
    @Published var status = ""
    @Published var available: Release? = nil
    @Published var busy = false
    static let shared = Updater()
    private var last: Date?, timer: Timer?

    private func latest() async throws -> Release {
        guard let url = URL(string: "https://api.github.com/repos/\(repository)/releases/latest") else { throw UpdateError("Updates aren't set up.") }
        return try release(from: try await download(url))
    }

    /// Looks every hour whether the daily check is due, so sleep doesn't put it off by a day.
    func startDaily() {
        guard timer == nil, !repository.isEmpty else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { _ in Task { @MainActor in await Updater.shared.quietCheck() } }
        Task { await quietCheck() }
    }

    /// Says nothing unless there is a new version. After a failure it tries again within the hour.
    func quietCheck() async {
        guard UserDefaults.standard.object(forKey: "autoCheck") as? Bool ?? true, !busy, checkDue(last: last, now: Date()) else { return }
        guard let new = try? await latest(), !busy else { return }
        last = Date()
        if isNewer(new.version, than: appVersion) { available = new; status = "Version \(new.version) is available" }
    }

    func check() {
        busy = true; status = "Checking…"; available = nil
        Task {
            do {
                let latest = try await latest()
                last = Date()
                if isNewer(latest.version, than: appVersion) { available = latest; status = "Version \(latest.version) is available" }
                else { status = "You have the latest version" }
            } catch { status = error.localizedDescription }
            busy = false
        }
    }

    func update() {
        guard let latest = available else { return }
        busy = true
        let app = Bundle.main.bundleURL
        Task.detached {   // building takes a while; keep the panel responsive
            do {
                try await install(latest, over: app, repository: repository) { step in Task { @MainActor in self.status = step } }
                try reopen(app)
                await NSApp.terminate(nil)
            } catch {
                await MainActor.run { self.status = error.localizedDescription; self.busy = false }
            }
        }
    }
}

// MARK: - App

struct LocalumeApp: App {
    @StateObject var store = Store()
    init() { NSApplication.shared.setActivationPolicy(.accessory); MainActor.assumeIsolated { Updater.shared.startDaily() } }
    var body: some Scene {
        MenuBarExtra { Live(store: store) } label: { Bar(store: store) }.menuBarExtraStyle(.window)
    }
}

/// The panel, following the store.
struct Live: View { @ObservedObject var store: Store; var body: some View { Panel(s: store.s, store: store, takeover: store.takeover) } }

/// The menu bar icon while a model works: a small wave, quicker when it writes quicker.
final class Wave: ObservableObject {
    @Published var frame = 0
    private var timer: Timer?, gap = 0.0
    static let frames: [NSImage] = (0..<8).map { f in
        let image = NSImage(size: NSSize(width: 17, height: 14), flipped: false) { _ in
            for i in 0..<5 {
                let h = 3 + 9 * pow(sin(Double(f) / 8 * 2 * .pi + Double(i) * 1.1) * 0.5 + 0.5, 1.3)
                NSColor.black.setFill(); NSBezierPath(roundedRect: NSRect(x: 1 + Double(i) * 3.2, y: 7 - h / 2, width: 2, height: h), xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = true; return image
    }
    func run(_ busy: Bool, speed: Double) {
        let wanted = busy && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? min(0.6, max(0.3, 15 / max(1, speed))) : 0
        if wanted == 0 ? gap == 0 : gap > 0 && abs(wanted - gap) < 0.1 { return }
        timer?.invalidate(); timer = nil; gap = wanted
        if wanted > 0 { timer = Timer.scheduledTimer(withTimeInterval: wanted, repeats: true) { [weak self] _ in guard let self else { return }; self.frame = (self.frame + 1) % Self.frames.count } }
    }
}

struct Bar: View {
    @ObservedObject var store: Store
    @StateObject var wave = Wave()
    @AppStorage("barShows") var shows = ""
    @AppStorage("welcomed") var welcomed = false
    var text: String {
        let s = store.s, m = s.model.split(separator: " ").first.map { String($0.prefix(14)) } ?? ""
        switch barChoice(shows) {
        case "icon": return ""
        case "tokens": return short(s.totals.usage[0].total + (s.cloud?.usage[0].total ?? 0))
        case "saved": return money(s.totals.usage[2].cost + s.extra, s.money)
        case "limit": return s.limits.max { $0.used < $1.used }.map { "\(Int($0.used.rounded()))%" } ?? ""
        default: break
        }
        switch s.phase {
        case .writing: return s.speed > 0 ? "\(m) \(Int(s.speed)) t/s" : "\(m) writing"
        case .working: return "\(m) working"
        case .reading: return "\(m) reading"
        case .loading: return "\(m) loading"
        case .idle: return m
        case .empty, .off: return ""
        }
    }
    var body: some View {
        HStack(spacing: 4) {
            if store.s.busy { Image(nsImage: Wave.frames[wave.frame]) } else { Image(systemName: "cpu") }
            if !text.isEmpty { Text(text).monospacedDigit() }
        }
        .accessibilityLabel("Localume " + text)
        .onAppear {
            store.start()
            // Once, and not for people who used it before there was a welcome
            if !welcomed, !["period", "source", "showBarText", "autoCheck"].contains(where: { UserDefaults.standard.object(forKey: $0) != nil }) { Windows.show(.welcome, store) }
            welcomed = true
        }
        .onChange(of: store.s.busy) { wave.run(store.s.busy, speed: store.s.speed) }
        .onChange(of: store.s.speed) { wave.run(store.s.busy, speed: store.s.speed) }
    }
}

/// Made-up figures for screenshots, so nothing personal ends up in them.
func demo() -> Snap {
    let now = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: Date())!
    var records: [Record] = []
    for day in 0..<150 where day < 14 || day % 9 > 2 {
        for (i, hour) in [1, 8, 9, 11, 12, 14, 15, 16].enumerated() {
            let t = Calendar.current.date(byAdding: .day, value: -day, to: Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: now)!)!.timeIntervalSince1970
            let size = Double(6000 + (day * 7919 + i * 5417) % 30000)
            records.append(Record(time: t, model: ["Qwen4-35B", "Qwen4-35B", "Gemma4-26B", "DeepSeek-V4.1"][(i + day) % 4], input: size * 40, cached: size * 33, output: size, requests: 12, seconds: size / 62))
        }
    }
    var s = Snap(model: "Qwen 4", engine: "Ollama", phase: .writing, memory: 24, since: Date(), speed: 62, lastOut: 500, firstToken: 0.8, freeRAM: 46)
    s.totals = aggregate(records, now: now) { r in
        (r.model.hasPrefix("Gemma") ? Price(i: 2.5e-6, o: 1e-5, c: 1.25e-6) : Price(i: 5e-6, o: 2.5e-5, c: 5e-7)).cost(r)
    }
    s.pricedAs = ["Qwen 4": "Opus 4.8", "Gemma 4": "GPT-4o", "DeepSeek V4.1": "Opus 4.8"]
    s.order = ["Qwen 4", "Gemma 4", "DeepSeek V4.1"]
    let online = records.enumerated().map { n, r in Record(time: r.time, model: ["claude-opus-5-6", "gpt-6.3-astra", "claude-sonnet-5-6"][n % 3], input: r.input * 6, cached: r.input * 5.6, output: r.output * 2, requests: 30, seconds: 0, project: ["website", "notes-app", "website", "data-tools", "website"][n % 5]) }
    s.cloud = aggregate(online, now: now, name: cloudName) { r in
        (r.model.hasPrefix("gpt") ? Price(i: 8e-6, o: 4e-5, c: 4e-7) : r.model.contains("opus") ? Price(i: 4e-6, o: 2e-5, c: 2e-7) : Price(i: 2e-6, o: 1e-5, c: 1e-7)).cost(r)
    }
    s.cloudOrder = Collector.ranked(s.cloud!)
    s.toolOf = ["Opus 5.6": "Claude Code", "Sonnet 5.6": "Claude Code", "GPT-6.3 Astra": "Codex"]
    s.tools = ["Codex", "Claude Code"]; s.unload = Unload(url: "")
    let time = Date().timeIntervalSince1970
    s.limits = [Limit(tool: "Claude Code", minutes: 300, used: 62, resets: time + 6180, at: time), Limit(tool: "Claude Code", minutes: 10080, used: 38, resets: time + 2 * 86400, at: time),
                Limit(tool: "Codex", minutes: 300, used: 24, resets: time + 11400, at: time), Limit(tool: "Codex", minutes: 10080, used: 41, resets: time + 5 * 86400, at: time)]
    if CommandLine.arguments.contains("--low") { s.limits[0].used = 92 }
    s.ends = s.limits.reduce(into: [:]) { $0[$1.name] = runsOut($1, at: time) }
    s.locals = [LocalModel(id: "Qwen4-35B", name: "Qwen 4", match: "Opus 4.8", uncensored: false), LocalModel(id: "Gemma4-26B", name: "Gemma 4", match: "GPT-4o", uncensored: false)]
    return s
}

@main struct Main {
    @MainActor static func main() {
        let a = CommandLine.arguments
        func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { a.count > $0 + 1 ? a[$0 + 1] : nil } }
        if let path = value("--icon") {
            let v = Image(systemName: "waveform").font(.system(size: 400, weight: .semibold)).foregroundStyle(.white).frame(width: 824, height: 824)
                .background(LinearGradient(colors: [Color(red: 0.35, green: 0.72, blue: 1), Color(red: 0.25, green: 0.3, blue: 0.95)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 186, style: .continuous)).frame(width: 1024, height: 1024)
            write(v, to: path, scale: 1)
            return
        }
        #if TESTING
        if drive(a) { return }
        #endif
        if a.contains("--text") || a.contains("--render") {   // for bug reports and screenshots
            let s = a.contains("--demo") ? demo() : Collector(once: true).snap()
            print("\(s.model) | \(s.phase.rawValue) | \(String(format: "%.1f", s.memory)) GB | \(Int(s.speed)) tok/s | free \(s.freeRAM)%")
            for (n, u) in zip(["today", "7 days", "all"], s.totals.usage) { print(n, Int(u.input), Int(u.cached), Int(u.output), money(u.cost, s.money)) }
            if let c = s.cloud { for (n, u) in zip(["cloud today", "cloud 7 days", "cloud all"], c.usage) { print(n, Int(u.input), Int(u.cached), Int(u.output), money(u.cost, s.money)) } }
            if let path = value("--render"), let kind = value("--show").flatMap(Kind.init) {
                let store = Store(); store.s = s
                let dark = !a.contains("--light")
                write(Windows.content(kind, store).background(dark ? Color(white: 0.13) : Color(white: 0.96)).environment(\.colorScheme, dark ? .dark : .light), to: path, scale: 2)
                return
            }
            if let path = value("--render") {
                if a.contains("--update") { Updater.shared.available = Release(version: "9.9", source: URL(fileURLWithPath: "/")); Updater.shared.status = "Version 9.9 is available" }
                let dark = !a.contains("--light")
                let v = Panel(s: s, live: false, takeover: a.contains("--demo") ? Store.Takeover(work: [Work(tool: "Claude Code", folder: "", project: "website", file: "", at: 0)], model: Stand(engine: "Ollama", id: "", name: "Qwen 4", url: ""), claude: "claude") : Store.Takeover(), pourAt: value("--pour").flatMap { Double($0) }, hov: Hover(value("--hover").flatMap { Int($0) })).background(dark ? Color(white: 0.13) : Color(white: 0.96)).environment(\.colorScheme, dark ? .dark : .light)
                write(v, to: path, scale: 2)
            }
            return
        }
        LocalumeApp.main()
    }
    @MainActor static func write<V: View>(_ v: V, to path: String, scale: Double) {
        let r = ImageRenderer(content: v); r.scale = scale
        if let t = r.nsImage?.tiffRepresentation, let png = NSBitmapImageRep(data: t)?.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: path)) }
    }
}
