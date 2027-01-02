// Ollama, llama.cpp and LM Studio: what their answers mean, and counting their tokens. No UI, no network.
import Foundation

/// One request slot of a llama.cpp server. Ollama runs llama.cpp underneath, so it has them too.
struct Slot: Equatable {
    var id = 0, task = -1, busy = false
    var total = 0.0, processed = 0.0, cached = 0.0, decoded = 0.0   // total = prompt + written
}

func slots(_ json: Any?) -> [Slot] {
    (json as? [[String: Any]] ?? []).map { s in
        func n(_ v: Any?) -> Double { (v as? NSNumber)?.doubleValue ?? 0 }
        let next = (s["next_token"] as? [[String: Any]])?.first ?? s["next_token"] as? [String: Any]
        return Slot(id: s["id"] as? Int ?? 0, task: s["id_task"] as? Int ?? -1, busy: s["is_processing"] as? Bool ?? false,
                    total: n(s["n_prompt_tokens"]), processed: n(s["n_prompt_tokens_processed"]), cached: n(s["n_prompt_tokens_cache"]),
                    decoded: n(next?["n_decoded"]))
    }
}

/// llama.cpp's Prometheus page, without the "llamacpp:" prefix. Empty if metrics are switched off.
func metrics(_ text: String) -> [String: Double] {
    var out: [String: Double] = [:]
    for line in text.split(separator: "\n") where line.hasPrefix("llamacpp:") {
        let parts = line.dropFirst(9).split(separator: " ")
        if parts.count == 2, let v = Double(parts[1]) { out[String(parts[0])] = v }
    }
    return out
}

struct Added { var input = 0.0, cached = 0.0, output = 0.0, requests = 0.0, seconds = 0.0 }

/// Exact usage between two readings of a server's running totals. A restarted server starts again from zero.
func added(from old: [String: Double], to new: [String: Double]) -> Added? {
    func up(_ k: String) -> Double { let a = old[k] ?? 0, b = new[k] ?? 0; return b >= a ? b - a : b }
    let cached = up("prompt_tokens_cached_total"), output = up("tokens_predicted_total")
    let input = up("prompt_tokens_total") + cached
    if input == 0 && output == 0 { return nil }
    return Added(input: input, cached: cached, output: output, requests: output > 0 ? 1 : 0, seconds: up("tokens_predicted_seconds_total"))
}

/// Follows the slots from one look to the next: how fast it is writing, and what each finished request used.
struct SlotWatch {
    private struct Run { var slot: Slot, began: Double, seen: Double }
    private var runs: [Int: Run] = [:]
    var speed = 0.0

    mutating func see(_ now: [Slot], at time: Double) -> [Added] {
        var done: [Added] = [], rate = 0.0
        for s in now {
            if let before = runs[s.id], !s.busy || s.task != before.slot.task {
                var u = before.slot
                // An idle slot keeps the final total, so the tail since the last look isn't lost
                if s.task == u.task, s.total > u.total { u.decoded += s.total - u.total }
                if u.decoded > 0 {
                    done.append(Added(input: u.processed + u.cached, cached: u.cached, output: u.decoded, requests: 1, seconds: max(0, time - before.began)))
                }
                runs[s.id] = nil
            }
            guard s.busy else { continue }
            let before = runs[s.id]
            if let before, time > before.seen, s.decoded > before.slot.decoded { rate += (s.decoded - before.slot.decoded) / (time - before.seen) }
            runs[s.id] = Run(slot: s, began: before?.began ?? time, seen: time)
        }
        if rate > 0 { speed = rate }
        return done
    }
    var busy: Bool { !runs.isEmpty }
    var reading: Bool { busy && runs.values.allSatisfy { $0.slot.decoded == 0 } }
}

/// Usage that Localume counted itself, kept by the hour like oMLX does.
func add(_ a: Added, model: String, at time: Double, to history: inout [Record]) {
    let hour = (time / 3600).rounded(.down) * 3600
    if let i = history.lastIndex(where: { $0.time == hour && $0.model == model }) {
        history[i].input += a.input; history[i].cached += a.cached; history[i].output += a.output
        history[i].requests += a.requests; history[i].seconds += a.seconds
    } else {
        history.append(Record(time: hour, model: model, input: a.input, cached: a.cached, output: a.output, requests: a.requests, seconds: a.seconds))
    }
}

/// oMLX can hand a model to Splash to run. Splash is then started with "--model omlx/<id>-<tag>".
func servedBySplash(_ id: String, processes: [Substring]) -> Bool {
    let wanted = "--model omlx/" + NSRegularExpression.escapedPattern(for: id) + "(-[0-9a-f]+)?(:[a-z]+)?( |$)"
    return !id.isEmpty && processes.contains { $0.lowercased().contains("splash") && $0.range(of: wanted, options: .regularExpression) != nil }
}

struct Loaded: Equatable { var model: String, memory = 0.0, expires = "", instance = "" }

/// Ollama's /api/ps, most recently used first.
func ollamaLoaded(_ json: [String: Any]?) -> [Loaded]? {
    (json?["models"] as? [[String: Any]])?.map {
        Loaded(model: $0["name"] as? String ?? "", memory: (($0["size_vram"] ?? $0["size"]) as? NSNumber)?.doubleValue ?? 0, expires: $0["expires_at"] as? String ?? "")
    }.sorted { $0.expires > $1.expires }
}

/// LM Studio's /api/v1/models. Models with nothing in "loaded_instances" are only on disk.
func lmStudioLoaded(_ json: [String: Any]?) -> [Loaded]? {
    (json?["models"] as? [[String: Any]])?.filter { !(($0["loaded_instances"] as? [Any]) ?? []).isEmpty && $0["type"] as? String != "embedding" }
        .map { Loaded(model: $0["key"] as? String ?? "", memory: ($0["size_bytes"] as? NSNumber)?.doubleValue ?? 0, instance: ($0["loaded_instances"] as? [[String: Any]])?.first?["id"] as? String ?? "") }
}

/// The models a llama.cpp server is running. nil if the answer is from something else on that port.
func llamaModels(_ json: [String: Any]?) -> (ids: [String], router: Bool)? {
    guard let data = json?["data"] as? [[String: Any]], !data.isEmpty, data.allSatisfy({ $0["owned_by"] as? String == "llamacpp" }) else { return nil }
    let router = data.contains { $0["status"] != nil }
    let live = data.filter { !router || ($0["status"] as? [String: Any])?["value"] as? String == "loaded" }
    return (live.compactMap { $0["id"] as? String }, router)
}
