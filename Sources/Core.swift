// Reading data and adding it up. No UI here, so it can be tested on its own.
import Foundation
import SQLite3

// MARK: - Settings (all optional)

struct ModelRule: Codable {
    var match: String                 // part of the model id, any case
    var name: String? = nil
    var price: String? = nil          // OpenRouter model id, for the "if online" cost
    var uncensored: Bool? = nil
}

struct Config: Codable {
    var models: [ModelRule]? = nil
    var compareModel: String? = nil   // OpenRouter id of the model to compare against
    var compareName: String? = nil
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
    let parts = file.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
    guard var first = parts.first, !["model", "ggml", "unknown"].contains(first.lowercased()) else { return file }
    if let digit = first.firstIndex(where: \.isNumber), digit != first.startIndex { return first[..<digit] + " " + first[digit...] }
    if parts.count > 1, parts[1].range(of: "^[Vv]?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil, parts[1].count < 5 { first += " " + parts[1] }
    return first
}

func isUncensored(_ id: String, _ rules: [ModelRule]) -> Bool {
    if let u = rule(id, rules)?.uncensored { return u }
    let s = id.lowercased()
    return ["heretic", "uncensored", "abliterated"].contains { s.contains($0) }
}

// MARK: - Usage

struct Usage {
    var input = 0.0, cached = 0.0, output = 0.0, cost = 0.0, compare = 0.0   // input includes cached
    var total: Double { input + output }
}
struct Bucket { var start = Date(), days = 1, u = Usage(), answers = 0.0, seconds = 0.0, models: [String: Double] = [:] }
struct Record: Codable { var time: Double, model: String, input: Double, cached: Double, output: Double, requests: Double, seconds: Double }
struct Totals {
    var usage = [Usage(), Usage(), Usage()]           // today, 7 days, all
    var series: [[Bucket]] = [[], [], []]
    var unpriced = [0.0, 0.0, 0.0]                    // tokens with no online price
}

/// `price` returns (cost online with the same model, cost with the comparison model); nil cost = unknown.
func aggregate(_ records: [Record], rules: [ModelRule] = [], now: Date = Date(), calendar cal: Calendar = .current,
               price: (Record) -> (Double?, Double)) -> Totals {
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
    for r in records {
        let when = Date(timeIntervalSince1970: r.time), ago = daysAgo(when)
        if ago < 0 { continue }
        let cached = min(r.cached, r.input), (own, compare) = price(r), name = modelName(r.model, rules)
        func add(_ u: inout Usage) { u.input += r.input; u.cached += cached; u.output += r.output; u.cost += own ?? 0; u.compare += compare }
        for (n, included) in [ago == 0, ago < 7, true].enumerated() where included {
            add(&t.usage[n])
            if own == nil { t.unpriced[n] += r.input + r.output }
        }
        let slots = [ago == 0 ? cal.component(.hour, from: when) : -1, ago < 7 ? 6 - ago : -1, (span - 1 - ago) / step]
        for (n, i) in slots.enumerated() where t.series[n].indices.contains(i) {
            add(&t.series[n][i].u)
            t.series[n][i].answers += r.requests; t.series[n][i].seconds += r.seconds
            t.series[n][i].models[name, default: 0] += r.input + r.output
        }
    }
    return t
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
