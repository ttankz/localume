import SwiftUI
import AppKit
import ServiceManagement

let priceFile = supportDir + "/prices.json"
let configData = FileManager.default.contents(atPath: supportDir + "/config.json")
let readConfig = configData.flatMap { try? JSONDecoder().decode(Config.self, from: $0) }
let config = readConfig ?? Config()
let configBroken = configData != nil && readConfig == nil
let rules = config.models ?? []
let compareID = config.compareModel ?? "anthropic/claude-opus-4.8"
let compareName = config.compareName ?? (config.compareModel == nil ? "Claude Opus 4.8" : compareID.split(separator: "/").last.map(String.init) ?? compareID)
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

struct Snap {
    var model = "", engine = "", uncensored = false, phase = Phase.off, memory = 0.0, since: Date? = nil, waiting = 0
    var tasks: [String] = [], speed = 0.0, lastOut = 0.0, firstToken = 0.0
    var totals = Totals(), order: [String] = [], freeRAM = 0, rate = 1.0, money = "USD"
    var busy: Bool { phase == .loading || phase == .reading || phase == .writing || phase == .working }
}

struct Price: Codable { var i: Double, o: Double, c: Double }
struct Prices: Codable { var at = 0.0, rate = 1.0, currency = "USD", list: [String: Price] = [:] }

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

/// The command line of everything running.
func processes() -> [Substring] {
    let p = Process(), pipe = Pipe()
    p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axww", "-o", "args="]; p.standardOutput = pipe
    guard (try? p.run()) != nil else { return [] }
    let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(decoding: d, as: UTF8.self).split(separator: "\n")
}

/// Ollama starts a llama.cpp server on a random port for each model; find those ports.
func ollamaRunnerPorts() -> [Int] {
    processes()
        .filter { $0.lowercased().contains("ollama") && $0.contains("llama-server") }
        .compactMap { pick($0, "--port ([0-9]+)").flatMap { Int($0) } }
}

/// One of Ollama, llama.cpp or LM Studio, as it looks right now.
struct Other { var engine: String, model: String, memory = 0.0, phase = Phase.idle, speed = 0.0 }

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
            var o = Other(engine: "Ollama", model: first.model, memory: first.memory)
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
                var o = Other(engine: "llama.cpp", model: id)
                if let w, w.busy { o.phase = w.reading ? .reading : .writing }
                o.speed = w?.speed ?? 0
                out.append(o)
            }
        }
        if let loaded = lmStudioLoaded(parsed(page("http://127.0.0.1:\(config.lmStudioPort ?? 1234)/api/v1/models")) as? [String: Any]), let first = loaded.first {
            out.append(Other(engine: "LM Studio", model: first.model, memory: first.memory))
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
    var counted = Date.distantPast, tried = Date.distantPast, asked = ""
    let others = Others()
    var speeds: [String: Double] = [:], good: [String: [Record]] = [:]
    let once: Bool   // one look for --text and --render, so wait for the prices
    private let lock = NSLock(); private var arrived: Prices?
    init(once: Bool = false) { self.once = once; if let d = FileManager.default.contents(atPath: priceFile), let p = try? JSONDecoder().decode(Prices.self, from: d) { prices = p } }

    var wanted: Set<String> { Set(rules.compactMap(\.price) + [compareID]) }

    /// Public price lists, once a day; nothing about you is sent. Fetched in the background so a slow connection can't freeze the panel.
    func refreshPrices() {
        lock.lock(); let new = arrived; arrived = nil; lock.unlock()
        if let new { prices = new; counted = .distantPast }
        let money = currency
        let stale = Date().timeIntervalSince1970 - prices.at > 86400 || prices.currency != money || !wanted.isSubset(of: Set(prices.list.keys))
        guard stale, asked != money || Date().timeIntervalSince(tried) > 1800 else { return }
        tried = Date(); asked = money
        let old = prices, wanted = wanted
        if once { if let p = Self.download(old, wanted, money) { prices = p }; return }
        DispatchQueue.global(qos: .utility).async {
            guard let p = Self.download(old, wanted, money) else { return }
            self.lock.lock(); self.arrived = p; self.lock.unlock()
        }
    }

    static func download(_ old: Prices, _ wanted: Set<String>, _ currency: String) -> Prices? {
        guard let all = fetch("https://openrouter.ai/api/v1/models", 15)?["data"] as? [[String: Any]] else { return nil }
        var p = old
        for x in all {
            guard let id = x["id"] as? String, wanted.contains(id), let price = x["pricing"] as? [String: Any] else { continue }
            func v(_ n: String) -> Double? { (price[n] as? String).flatMap(Double.init) }
            if let i = v("prompt"), let o = v("completion") { p.list[id] = Price(i: i, o: o, c: v("input_cache_read") ?? i) }
        }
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

    func count() {
        let all = records()
        func cost(_ r: Record, _ id: String?) -> Double? {
            guard let id, let p = prices.list[id] else { return nil }
            let cached = min(r.cached, r.input)
            return ((r.input - cached) * p.i + cached * p.c + r.output * p.o) * prices.rate
        }
        saved = aggregate(all, rules: rules) { (cost($0, rule($0.model, rules)?.price), cost($0, compareID) ?? 0) }
        // Colours follow all-time tokens, so a model keeps its colour across Today, 7 Days and All
        var sum: [String: Double] = [:]
        for b in saved.series[2] { sum.merge(b.models, uniquingKeysWith: +) }
        order = sum.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.map(\.key)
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
        let p = Process(), pipe = Pipe()
        p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-axo", "comm="]; p.standardOutput = pipe
        guard (try? p.run()) != nil else { return false }
        let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self).split(separator: "\n").filter { $0.hasSuffix("/magnitude-inference") }.count > 1
    }

    func snap() -> Snap {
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
        if magnitude { s.engine = "Magnitude" } else if s.phase != .off { s.engine = servedBySplash(id, processes: processes()) ? "Splash" : "oMLX" }
        // Ollama, llama.cpp and LM Studio: show a busy one over an idle engine, and a loaded one over nothing
        let found = others.look()
        let vacant = s.phase == .off || s.phase == .empty
        if let o = found.first(where: { $0.phase != .idle && !s.busy }) ?? (vacant ? found.first : nil) {
            s.phase = o.phase; s.engine = o.engine; id = o.model; s.memory = o.memory / 1_073_741_824; s.waiting = 0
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
        if s.busy != wasBusy { began = s.busy ? Date() : nil }
        wasBusy = s.busy; s.since = began
        var level: Int32 = 0, size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_level", &level, &size, nil, 0) == 0 { s.freeRAM = Int(level) }
        if Date().timeIntervalSince(counted) > 12 { counted = Date(); count() }
        s.totals = saved; s.order = order; s.rate = prices.rate; s.money = prices.currency
        return s
    }
}

func modified(_ path: String) -> Date { (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date ?? .distantPast }

var panelOpen = false   // set by the panel, read by the loop below

final class Store: ObservableObject {
    @Published var s = Snap()
    let c = Collector(), q = DispatchQueue(label: "localume")
    func start() { q.async { self.loop() } }
    func loop() {
        let n = c.snap()
        DispatchQueue.main.async { self.s = n }
        q.asyncAfter(deadline: .now() + (n.busy || panelOpen ? 1 : 3)) { self.loop() }
    }
}

// MARK: - Views

func short(_ n: Double) -> String {
    n >= 999_950_000 ? String(format: "%.2fB", n / 1e9) : n >= 999_950 ? String(format: "%.1fM", n / 1e6) : n >= 1e3 ? String(format: "%.1fK", n / 1e3) : String(Int(n))
}
func money(_ v: Double, _ code: String) -> String {
    let style = FloatingPointFormatStyle<Double>.Currency(code: code).presentation(.narrow)
    if v > 0 && v < 0.01 { return "<" + 0.01.formatted(style) }
    return v >= 1000 ? v.formatted(style.precision(.fractionLength(0))) : v.formatted(style)
}
func axis(_ n: Double) -> String { n >= 1e9 ? String(format: "%gB", n / 1e9) : n >= 1e6 ? String(format: "%gM", n / 1e6) : n >= 1e3 ? String(format: "%gK", n / 1e3) : n >= 1 ? String(Int(n)) : "0" }

final class Hover: ObservableObject { @Published var at: Int?; init(_ h: Int? = nil) { at = h } }

final class Login: ObservableObject {
    @Published var on = SMAppService.mainApp.status == .enabled
    func set(_ wanted: Bool) {
        try? wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        on = SMAppService.mainApp.status == .enabled
    }
}

/// The five busiest models get their own colour; the rest are added together as "Other".
struct Palette {
    let names: [String]
    init(_ order: [String]) { names = Array(order.prefix(5)) }
    static let colors: [Color] = [.blue, .purple, .orange, .pink, .teal]
    func slices(_ models: [String: Double]) -> [(name: String, value: Double, color: Color)] {
        let other = models.filter { !names.contains($0.key) }.values.reduce(0, +)
        return names.enumerated().map { ($0.element, models[$0.element] ?? 0, Self.colors[$0.offset]) } + [("Other", other, .gray)]
    }
}

// MARK: - Motion

let liquid = Animation.spring(response: 0.45, dampingFraction: 0.72)
final class From: ObservableObject { var value = 0.0 }   // where the current move started

let rendering = CommandLine.arguments.contains("--render")   // screenshots can't draw glass

extension View {
    /// Apple's Liquid Glass where the Mac has it; unchanged everywhere else.
    @ViewBuilder func liquidGlass<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !rendering { glassEffect(.regular.tint(tint), in: shape) } else { self }
        #else
        self
        #endif
    }
}

final class Shown: ObservableObject { @Published var open = false }   // is the panel on screen?

/// A slow pulse. The animator only exists while it is wanted: left idle, it spins the CPU.
struct Breathing: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.phaseAnimator([1.0, 1.07]) { icon, size in icon.scaleEffect(size) } animation: { _ in .easeInOut(duration: 1.1) } }
        else { content }
    }
}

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

/// Drives the bars rising from the baseline.
final class Grow: ObservableObject {
    @Published var up: Bool
    init(_ up: Bool) { self.up = up }
    func replay() { guard !rendering else { return }; up = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.up = true } }
}

/// A pill that stretches like a drop of liquid as it moves between slots.
struct Blob: Shape {
    var position: Double, from: Double, to: Double
    var animatableData: Double { get { position } set { position = newValue } }
    func path(in r: CGRect) -> Path {
        let e = blobEdges(position, from: from, to: to), squash = min(r.height * 0.12, (e.hi - e.lo - 1) * r.height * 0.16)
        let box = CGRect(x: r.minX + e.lo * r.width, y: r.minY, width: (e.hi - e.lo) * r.width, height: r.height).insetBy(dx: 0, dy: max(0, squash))
        return Capsule().path(in: box)
    }
}

struct Segments: View {
    let names: [String]; @Binding var on: Int
    @StateObject var start = From()
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        GeometryReader { g in
            let w = g.size.width / Double(names.count)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.07))
                let pill = Blob(position: Double(on), from: start.value, to: Double(on))
                pill.fill(.primary.opacity(0.14)).liquidGlass(in: pill)
                    .frame(width: w - 4, height: g.size.height - 4)
                    .offset(x: 2)
                    .animation(still ? nil : liquid, value: on)
                HStack(spacing: 0) { ForEach(names.indices, id: \.self) { i in
                    Button {
                        guard i != on else { return }
                        start.value = Double(on)
                        withAnimation(still ? nil : liquid) { on = i }
                    } label: {
                        Text(names[i]).font(.system(size: 12, weight: on == i ? .semibold : .regular)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(on == i ? .isSelected : [])
                } }
            }
        }.frame(height: 26)
    }
}

struct BlobSwitch: View {
    @Binding var isOn: Bool
    @StateObject var start = From()
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        let position = isOn ? 1.0 : 0.0
        ZStack(alignment: .leading) {
            Capsule().fill(.primary.opacity(0.16))
            Capsule().fill(Color.green).opacity(position)
            let knob = Knob(position: position, from: start.value, to: position)
            knob.fill(.white).liquidGlass(in: knob, tint: .white).shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        }
        .animation(still ? nil : liquid, value: isOn)
        .frame(width: 34, height: 20).contentShape(Capsule())
        .onTapGesture { start.value = position; withAnimation(still ? nil : liquid) { isOn.toggle() } }
    }
    struct Knob: Shape {
        var position: Double, from: Double, to: Double
        var animatableData: Double { get { position } set { position = newValue } }
        func path(in r: CGRect) -> Path {
            let e = blobEdges(position, from: from, to: to), d = r.height - 4, travel = r.width - r.height
            return Capsule().path(in: CGRect(x: r.minX + 2 + e.lo * travel, y: r.minY + 2, width: d + (e.hi - e.lo - 1) * travel, height: d))
        }
    }
}

/// Settings pour out of the gear: a drop that grows from the top right corner, width first, then height.
struct Pour: Shape {
    var progress: Double, from: Double, to: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    func path(in r: CGRect) -> Path {
        let e = blobEdges(progress, from: from, to: to)
        let wide = max(0, min(1, e.hi - 1)), tall = max(0, min(1, e.lo))   // one edge leads, the other follows
        let w = (r.width + 40) * (to > from ? wide : tall), h = (r.height + 40) * (to > from ? tall : wide)
        guard w > 0.5, h > 0.5 else { return Path() }
        let round = max(16, min(w, h) / 2 * (1 - max(0, min(1, progress))))
        return RoundedRectangle(cornerRadius: min(round, min(w, h) / 2), style: .continuous).path(in: CGRect(x: r.maxX + 20 - w, y: r.minY - 20, width: w, height: h))
    }
}

/// What a token total is made of. The three add up to it.
func breakdown(_ u: Usage) -> [(String, Double)] {
    [("Written", u.output), ("Read, new", u.input - u.cached), ("Read from cache", u.cached)]
}

struct UsageChart: View {
    let bars: [Bucket], period: Int, palette: Palette, money: (Double) -> String
    @ObservedObject var hov: Hover
    @ObservedObject var grow: Grow
    @Environment(\.accessibilityReduceMotion) var still
    let high = 78.0, gutter = 34.0
    func date(_ d: Date, _ format: String) -> String { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate(format); return f.string(from: d) }
    func name(_ i: Int) -> String {
        let d = bars[i].start
        if period == 0 { return String(format: "%02d:00 – %02d:00", i, (i + 1) % 24) }
        if bars[i].days == 7 { return "Week of " + date(d, "d MMM") }
        if bars[i].days > 1 { return "\(bars[i].days) days from " + date(d, "d MMM yyyy") }
        if Calendar.current.isDateInToday(d) { return "Today" }
        return date(d, "EEEE d MMM")
    }
    func tick(_ i: Int) -> String {
        switch period {
        case 0: return i % 6 == 0 ? String(format: "%02d", i) : ""
        case 1: return date(bars[i].start, "EEE")
        default: return i % max(1, Int(ceil(Double(bars.count) / 4))) == 0 ? date(bars[i].start, "d MMM") : ""
        }
    }
    var body: some View {
        let top = roundTop(bars.map(\.u.total).max() ?? 0), gap = period == 1 ? 10.0 : bars.count > 20 ? 3.0 : 5.0
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) { ForEach(0..<3, id: \.self) { k in
                    HStack(spacing: 6) {
                        Rectangle().fill(.primary.opacity(k == 2 ? 0.18 : 0.08)).frame(height: 0.5)
                        Text(axis(top * Double(2 - k) / 2)).font(.system(size: 9)).foregroundStyle(.secondary).monospacedDigit().frame(width: gutter - 6, alignment: .leading)
                    }.frame(height: 0)
                    if k < 2 { Spacer(minLength: 0) }
                } }.frame(height: high)
                GeometryReader { g in
                    HStack(alignment: .bottom, spacing: gap) { ForEach(bars.indices, id: \.self) { i in
                        let slices = palette.slices(bars[i].models), heights = barHeights(slices.map(\.value), top: top, high: high)
                        // One flat colour per model, with a hairline between them so the stack reads clearly
                        VStack(spacing: 0) { ForEach(Array(slices.indices.reversed()), id: \.self) { k in
                            if heights[k] > 0 { Rectangle().fill(slices[k].color).frame(height: heights[k])
                                .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.5)).frame(height: 0.5) } }
                        } }
                        .frame(maxWidth: .infinity).clipShape(UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous))
                        .scaleEffect(y: grow.up || still ? 1 : 0.001, anchor: .bottom)
                        .animation(grow.up ? .spring(response: 0.5, dampingFraction: 0.68).delay(0.35 * Double(i) / Double(bars.count)) : nil, value: grow.up)
                        .opacity(hov.at == nil || hov.at == i ? 1 : 0.35)
                        .animation(.easeOut(duration: 0.15), value: hov.at)
                    } }
                    .frame(width: g.size.width, height: high, alignment: .bottom).contentShape(Rectangle())
                    .onContinuousHover { p in
                        var n: Int? = nil
                        if case .active(let at) = p, !bars.isEmpty { n = min(bars.count - 1, max(0, Int(at.x / g.size.width * Double(bars.count)))) }
                        if n != hov.at { hov.at = n }
                    }
                    .overlay(alignment: .bottomLeading) {
                        ZStack(alignment: .bottomLeading) {
                            if let i = hov.at, i < bars.count {
                                let x = (Double(i) + 0.5) / Double(bars.count) * g.size.width
                                ZStack(alignment: .bottomLeading) {
                                    Rectangle().fill(.secondary.opacity(0.6)).frame(width: 1, height: high + 6).offset(x: x - 0.5)
                                    card(i).offset(x: min(max(-4, x - 95), g.size.width + gutter - 186), y: -(high + 6))
                                }.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                            }
                        }
                        .animation(still ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: hov.at)
                        .allowsHitTesting(false)
                    }
                }.frame(height: high).padding(.trailing, gutter)
            }
            HStack(spacing: gap) { ForEach(bars.indices, id: \.self) { i in
                Color.clear.frame(maxWidth: .infinity).frame(height: 11).overlay(alignment: period == 1 ? .center : .leading) { Text(tick(i)).font(.system(size: 9)).foregroundStyle(hov.at == i ? .primary : .secondary).fixedSize() }
            } }.padding(.trailing, gutter)
        }
    }
    func card(_ i: Int) -> some View {
        let x = bars[i]
        func line(_ l: String, _ v: String, _ c: Color? = nil) -> some View {
            HStack(spacing: 5) { if let c { Circle().fill(c).frame(width: 6, height: 6) }; Text(l).foregroundStyle(.secondary).lineLimit(1); Spacer(); Text(v).fontWeight(.medium).monospacedDigit() }
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(name(i)).font(.system(size: 11, weight: .semibold))
            if x.answers == 0 { Text("Nothing ran").foregroundStyle(.secondary) } else {
                ForEach(palette.slices(x.models).filter { $0.value > 0 }, id: \.name) { m in line(m.name, short(m.value), m.color) }
                Divider()
                ForEach(breakdown(x.u), id: \.0) { line($0.0, short($0.1)) }
                Divider()
                line("Answers", short(x.answers))
                if x.seconds > 0 { line("Average speed", String(format: "%.0f t/s", x.u.output / x.seconds)) }
                if x.u.cost > 0 { line("Same models online", money(x.u.cost)) }
                line(compareName, money(x.u.compare))
            }
        }.font(.system(size: 10)).padding(10).frame(width: 190, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

struct Panel: View {
    let s: Snap
    @AppStorage("period") var saved = 0
    var live = true
    @StateObject var hov = Hover()
    @StateObject var overTotal = Hover(CommandLine.arguments.contains("--breakdown") ? 0 : nil)   // is the pointer on the total?
    @StateObject var login = Login()
    @AppStorage("settingsOpen") var settingsOpen = false
    @AppStorage("showTasks") var showTasks = true
    @AppStorage("showCost") var showCost = true
    @AppStorage("showBarText") var showBarText = true
    @AppStorage("showBadge") var showBadge = true
    @AppStorage("currency") var chosenCurrency = ""
    @StateObject var pourStart = From()
    @Environment(\.accessibilityReduceMotion) var still
    @StateObject var grow = Grow(rendering)
    @ObservedObject var updater = Updater.shared
    @AppStorage("autoCheck") var autoCheck = true
    @StateObject var window = Shown()
    var shown: Bool { window.open }
    var pourAt: Double? = nil   // for screenshots of the transition
    var period: Int { min(2, max(0, saved)) }
    var tint: Color { switch s.phase { case .writing, .working: .green; case .reading: .cyan; case .loading: .orange; case .idle: .blue; default: .gray } }

    func module<V: View>(@ViewBuilder _ v: () -> V) -> some View {
        v().padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func title(_ t: String, _ icon: String, _ c: Color) -> some View {
        HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 10, weight: .semibold)); Text(t).font(.system(size: 11, weight: .semibold)) }.foregroundStyle(c)
    }
    func big(_ v: String, _ unit: String = "", _ size: Double = 24) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(v).font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText()).animation(still ? nil : .snappy(duration: 0.4), value: v)
            if !unit.isEmpty { Text(unit).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) }
        }.lineLimit(1)
    }

    var updateDot: Bool { updater.available != nil && !settingsOpen }
    var gearLabel: String { settingsOpen ? "Close settings" : updateDot ? "Settings, update available" : "Settings" }

    var header: some View {
        HStack(spacing: 10) {
            Image(systemName: s.busy ? "waveform" : "cpu").font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, isActive: s.busy && live && shown && !still)
                .frame(width: 36, height: 36).background(tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .animation(.easeInOut(duration: 0.6), value: s.phase)
                .modifier(Breathing(on: s.busy && live && shown && !still))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(s.model.isEmpty ? "Local AI" : s.model).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if showBadge && s.uncensored && !s.model.isEmpty {
                        Text("UNCENSORED").font(.system(size: 7.5, weight: .bold)).kerning(0.3).foregroundStyle(.white).fixedSize()
                            .padding(.horizontal, 5).padding(.vertical, 2).background(.red, in: Capsule())
                    }
                }
                HStack(spacing: 4) {
                    Text(s.phase.rawValue)
                    if s.busy, let b = s.since { if live { Text(b, style: .timer).monospacedDigit() } else { Text("0:12") } }
                    if s.waiting > 0 { Text("· \(s.waiting) waiting") }
                    if !s.engine.isEmpty { Text("· \(s.engine)") }
                }.font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            Button {
                hov.at = nil; pourStart.value = settingsOpen ? 1 : 0
                withAnimation(still ? nil : .spring(response: 0.55, dampingFraction: 0.82)) { settingsOpen.toggle() }
            } label: {
                Image(systemName: settingsOpen ? "xmark" : "gearshape").contentTransition(.symbolEffect(.replace)).font(.system(size: 14)).frame(width: 26, height: 26).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) { if updateDot { Circle().fill(.blue).frame(width: 7, height: 7).offset(x: -2, y: 2).transition(.scale) } }
                    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.6), value: updateDot)
            }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(",").accessibilityLabel(gearLabel).help(gearLabel)
        }.padding(.horizontal, 4)
    }

    var cost: some View {
        let u = s.totals.usage[period], unpriced = s.totals.unpriced[period], all = u.input + u.output
        let missing = all > 0 ? unpriced / all : 0
        let same = missing >= 0.999 ? "–" : money(u.cost, s.money)
        return module { VStack(alignment: .leading, spacing: 6) {
            title("Cost If Online", "banknote.fill", .green)
            HStack(spacing: 8) { ForEach([("Same models", same), (compareName, money(u.compare, s.money))], id: \.0) { p in
                VStack(alignment: .leading, spacing: 0) { big(p.1, "", 20).minimumScaleFactor(0.6); Text(p.0).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1) }.frame(maxWidth: .infinity, alignment: .leading)
            } }
            if missing >= 0.005 {
                Text(missing >= 0.999 ? "No online price set for your models (see README)" : "\(Int((missing * 100).rounded()))% of tokens have no online price")
                    .font(.system(size: 10)).foregroundStyle(.secondary)
            }
        } }
    }

    func toggle(_ label: String, _ on: Binding<Bool>) -> some View {
        HStack { Text(label); Spacer(); BlobSwitch(isOn: on) }
            .accessibilityRepresentation { Toggle(label, isOn: on) }
    }

    var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            module { VStack(alignment: .leading, spacing: 8) {
                title("General", "gearshape.fill", .gray)
                toggle("Open at login", Binding(get: { login.on }, set: { login.set($0) }))
                toggle("Model name in menu bar", $showBarText)
            } }
            module { VStack(alignment: .leading, spacing: 8) {
                title("Panel", "rectangle.grid.1x2.fill", .blue)
                toggle("Current tasks", $showTasks)
                toggle("Cost if online", $showCost)
                toggle("Uncensored badge", $showBadge)
                HStack {
                    Text("Currency"); Spacer()
                    Picker("Currency", selection: $chosenCurrency) {
                        Text("Automatic (\(automaticCurrency))").tag("")
                        ForEach(["GBP", "USD", "EUR", "CAD", "AUD", "CHF", "JPY", "INR"], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().fixedSize()
                }
            } }
            module { VStack(alignment: .leading, spacing: 6) {
                title("Updates", "arrow.down.circle.fill", .green)
                HStack {
                    Text("Version \(appVersion)")
                    Spacer()
                    if updater.busy { ProgressView().controlSize(.small) }
                    else if let new = updater.available { Button("Update to \(new.version)") { updater.update() }.buttonStyle(.borderedProminent).controlSize(.small) }
                    else if !repository.isEmpty { Button("Check for Updates") { updater.check() }.controlSize(.small) }
                }
                let note = repository.isEmpty ? "Updates work when Localume is installed from its GitHub page." : updater.status
                if !repository.isEmpty {
                    toggle("Check automatically", Binding(get: { autoCheck }, set: { autoCheck = $0; if $0 { Task { await updater.quietCheck() } } }))
                }
                if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            } }
            module { VStack(alignment: .leading, spacing: 6) {
                title("Advanced", "doc.text.fill", .indigo)
                Text("Model names, prices and the engine port live in a settings file. Reopen Localume after editing it.").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if configBroken {
                    Text("There's a mistake in the file, so it's being ignored. Look for curly quotes or a missing comma.").font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Open Settings File") { openSettingsFile() }
                    Button("Reopen Localume") { if (try? reopen(Bundle.main.bundleURL)) != nil { NSApp.terminate(nil) } }
                }.controlSize(.small)
            } }
        }.font(.system(size: 12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            // Both screens stay laid out, so the panel never changes size mid-animation
            let progress = pourAt ?? (settingsOpen ? 1 : 0)
            let drop = Pour(progress: progress, from: pourAt == nil ? pourStart.value : 0, to: pourAt == nil ? (settingsOpen ? 1 : 0) : 1)
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) { usage }
                    .mask { Rectangle().padding(-24).overlay { drop.blendMode(.destinationOut) }.compositingGroup() }
                    .allowsHitTesting(!settingsOpen).accessibilityHidden(settingsOpen)
                settings.frame(maxHeight: .infinity, alignment: .top).mask { drop }
                    .allowsHitTesting(settingsOpen).accessibilityHidden(!settingsOpen)
            }
            .overlay { drop.fill(.primary.opacity(0.1 * max(0, sin(progress * .pi)))).allowsHitTesting(false) }
            .animation(still ? nil : .spring(response: 0.55, dampingFraction: 0.82), value: settingsOpen)
            HStack {
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).keyboardShortcut("q")
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }.padding(14).frame(width: 330)
            .onDisappear { settingsOpen = false }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in window.open = true; panelOpen = true; grow.replay() }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in window.open = false; panelOpen = false }
            .onAppear { grow.replay() }
            .onChange(of: saved) { grow.replay() }
    }

    @ViewBuilder var usage: some View {
        let u = s.totals.usage[period], bars = s.totals.series[period], palette = Palette(s.order)
        let shown = palette.slices(bars.reduce(into: [:]) { $0.merge($1.models, uniquingKeysWith: +) }).filter { $0.value > 0 }
            if s.phase == .off && !bars.isEmpty && s.totals.usage[2].total == 0 {
                module { VStack(alignment: .leading, spacing: 5) {
                    title("Getting Started", "sparkles", .blue)
                    Text("Start oMLX, Ollama, llama.cpp, LM Studio or Magnitude. Localume finds it by itself.").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                } }
            }
            if showTasks && (s.busy || !s.tasks.isEmpty) {
                module { VStack(alignment: .leading, spacing: 5) {
                    title(s.busy ? "Doing Now" : "Waiting for You", s.busy ? "sparkles" : "hand.raised.fill", s.busy ? tint : .orange)
                    if s.tasks.isEmpty { Text("Answering a request").font(.system(size: 13)) }
                    ForEach(Array(s.tasks.enumerated()), id: \.offset) { _, t in Text(t).font(.system(size: 13)).lineLimit(2).foregroundStyle(t.hasPrefix("Needs") ? .orange : .primary) }
                } }
            }
            HStack(spacing: 10) {
                module { VStack(alignment: .leading, spacing: 3) {
                    title("Speed", "bolt.fill", .green)
                    big(s.lastOut > 0 ? String(format: "%.0f", s.speed) : "–", "tokens/s")
                    Text(s.lastOut > 0 && s.firstToken < 0 ? "Measured while writing" : s.lastOut > 0 ? "First word " + (s.firstToken < 0.1 ? "under 0.1s" : String(format: "%.1fs", s.firstToken)) : "No answers yet").font(.system(size: 10)).foregroundStyle(.secondary)
                } }
                module { HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        title("Memory", "memorychip.fill", .indigo)
                        big(s.memory > 0 ? String(format: "%.0f", s.memory) : "–", "GB")
                        Text("\(s.freeRAM)% of Mac free").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    ZStack {
                        Circle().stroke(.primary.opacity(0.1), lineWidth: 5)
                        Circle().trim(from: 0, to: Double(100 - s.freeRAM) / 100).stroke(s.freeRAM < 10 ? Color.red : .indigo, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                    }.frame(width: 32, height: 32).accessibilityHidden(true)
                } }
            }
            Segments(names: ["Today", "7 Days", "All"], on: Binding(get: { period }, set: { hov.at = nil; saved = $0 }))
            module { VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) { title("Tokens Used", "chart.bar.fill", .blue); big(short(u.total), "", 26) }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .onHover { overTotal.at = $0 ? 0 : nil }
                    .overlay(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            if overTotal.at != nil { totalCard(u).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
                        }
                        .offset(x: -4, y: 56)
                        .animation(still ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: overTotal.at)
                        .allowsHitTesting(false)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tokens used: " + short(u.total) + ". " + breakdown(u).map { $0.0 + " " + short($0.1) }.joined(separator: ", "))
                    .zIndex(overTotal.at == nil ? 0 : 2)   // above the chart only while its card is open
                if bars.isEmpty {
                    Text("Counting…").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if u.total == 0 {   // same height as the chart
                    Text(["Nothing used yet today", "Nothing used in the last 7 days", "Nothing used yet"][period]).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 93)
                } else {
                    UsageChart(bars: bars, period: period, palette: palette, money: { money($0, s.money) }, hov: hov, grow: grow).zIndex(1)
                }
                if !shown.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 4) {
                        ForEach(shown, id: \.name) { m in HStack(spacing: 4) { Circle().fill(m.color).frame(width: 6, height: 6); Text(m.name).lineLimit(1) } }
                    }.font(.system(size: 10)).foregroundStyle(.secondary)
                }
            } }.zIndex(1)
            if showCost { cost }
    }

    func totalCard(_ u: Usage) -> some View {
        VStack(spacing: 4) {
            ForEach(breakdown(u), id: \.0) { part in
                HStack { Text(part.0).foregroundStyle(.secondary); Spacer(); Text(short(part.1)).fontWeight(.medium).monospacedDigit() }
            }
        }.font(.system(size: 11)).padding(10).frame(width: 190)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    func openSettingsFile() {
        let url = URL(fileURLWithPath: supportDir + "/config.json")
        try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try? Data("{\n}\n".utf8).write(to: url) }
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }
}

// MARK: - App

struct LocalumeApp: App {
    @StateObject var store = Store()
    init() { NSApplication.shared.setActivationPolicy(.accessory); MainActor.assumeIsolated { Updater.shared.startDaily() } }
    var body: some Scene {
        MenuBarExtra { Panel(s: store.s) } label: { Bar(store: store) }.menuBarExtraStyle(.window)
    }
}

struct Bar: View {
    @ObservedObject var store: Store
    @AppStorage("showBarText") var showText = true
    var text: String {
        let s = store.s, m = s.model.split(separator: " ").first.map { String($0.prefix(14)) } ?? ""
        switch s.phase {
        case .writing: return s.speed > 0 ? "\(m) \(Int(s.speed)) t/s" : "\(m) writing"
        case .working: return "\(m) working"
        case .reading: return "\(m) reading"
        case .loading: return "\(m) loading"
        case .idle: return m
        case .empty: return ""
        case .off: return "off"
        }
    }
    var body: some View {
        HStack(spacing: 4) { Image(systemName: store.s.busy ? "waveform" : "cpu"); if showText && !text.isEmpty { Text(text).monospacedDigit() } }
            .onAppear { store.start() }
    }
}

/// Made-up figures for screenshots, so nothing personal ends up in them.
func demo() -> Snap {
    let now = Calendar.current.date(bySettingHour: 17, minute: 0, second: 0, of: Date())!
    var records: [Record] = []
    for day in 0..<14 {
        for (i, hour) in [1, 8, 9, 11, 12, 14, 15, 16].enumerated() {
            let t = Calendar.current.date(byAdding: .day, value: -day, to: Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: now)!)!.timeIntervalSince1970
            let size = Double(6000 + (day * 7919 + i * 5417) % 30000)
            records.append(Record(time: t, model: ["Qwen4-35B", "Qwen4-35B", "Gemma4-26B", "DeepSeek-V4.1"][(i + day) % 4], input: size * 40, cached: size * 33, output: size, requests: 12, seconds: size / 62))
        }
    }
    var s = Snap(model: "Qwen 4", uncensored: false, phase: .writing, memory: 24, since: Date(), speed: 62, lastOut: 500, firstToken: 0.8, freeRAM: 46)
    s.totals = aggregate(records, now: now) { r in ((r.input - r.cached) * 2e-8 + r.cached * 2e-8 + r.output * 1.5e-7, (r.input - r.cached) * 5e-6 + r.cached * 5e-7 + r.output * 2.5e-5) }
    s.order = ["Qwen 4", "Gemma 4", "DeepSeek V4.1"]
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
        if a.contains("--text") || a.contains("--render") {   // for bug reports and screenshots
            let s = a.contains("--demo") ? demo() : Collector(once: true).snap()
            print("\(s.model) | \(s.phase.rawValue) | \(String(format: "%.1f", s.memory)) GB | \(Int(s.speed)) tok/s | free \(s.freeRAM)%")
            for (n, u) in zip(["today", "7 days", "all"], s.totals.usage) { print(n, Int(u.input), Int(u.cached), Int(u.output), money(u.cost, s.money), compareName, money(u.compare, s.money)) }
            if let path = value("--render") {
                if a.contains("--update") { Updater.shared.available = Release(version: "9.9", source: URL(fileURLWithPath: "/")); Updater.shared.status = "Version 9.9 is available" }
                let dark = !a.contains("--light")
                let v = Panel(s: s, live: false, hov: Hover(value("--hover").flatMap { Int($0) }), pourAt: value("--pour").flatMap { Double($0) }).background(dark ? Color(white: 0.13) : Color(white: 0.96)).environment(\.colorScheme, dark ? .dark : .light)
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
