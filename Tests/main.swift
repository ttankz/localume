import Foundation
import SQLite3

var failures = 0
func check<T: Equatable>(_ got: T, _ want: T, _ what: String) {
    if got != want { failures += 1; print("FAIL \(what): got \(got), want \(want)") }
}

// Model names come from whatever the engine calls the model
check(modelName("Qwen4-35B-A3B-Heretic-oQ4e-mtp", []), "Qwen 4", "name joined version")
check(modelName("hf:org/Repo/DeepSeek-V4.1-Flash-IQ2_XXS-00001-of-00007.gguf", []), "DeepSeek V4.1", "name from gguf path")
check(modelName("Devstral-Small-2-24B-4bit", []), "Devstral", "name without version")
check(modelName("model-Q4_K_M", []), "model-Q4_K_M", "generic file name is kept whole")
check(modelName("model-Q4_K_M", [ModelRule(match: "model-q4_k_m", name: "My Model")]), "My Model", "config overrides name")
check(isUncensored("Foo-Abliterated-4bit", []), true, "uncensored by name")
check(isUncensored("model-Q4_K_M", []), false, "no personal assumption")

var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "Europe/London")!
let now = cal.date(from: DateComponents(year: 2026, month: 6, day: 15, hour: 19, minute: 30))!
func ago(_ days: Int, _ output: Double, _ model: String = "Qwen4-35B") -> Record {
    Record(time: cal.date(byAdding: .day, value: -days, to: now)!.timeIntervalSince1970, model: model, input: 100, cached: 500, output: output, requests: 1, seconds: 2)
}

let a = aggregate([ago(0, 10), ago(6, 20), ago(7, 40)], now: now, calendar: cal) { _ in (1, 2) }
check(a.usage.map { $0.output }, [10, 30, 70], "today, 7 days, all")
check(a.usage[0].cached, 100, "cached never exceeds input")
check(a.series.map { $0.count }, [24, 7, 8], "bar counts")
for i in 0..<3 { check(a.series[i].reduce(0) { $0 + $1.u.output }, a.usage[i].output, "bars add up to total \(i)") }
for i in 0..<3 { check(a.series[i].reduce(0) { $0 + $1.models.values.reduce(0, +) }, a.usage[i].total, "coloured slices add up to the total \(i)") }
check(a.series[0][19].u.output, 10, "today bar lands on its hour")
check(a.usage[2].cost, 3, "cost sums")

for days in [31, 32, 365, 900, 2000] {
    let r = aggregate([ago(days - 1, 5), ago(0, 7)], now: now, calendar: cal) { _ in (0, 0) }
    check(r.series[2].count <= 31, true, "\(days) days of history still fits the chart (\(r.series[2].count) bars)")
    check(r.series[2].reduce(0) { $0 + $1.u.output }, 12, "\(days) days: nothing dropped")
}

check(roundTop(0), 1, "empty chart")
check(roundTop(91_000), 100_000, "axis top")
check(barHeights([1_000_000, 10], top: 2_000_000, high: 78)[1], 2, "a tiny slice is still visible")
check(barHeights([0, 10], top: 20, high: 78)[0], 0, "zero stays zero")

// The blob: rests as one slot, stretches in the middle of a move
func edges(_ p: Double, _ f: Double, _ t: Double) -> [Double] { let e = blobEdges(p, from: f, to: t); return [e.lo, e.hi] }
check(edges(0, 0, 1), [0, 1], "blob at start")
check(edges(1, 0, 1), [1, 2], "blob at end")
check(edges(0.5, 0, 1), [0.25, 1.75], "leading edge runs ahead")
check(edges(0.5, 1, 0), [0.25, 1.75], "same stretch going back")
check(edges(2, 2, 2), [2, 3], "not moving")
check(edges(1.25, 0, 1), [1.25, 2.25], "a spring overshoot still bounces")

// Other engines
check(modelName("gpt-oss:20b", []), "gpt-oss 20b", "Ollama tag")
check(modelName("llama3.2:latest", []), "llama3.2", "Ollama latest")
check(modelName("org/DeepSeek-V4.1-GGUF:Q4_K_M", []), "DeepSeek V4.1", "llama.cpp -hf name")
let slot = #"[{"id":0,"id_task":7,"is_processing":true,"n_prompt_tokens":167,"n_prompt_tokens_processed":10,"n_prompt_tokens_cache":0,"next_token":[{"n_decoded":157}]}]"#
let parsedSlot = slots(try! JSONSerialization.jsonObject(with: Data(slot.utf8)))
check(parsedSlot.first?.decoded, 157, "reads a busy llama.cpp slot")
var w = SlotWatch()
func at(_ task: Int, _ busy: Bool, _ total: Double, _ decoded: Double) -> [Slot] { [Slot(id: 0, task: task, busy: busy, total: total, processed: 10, cached: 5, decoded: decoded)] }
check(w.see(at(1, true, 15, 0), at: 100).count, 0, "started")
check(w.reading, true, "no words yet means reading")
_ = w.see(at(1, true, 115, 100), at: 102)
check(w.speed, 50, "live speed")
let finished = w.see(at(1, false, 135, 0), at: 103)
check(finished.first?.output, 120, "idle slot's total fills in the tail")
check(finished.first?.input, 15, "input includes cached")
check(w.busy, false, "finished")
_ = w.see(at(2, true, 35, 20), at: 110)
check(w.see(at(3, true, 20, 5), at: 111).first?.output, 20, "a new task ends the old one")
let page1 = metrics("# HELP x\nllamacpp:prompt_tokens_total 10\nllamacpp:tokens_predicted_total 40\n")
let page2 = ["prompt_tokens_total": 12.0, "prompt_tokens_cached_total": 10, "tokens_predicted_total": 80]
check(added(from: page1, to: page2)?.input, 12, "counter change, cached included")
check(added(from: page1, to: page2)?.output, 40, "counter change")
check(added(from: page1, to: page1) == nil, true, "nothing new")
check(added(from: page2, to: page1)?.output, 40, "a restarted server counts from zero")
var kept: [Record] = []
add(Added(input: 1, output: 2, requests: 1), model: "m", at: 7205, to: &kept)
add(Added(input: 1, output: 3, requests: 1), model: "m", at: 7300, to: &kept)
check(kept.count, 1, "one row an hour"); check(kept.first?.output, 5, "summed")
func object(_ s: String) -> [String: Any]? { try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] }
check(ollamaLoaded(object(#"{"models":[{"name":"a","size_vram":5,"expires_at":"1"},{"name":"b","size":9,"expires_at":"2"}]}"#))?.map(\.model), ["b", "a"], "most recent Ollama model first")
check(lmStudioLoaded(object(#"{"models":[{"key":"disk","loaded_instances":[]},{"key":"in","type":"llm","size_bytes":7,"loaded_instances":[{"id":"x"}]}]}"#))?.map(\.model), ["in"], "only loaded LM Studio models")
check(llamaModels(object(#"{"data":[{"id":"q","owned_by":"llamacpp"}]}"#))?.ids, ["q"], "a llama.cpp server")
check(llamaModels(object(#"{"data":[{"id":"q","owned_by":"library"}]}"#)) == nil, true, "something else on the port")
check(llamaModels(object(#"{"data":[{"id":"a","owned_by":"llamacpp","status":{"value":"unloaded"}},{"id":"b","owned_by":"llamacpp","status":{"value":"loaded"}}]}"#))?.ids, ["b"], "router: loaded ones only")

let ps: [Substring] = ["python3 -m server.server /x --model omlx/model-Q4_K_M-3f5f4460:split --binary /opt/homebrew/bin/splash"]
check(servedBySplash("model-Q4_K_M", processes: ps), true, "oMLX model running on Splash")
check(servedBySplash("Qwen4", processes: ps), false, "another model is oMLX's own")
check(servedBySplash("model-Q4", processes: ps), false, "part of an id doesn't count")

// Updates
check(versionNumber("v1.10"), "1.10", "tag to version")
check(versionNumber("1.4.2"), "1.4.2", "tag without v")
check(versionNumber("v2-beta") == nil, true, "only plain versions")
check(versionNumber("1.0</string>") == nil, true, "a tag can't smuggle text into the app")
check(isNewer("1.10", than: "1.9"), true, "1.10 is after 1.9")
check(isNewer("1.3", than: "1.3"), false, "same version")
check(isNewer("1.2", than: "1.3"), false, "older version")
let noon = Date(timeIntervalSince1970: 1_000_000)
check(checkDue(last: nil, now: noon), true, "first check")
check(checkDue(last: noon, now: noon + 3600), false, "not twice in a day")
check(checkDue(last: noon, now: noon + 86400), true, "a day later")
check(checkDue(last: noon, now: noon - 60), true, "clock set back")
check((try? release(from: Data(#"{"tag_name":"v1.4","tarball_url":"https://example.invalid/t"}"#.utf8)))?.version, "1.4", "reads a release")
check((try? release(from: Data(#"{"message":"Not Found"}"#.utf8))) == nil, true, "no release yet")

// A query that cannot finish must say so, not hand back part of the answer
let path = NSTemporaryDirectory() + "localume-test-\(ProcessInfo.processInfo.processIdentifier).sqlite"
var db: OpaquePointer?
sqlite3_open(path, &db)
sqlite3_exec(db, "create table t(x); insert into t values (1), (-9223372036854775808)", nil, nil, nil)
sqlite3_close(db)
check(rows(path, "select x from t")?.count, 2, "complete read")
check(rows(path, "select abs(x) from t") == nil, true, "failed read is nil, not partial")
check(rows(path + ".missing", "select 1") == nil, true, "missing database")
try? FileManager.default.removeItem(atPath: path)

print(failures == 0 ? "All tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
