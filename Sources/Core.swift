// Reading data and adding it up. No UI here, so it can be tested on its own.
import Foundation
import SQLite3

// MARK: - Settings (all optional)

struct ModelRule: Codable {
    var match: String                 // part of the model id, any case
    var name: String? = nil
    var price: String? = nil          // OpenRouter id of the model itself
    var uncensored: Bool? = nil
    var equivalent: String? = nil     // OpenRouter id of the model to price it as
}

struct Config: Codable {
    var models: [ModelRule]? = nil
    var compareModel: String? = nil   // OpenRouter id to price a local model as when it has no match
    var currency: String? = nil       // ISO code; defaults to your Mac's
    var port: Int? = nil              // oMLX port; defaults to the one oMLX saved
    var magnitudeMemoryGB: Double? = nil
    var ollamaPort: Int? = nil        // defaults: 11434
    var llamaPort: Int? = nil         // llama.cpp; 8080 and 9931 are tried
    var lmStudioPort: Int? = nil      // defaults: 1234
}

let home = NSHomeDirectory()
let supportDir = home + "/Library/Application Support/Localume"

func rule(_ id: String, _ rules: [ModelRule]) -> ModelRule? {
    let s = id.lowercased()
    return rules.first { s.contains($0.match.lowercased()) }
}

/// "hf:org/repo/DeepSeek-V4.1-Flash-…-00001-of-00007.gguf" -> "DeepSeek V4.1"
func modelName(_ id: String, _ rules: [ModelRule]) -> String {
    if id.isEmpty { return "" }
    if let n = rule(id, rules)?.name { return n }
    // Ollama's "name:tag"
    if !id.contains("/"), id.contains(":") {
        let p = id.split(separator: ":").map(String.init)
        if p.count == 2 { return p[1] == "latest" ? p[0] : p[0] + " " + p[1] }
    }
    var file = id.split(separator: "/").last.map { String($0.split(separator: ":").first ?? $0) } ?? id
    if file.lowercased().hasSuffix(".gguf") { file = String(file.dropLast(5)) }
    if file.lowercased().hasPrefix("gpt-oss") { return "gpt-oss" }
    var parts = file.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
    // "Huihui-Qwen3.5-9B" is Qwen: a name in front is whoever published it
    if parts.count > 1, !isFamily(parts[0]), isFamily(parts[1]) { parts.removeFirst() }
    guard var first = parts.first, !["model", "ggml", "unknown"].contains(first.lowercased()) else { return file }
    if let digit = first.firstIndex(where: \.isNumber), digit != first.startIndex { return first[..<digit] + " " + first[digit...] }
    if parts.count > 1, parts[1].range(of: "^[Vv]?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil, parts[1].count < 5 { first += " " + parts[1] }
    return first
}

private func isFamily(_ part: String) -> Bool {
    part.range(of: "^(qwen|qwq|llama|gemma|mistral|mixtral|ministral|magistral|devstral|codestral|deepseek|phi|glm|gpt|muse|granite|nemotron|kimi|minimax|falcon|olmo|smollm|hermes|command)[0-9.]*$", options: [.regularExpression, .caseInsensitive]) != nil
}

/// The settings with one model's name, price match and badge changed. Its other details stay as they were.
func edited(_ c: Config, _ id: String, name: String?, equivalent: String?, uncensored: Bool?) -> Config {
    var all = c.models ?? [], new = rule(id, all) ?? ModelRule(match: id), out = c
    all.removeAll { $0.match == id }
    new.match = id; new.name = name; new.equivalent = equivalent; new.uncensored = uncensored
    out.models = [new] + all
    return out
}

func isUncensored(_ id: String, _ rules: [ModelRule]) -> Bool {
    if let u = rule(id, rules)?.uncensored { return u }
    let s = id.lowercased()
    return ["heretic", "uncensored", "abliterated"].contains { s.contains($0) }
}

/// What a local model is priced as: the dearest frontier model, older flagships included, that it realistically performs like.
/// Mostly from Terminal-Bench 4.1, checked on 1 January 2027; the scores are in the comments. Those marked * are estimates.
let equivalents: [(match: String, id: String, name: String)] = [
    ("qwen4-?35b", "anthropic/claude-opus-4.8", "Opus 4.8"),                  // 21%, 22-24%
    ("muse-glimmer-1\\.5", "anthropic/claude-opus-4.8", "Opus 4.8"),          // 35%, 22-24%; Opus 5 has 52% at the same price
    ("deepseek-v4\\.1-flash-1214", "anthropic/claude-fable-5.1", "Fable 5.1"), // 57%, 57%
    ("deepseek-v4\\.1-flash", "anthropic/claude-opus-4.8", "Opus 4.8"),       // 39%, 22-24%
    ("gpt-oss(?!.*120b)", "openai/gpt-4o", "GPT-4o"),                         // Design Arena websites: 905, 875
    ("gemma-?4", "openai/gpt-4o", "GPT-4o"),                                  // *
    ("qwen3\\.5-9b", "openai/gpt-4o", "GPT-4o"),                              // *
    ("devstral-small-2", "openai/gpt-4o", "GPT-4o"),                          // *
]

/// What to price a local model as: your own choice, its frontier match, its own online price, then the fallback.
func equivalent(_ id: String, _ rules: [ModelRule], fallback: String? = nil) -> (id: String, name: String)? {
    func named(_ id: String) -> (id: String, name: String) {
        (id, equivalents.first { $0.id == id }?.name ?? cloudName(id.split(separator: "/").last.map(String.init) ?? id))
    }
    let r = rule(id, rules)
    if let own = r?.equivalent { return named(own) }
    let known = (id + " " + (r?.price ?? "")).lowercased()
    if let m = equivalents.first(where: { known.range(of: $0.match, options: .regularExpression) != nil }) { return (m.id, m.name) }
    return (r?.price ?? fallback).map(named)
}

// MARK: - Usage

struct Usage: Equatable {
    var input = 0.0, cached = 0.0, output = 0.0, cost = 0.0   // input includes cached
    var total: Double { input + output }
}
struct Bucket: Equatable { var start = Date(), days = 1, u = Usage(), answers = 0.0, seconds = 0.0, models: [String: Double] = [:] }
struct Record: Codable {
    var time: Double, model: String, input: Double, cached: Double, output: Double, requests: Double, seconds: Double
    var wrote: Double? = nil, long: Double? = nil   // part of input saved to an online cache; long = for an hour
    var project: String? = nil                      // the folder it was for, if known
}

/// Dollars per token: read, written, read from cache, saved to cache.
struct Price: Codable {
    var i: Double, o: Double, c: Double, w: Double? = nil
    func cost(_ r: Record) -> Double {
        let cached = min(r.cached, r.input), wrote = min(r.wrote ?? 0, r.input - cached), long = min(r.long ?? 0, wrote)
        return (r.input - cached - wrote) * i + cached * c + (wrote - long) * (w ?? i) + long * 2 * i + r.output * o
    }
}
struct Totals: Equatable {
    var usage = [Usage(), Usage(), Usage()]           // today, 7 days, all
    var series: [[Bucket]] = [[], [], []]
    var unpriced = [0.0, 0.0, 0.0]                    // tokens with no online price
    var costs: [[String: Double]] = [[:], [:], [:]]   // by model
    var models: [[String: Usage]] = [[:], [:], [:]]
    var projects: [[String: Usage]] = [[:], [:], [:]]
    var days: [Int: Usage] = [:]                      // by days ago, for the last year
    var month = Usage(), monthModels: [String: Double] = [:]   // the last 30 days
    var byNow: Usage? = nil, later: Usage? = nil      // an average day before and after this time of day; nil until there are 3 days to go by
}

/// `price` returns what a record would cost online; nil = unknown.
func aggregate(_ records: [Record], rules: [ModelRule] = [], now: Date = Date(), calendar cal: Calendar = .current,
               name: ((String) -> String)? = nil, price: (Record) -> Double?) -> Totals {
    var t = Totals()
    let today = cal.startOfDay(for: now)
    func back(_ n: Int) -> Date { cal.date(byAdding: .day, value: -n, to: today) ?? today }
    func daysAgo(_ d: Date) -> Int { cal.dateComponents([.day], from: cal.startOfDay(for: d), to: today).day ?? 0 }
    let first = records.map(\.time).min().map { Date(timeIntervalSince1970: $0) } ?? today
    let span = max(1, daysAgo(first) + 1)
    // Never more than 31 bars in "All": days, then weeks, then longer blocks
    let step = span <= 31 ? 1 : max(7, Int(ceil(Double(span) / 31)))
    t.series = [(0..<24).map { Bucket(start: cal.date(byAdding: .hour, value: $0, to: today) ?? today) },
                (0..<7).map { Bucket(start: back(6 - $0)) },
                (0..<((span + step - 1) / step)).map { Bucket(start: back(span - 1 - $0 * step), days: step) }]
    var names: [String: String] = [:], early = Usage(), late = Usage()
    let clock = now.timeIntervalSince(today)
    for r in records {
        let when = Date(timeIntervalSince1970: r.time), ago = daysAgo(when)
        if ago < 0 { continue }
        let cached = min(r.cached, r.input), cost = price(r), name = names[r.model] ?? (name?(r.model) ?? modelName(r.model, rules))
        names[r.model] = name
        func add(_ u: inout Usage) { u.input += r.input; u.cached += cached; u.output += r.output; u.cost += cost ?? 0 }
        for (n, included) in [ago == 0, ago < 7, true].enumerated() where included {
            add(&t.usage[n]); add(&t.models[n][name, default: Usage()])
            if let p = r.project { add(&t.projects[n][p, default: Usage()]) }
            if let cost { t.costs[n][name, default: 0] += cost } else { t.unpriced[n] += r.input + r.output }
        }
        if ago < 371 { add(&t.days[ago, default: Usage()]) }
        if ago < 30 { add(&t.month); t.monthModels[name, default: 0] += r.input + r.output }
        if (1...7).contains(ago) { if when.timeIntervalSince(cal.startOfDay(for: when)) <= clock { add(&early) } else { add(&late) } }
        let slots = [ago == 0 ? cal.component(.hour, from: when) : -1, ago < 7 ? 6 - ago : -1, (span - 1 - ago) / step]
        for (n, i) in slots.enumerated() where t.series[n].indices.contains(i) {
            add(&t.series[n][i].u)
            t.series[n][i].answers += r.requests; t.series[n][i].seconds += r.seconds
            t.series[n][i].models[name, default: 0] += r.input + r.output
        }
    }
    let full = min(7, span - 1)
    if full >= 3 {
        func average(_ u: Usage) -> Usage { let n = Double(full); return Usage(input: u.input / n, cached: u.cached / n, output: u.output / n, cost: u.cost / n) }
        t.byNow = average(early); t.later = average(late)
    }
    return t
}

/// Everything by day, model and project, for a spreadsheet.
func csv(_ sides: [(String, [Record], (Record) -> String, (Record) -> Double?)], currency: String, calendar cal: Calendar = .current) -> String {
    let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    struct Key: Hashable { var day: String, side: String, model: String, project: String }
    var all: [Key: (u: Usage, n: Double, priced: Bool)] = [:]
    for (side, records, name, price) in sides {
        for r in records {
            let k = Key(day: f.string(from: Date(timeIntervalSince1970: r.time)), side: side, model: name(r), project: r.project ?? ""), cost = price(r)
            var x = all[k] ?? (Usage(), 0, true)
            x.u.input += r.input; x.u.cached += min(r.cached, r.input); x.u.output += r.output; x.u.cost += cost ?? 0; x.n += r.requests
            if cost == nil { x.priced = false }
            all[k] = x
        }
    }
    func cell(_ s: String) -> String { s.contains(where: { ",\"\n\r".contains($0) }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
    let body = all.sorted { ($0.key.day, $0.key.side, $0.key.model, $0.key.project) < ($1.key.day, $1.key.side, $1.key.model, $1.key.project) }.map { k, x in
        [k.day, k.side, cell(k.model), cell(k.project), String(Int(x.n)), String(Int(x.u.input - x.u.cached)), String(Int(x.u.cached)), String(Int(x.u.output)), x.priced ? String(format: "%.4f", x.u.cost) : ""].joined(separator: ",")
    }
    return (["Date,Where,Model,Project,Requests,Read new,Read from cache,Written,API equivalent (\(currency))"] + body).joined(separator: "\n") + "\n"
}

// MARK: - Chart maths

func roundTop(_ v: Double) -> Double {
    guard v > 0 else { return 1 }
    let m = pow(10, floor(log10(v)))
    return ([1, 2, 3, 4, 5, 6, 8, 10].first { $0 * m >= v } ?? 10) * m
}

/// Heights of the slices in one stacked bar. Anything above zero stays visible.
func barHeights(_ values: [Double], top: Double, high: Double, least: Double = 2) -> [Double] {
    values.map { $0 > 0 ? max(least, high * $0 / top) : 0 }
}

/// The two edges of a one-slot pill moving between slots: the front runs ahead and the back catches up.
func blobEdges(_ position: Double, from: Double, to: Double) -> (lo: Double, hi: Double) {
    guard from != to else { return (position, position + 1) }
    let f = (position - from) / (to - from)
    if f < 0 || f > 1 { return (position, position + 1) }
    let front = from + (to - from) * (1 - (1 - f) * (1 - f)), back = from + (to - from) * f * f
    return (min(front, back), max(front, back) + 1)
}

// MARK: - SQLite

/// All rows of a query, or nil if it could not be read to the end.
func rows(_ path: String, _ sql: String) -> [[String]]? {
    guard FileManager.default.fileExists(atPath: path) else { return nil }
    let safe = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
    // immutable=1 skips the write-ahead log, so only use it when there is nothing in the log
    let pending = ((try? FileManager.default.attributesOfItem(atPath: path + "-wal"))?[.size] as? Int ?? 0) > 0
    for q in pending ? ["mode=ro"] : ["mode=ro", "immutable=1"] {
        var db: OpaquePointer?, st: OpaquePointer?
        defer { sqlite3_finalize(st); sqlite3_close(db) }
        guard sqlite3_open_v2("file:\(safe)?\(q)", &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI, nil) == SQLITE_OK else { continue }
        sqlite3_busy_timeout(db, 300)
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { continue }
        var out: [[String]] = []
        var code = sqlite3_step(st)
        while code == SQLITE_ROW {
            out.append((0..<sqlite3_column_count(st)).map { sqlite3_column_text(st, $0).map { String(cString: $0) } ?? "" })
            code = sqlite3_step(st)
        }
        if code == SQLITE_DONE { return out }
    }
    return nil
}
