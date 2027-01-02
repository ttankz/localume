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

let a = aggregate([ago(0, 10), ago(6, 20), ago(7, 40)], now: now, calendar: cal) { _ in 1 }
check(a.usage.map { $0.output }, [10, 30, 70], "today, 7 days, all")
check(a.usage[0].cached, 100, "cached never exceeds input")
check(a.series.map { $0.count }, [24, 7, 8], "bar counts")
for i in 0..<3 { check(a.series[i].reduce(0) { $0 + $1.u.output }, a.usage[i].output, "bars add up to total \(i)") }
for i in 0..<3 { check(a.series[i].reduce(0) { $0 + $1.models.values.reduce(0, +) }, a.usage[i].total, "coloured slices add up to the total \(i)") }
check(a.series[0][19].u.output, 10, "today bar lands on its hour")
check(a.usage[2].cost, 3, "cost sums")
check(a.costs.map { $0["Qwen 4"] }, [1, 2, 3], "cost of each model, today, 7 days, all")
let part = aggregate([ago(0, 10), ago(0, 10, "Mystery")], now: now, calendar: cal) { $0.model == "Mystery" ? nil : 1 }
check(part.costs[0], ["Qwen 4": 1], "a model with no price has no cost")
check(part.unpriced[0], 110, "and is reported as unpriced")

// What a local model is priced as
let mine = [ModelRule(match: "model-q4", name: "Muse 1.5", price: "meta/muse-glimmer-1.5"), ModelRule(match: "tuned", equivalent: "openai/gpt-6.3-astra"), ModelRule(match: "other", price: "a/b")]
check(equivalent("Qwen4-35B-A3B-Heretic-oQ4e-mtp", [])?.id, "anthropic/claude-opus-4.8", "a local model's frontier match")
check(equivalent("model-Q4_K_M", mine)?.name, "Opus 4.8", "matched through its price id when the file name says nothing")
check(equivalent("hf:org/DeepSeek-V4.1-Flash-IQ2_XXS.gguf", [])?.name, "Opus 4.8", "matched inside a path")
check(equivalent("DeepSeek-V4.1-Flash-1214", [])?.name, "Fable 5.1", "a newer version has its own match")
check(equivalent("gpt-oss:20b", [])?.name, "GPT-4o", "matched by Ollama name")
check(equivalent("gpt-oss:120b", []) == nil, true, "a bigger relative isn't the same model")
check(equivalent("qwen4-tuned", mine)?.id, "openai/gpt-6.3-astra", "your own choice comes first")
check(equivalent("other", mine)?.id, "a/b", "its own price when there is no match")
check(equivalent("mystery", []) == nil, true, "no guess for an unknown model")
check(equivalent("mystery", [], fallback: "x-ai/grok-4.7")?.name, "Grok 4.7", "the fallback from the settings file")

for days in [31, 32, 365, 900, 2000] {
    let r = aggregate([ago(days - 1, 5), ago(0, 7)], now: now, calendar: cal) { _ in 0 }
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

// Codex and Claude Code logs
check(cloudName("claude-opus-5-6"), "Opus 5.6", "Claude name")
check(cloudName("claude-haiku-4-5-20251001"), "Haiku 4.5", "Claude name with a date")
check(cloudName("us.anthropic.claude-3-5-sonnet-20241022-v2:0"), "Sonnet 3.5", "older Claude name, through Bedrock")
check(cloudName("claude-opus-5-6[1m]"), "Opus 5.6", "Claude name with a long context tag")
check(cloudName("gpt-6.3-astra"), "GPT-6.3 Astra", "GPT name")
check(cloudName("codex-auto-review"), "Codex Auto Review", "Codex name")
check(cloudPrice("claude-haiku-4-5-20251001"), "anthropic/claude-haiku-4.5", "Claude price id")
check(cloudPrice("claude-opus-4-20250514"), "anthropic/claude-opus-4", "a date is not a version")
check(cloudPrice("gpt-6.3-astra"), "openai/gpt-6.3-astra", "GPT price id")
check(cloudPrice("glm-5.3:cloud"), nil, "no price for others")
check(["claude-opus-5-6", "glm-5.3:cloud"].map { isCloud($0, provider: nil) }, [true, true], "online models in Claude Code")
check(["qwen4:30b", "gpt-oss:20b", "mlx-community/Qwen4-35B", "Qwen4-35B"].map { isCloud($0, provider: nil) }, [false, false, false, false], "local models in Claude Code")
check(["gpt-6.3-astra", "codex-auto-review"].map { isCloud($0, provider: "openai") }, [true, true], "online models in Codex")
check(isCloud("qwen4-coder", provider: "ollama"), false, "a local model in Codex")
check(isCloud("gpt-oss:20b", provider: "openai"), false, "gpt-oss runs locally")
check(epoch("1970-01-02T00:00:01.500Z"), 86401.5, "log time")
check(epoch("2026-12-29T23:43:04Z"), 1798587784, "log time without fractions")
check(epoch("2026-12-30T00:43:04+01:00"), 1798587784, "log time with a zone")
check(epoch("soon"), nil, "not a time")

let logs = NSTemporaryDirectory() + "localume-logs-\(ProcessInfo.processInfo.processIdentifier)"
let claudeDir = logs + "/claude", codexDir = logs + "/codex/2026/12/29", ledgerFile = logs + "/cloud.sqlite"
for d in [claudeDir, codexDir] { try! FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true) }
func put(_ path: String, _ text: String, add: Bool = false) {
    let old = add ? (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" : ""
    try! (old + text).write(toFile: path, atomically: false, encoding: .utf8)
}
func said(_ id: String, _ out: Int, _ model: String = "claude-opus-5-6", at time: String = "2026-12-29T10:00:00.000Z") -> String {
    #"{"message":{"id":"\#(id)","model":"\#(model)","usage":{"input_tokens":2,"cache_creation_input_tokens":30,"cache_read_input_tokens":100,"output_tokens":\#(out),"cache_creation":{"ephemeral_1h_input_tokens":30,"ephemeral_5m_input_tokens":0}}},"type":"assistant","timestamp":"\#(time)"}"# + "\n"
}
func session(_ time: String, _ provider: String = "openai") -> String { #"{"timestamp":"\#(time)","type":"session_meta","payload":{"id":"x","timestamp":"\#(time)","model_provider":"\#(provider)"}}"# + "\n" }
func turn(_ model: String) -> String { #"{"timestamp":"2026-12-29T10:00:01.000Z","type":"turn_context","payload":{"model":"\#(model)"}}"# + "\n" }
func count(_ time: String, total: Int, input: Int, cached: Int, out: Int) -> String {
    #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"total_tokens":\#(total)},"last_token_usage":{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"output_tokens":\#(out),"total_tokens":\#(input + out)}}}}"# + "\n"
}
func ledger() -> CloudLedger { CloudLedger(path: ledgerFile, claude: [logs + "/claude"], codex: [logs + "/codex", logs + "/archived"]) }
func sum(_ r: [Record]?) -> [Double] { (r ?? []).reduce(into: [0, 0, 0, 0]) { $0[0] += $1.input; $0[1] += $1.cached; $0[2] += $1.output; $0[3] += $1.requests } }

var book = ledger()
check(book.scan()?.count, 0, "nothing logged yet")
check(book.found, false, "no logs found")
put(claudeDir + "/a.jsonl", #"{"type":"user","message":{"content":"\"usage\" in a question"}}"# + "\n" + said("m1", 5) + said("m1", 5) + said("m1", 9) + said("m2", 1) + said("m3", 7, "qwen4:30b"))
check(sum(book.scan()), [264, 200, 10, 2], "one reply on several lines counts once, at its final size; local models are left out")
check(book.found, true, "logs found")
check(book.scan()?.first.map { [$0.wrote ?? 0, $0.long ?? 0] }, [60, 60], "cache writes are kept for the price")
put(claudeDir + "/b.jsonl", said("m1", 9) + said("m2", 1))
check(sum(book.scan()), [264, 200, 10, 2], "a copied conversation adds nothing")
let half = said("m4", 20)
put(claudeDir + "/b.jsonl", String(half.prefix(60)), add: true)
check(sum(book.scan())[3], 2, "half a line waits")
put(claudeDir + "/b.jsonl", String(half.dropFirst(60)), add: true)
check(sum(book.scan()), [396, 300, 30, 3], "and counts once it is whole")
book = ledger()
check(sum(book.scan()), [396, 300, 30, 3], "nothing is counted again after reopening")
try! FileManager.default.removeItem(atPath: claudeDir + "/a.jsonl")
check(sum(ledger().scan()), [396, 300, 30, 3], "usage outlives deleted logs")
try! FileManager.default.removeItem(atPath: ledgerFile)
try! FileManager.default.removeItem(atPath: claudeDir + "/b.jsonl")

let rollout = codexDir + "/rollout-1.jsonl"
put(rollout, session("2026-12-29T10:00:00.000Z") + turn("gpt-6.3-astra") + count("2026-12-29T10:00:05.000Z", total: 110, input: 100, cached: 80, out: 10)
    + count("2026-12-29T10:00:06.000Z", total: 110, input: 100, cached: 80, out: 10) + count("2026-12-29T10:00:09.000Z", total: 230, input: 100, cached: 90, out: 20))
book = ledger()
check(sum(book.scan()), [200, 170, 30, 2], "Codex: a repeated total adds nothing")
put(codexDir + "/rollout-2.jsonl", session("2026-12-29T11:00:00.000Z") + turn("gpt-6.3-astra") + count("2026-12-29T11:00:00.002Z", total: 230, input: 100, cached: 90, out: 20)
    + count("2026-12-29T11:00:07.000Z", total: 335, input: 100, cached: 90, out: 5))
check(sum(book.scan()), [300, 260, 35, 3], "Codex: a continued session doesn't count its past again")
put(codexDir + "/rollout-3.jsonl", session("2026-12-29T12:00:00.000Z", "ollama") + turn("gpt-oss:20b") + count("2026-12-29T12:00:07.000Z", total: 105, input: 100, cached: 0, out: 5))
check(sum(book.scan()), [300, 260, 35, 3], "Codex: local models are left out")
book = ledger(); _ = book.scan()
put(rollout, count("2026-12-29T13:00:09.000Z", total: 331, input: 100, cached: 0, out: 1), add: true)
check(sum(book.scan()), [400, 260, 36, 4], "Codex: carries on with the same model after reopening")
check(Set(book.scan()?.map(\.model) ?? []), ["gpt-6.3-astra"], "Codex: model")
try! FileManager.default.createDirectory(atPath: logs + "/archived", withIntermediateDirectories: true)
try! FileManager.default.moveItem(atPath: rollout, toPath: logs + "/archived/rollout-1.jsonl")
check(sum(book.scan()), [400, 260, 36, 4], "Codex: an archived session isn't counted again")
put(logs + "/archived/rollout-1.jsonl", session("2026-12-29T10:00:00.000Z") + turn("gpt-6.3-astra") + count("2026-12-29T10:00:05.000Z", total: 110, input: 100, cached: 80, out: 10))
check(sum(book.scan()), [400, 260, 36, 4], "Codex: a rewritten log isn't counted again")
put(codexDir + "/rollout-4.jsonl", session("2026-12-29T14:00:00.000Z") + turn("gpt-6.3-astra") + "{\"x\":\"" + String(repeating: "y", count: 3_000_000) + "\"}\n" + count("2026-12-29T14:00:07.000Z", total: 7, input: 5, cached: 0, out: 2))
check(sum(book.scan()), [405, 260, 38, 5], "a very long line is skipped cleanly")
put(ledgerFile, "this is not a database")
check(sum(ledger().scan())[3] > 0, true, "a damaged ledger is put aside and rebuilt")
check(((try? FileManager.default.contentsOfDirectory(atPath: logs)) ?? []).contains { $0.hasPrefix("cloud.sqlite.damaged") }, true, "the damaged one is kept")
try? FileManager.default.removeItem(atPath: logs)

// Cost: cache writes cost more, and an hour-long cache twice the normal price
let paid = Record(time: 0, model: "m", input: 100, cached: 50, output: 10, requests: 1, seconds: 0, wrote: 40, long: 30)
check(Price(i: 1, o: 5, c: 0.1, w: 1.25).cost(paid), 10 + 5 + 12.5 + 60 + 50, "cost with cache writes")
check(Price(i: 1, o: 5, c: 0.1).cost(Record(time: 0, model: "m", input: 100, cached: 500, output: 10, requests: 1, seconds: 0)), 60, "cost without them")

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

// Names: whoever published it isn't the model
check(modelName("Huihui-Qwen3.5-9B-abliterated-4bit", []), "Qwen 3.5", "publisher's name in front")
check(modelName("Meta-Llama-3.1-8B", []), "Llama 3.1", "Meta's too")
check(modelName("gpt-oss-20b-MXFP4", []), "gpt-oss", "gpt-oss keeps its whole name")

// Editing a model in the app
let base = Config(models: [ModelRule(match: "model-q4", name: "Muse 1.5", price: "meta/muse-glimmer-1.5", uncensored: true)], currency: "GBP")
let changedConfig = edited(base, "model-Q4_K_M", name: "My Muse", equivalent: nil, uncensored: false)
check(modelName("model-Q4_K_M", changedConfig.models!), "My Muse", "new name wins")
check(equivalent("model-Q4_K_M", changedConfig.models!)?.name, "Opus 4.8", "its price details are kept")
check(isUncensored("model-Q4_K_M", changedConfig.models!), false, "badge can be switched off")
check(modelName("model-Q4_K_S", changedConfig.models!), "Muse 1.5", "other models keep their rule")
check(edited(changedConfig, "model-Q4_K_M", name: nil, equivalent: "openai/gpt-4o", uncensored: nil).models!.count, 2, "editing twice doesn't pile up")
check(changedConfig.currency, "GBP", "other settings stay")

// Projects, calendar, pace
check(projectName("/Users/a/code/app/src/deep", home: "/Users/a") { $0 == "/Users/a/code/app" }, "app", "a folder inside a repository")
check(projectName("/Users/a/code/app/.claude/worktrees/x", home: "/Users/a") { _ in false }, "app", "a worktree counts as its project")
check(projectName("/Users/a", home: "/Users/a") { _ in true }, "No project", "the home folder is no project")
check(projectName("/private/tmp/x", home: "/Users/a") { _ in false }, "No project", "nor is a scratch folder")
func work(_ days: Int, _ hour: Int, _ output: Double, _ project: String?) -> Record {
    Record(time: cal.date(byAdding: .day, value: -days, to: cal.date(bySettingHour: hour, minute: 0, second: 0, of: now)!)!.timeIntervalSince1970, model: "m,x", input: 0, cached: 0, output: output, requests: 1, seconds: 0, project: project)
}
let p = aggregate([work(0, 9, 5, "app"), work(1, 9, 10, "app"), work(4, 21, 40, "web"), work(29, 9, 7, nil), work(30, 9, 9, nil)], now: now, calendar: cal) { $0.output }
check(p.projects.map { $0["app"]?.output }, [5, 15, 15], "project totals, today, 7 days, all")
check(p.days[4]?.output, 40, "calendar day")
check(p.month.output, 62, "the last 30 days")
check(p.byNow?.output, 10.0 / 7, "an average day up to now")
check(p.later?.cost, 40.0 / 7, "and the rest of it")
check(aggregate([work(0, 9, 5, nil), work(1, 9, 5, nil)], now: now, calendar: cal) { _ in 1 }.byNow?.output, nil, "no pace from a day or two")
let sheet = csv([("Cloud", [work(0, 9, 5, "a\"b"), work(0, 10, 5, "a\"b")], { $0.model }, { $0.output }), ("Local", [work(1, 9, 1, nil)], { _ in "m" }, { _ in nil })], currency: "GBP", calendar: cal).split(separator: "\n")
check(sheet.count, 3, "one line per day, model and project")
check(String(sheet[2]), "2026-06-15,Cloud,\"m,x\",\"a\"\"b\",2,0,0,10,10.0000", "quotes and commas are safe")
check(String(sheet[1]), "2026-06-14,Local,m,,1,0,0,1,", "unknown price is left empty")

// Plan limits
func limitLine(_ time: String, _ used: Int, _ id: String = "codex") -> String {
    #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count","info":null,"rate_limits":{"limit_id":"\#(id)","primary":{"used_percent":\#(used).0,"window_minutes":10080,"resets_at":2000000000},"secondary":{"used_percent":5,"window_minutes":300,"resets_in_seconds":60}}}}"# + "\n"
}
let first = codexLimits(Data(limitLine("2026-06-15T10:00:00Z", 36).utf8))!
check(first.map(\.window), ["5 hours", "Week"], "windows, shortest first")
check(first[1].used, 36, "percent used")
check(first[0].resets, first[0].at + 60, "older logs count down instead")
check(codexLimits(Data(limitLine("2026-06-15T10:00:00Z", 36, "one-model").utf8)), nil, "a single model's limit isn't the plan's")
check(first[1].now(2000000001).used, 0, "full again after the reset")
let limitFiles = ["a", "b"].map { NSTemporaryDirectory() + "localume-limit-\($0)-\(getpid())" }
try! (limitLine("2026-06-15T10:00:00Z", 30) + limitLine("2026-06-15T12:00:00Z", 50) + limitLine("2026-06-15T12:01:00Z", 99, "premium")).write(toFile: limitFiles[0], atomically: true, encoding: .utf8)
try! limitLine("2026-06-15T11:00:00Z", 40).write(toFile: limitFiles[1], atomically: true, encoding: .utf8)
check(newestCodexLimits(limitFiles + ["/nowhere"]).last?.used, 50, "the newest report wins")

// Claude Code's limits, as it saves them
func claudeFile(_ at: Int, _ used: Int, _ extra: String = "") -> String {
    #"{"oauthAccount":{"x":1},"cachedUsageUtilization":{"fetchedAtMs":\#(at)000,"utilization":{"five_hour":{"utilization":\#(used),"resets_at":"2027-01-02T02:30:00+00:00"},"seven_day":null\#(extra)}}}"#
}
let saved = claudeLimits(Data(claudeFile(5, 34, #","limits":[{"kind":"session","percent":34,"resets_at":"2027-01-02T02:30:00+00:00"},{"kind":"weekly_all","percent":37,"resets_at":null},{"kind":"weekly_scoped","percent":9,"scope":{"model":{"display_name":"Fable"}}},{"kind":"new","percent":1}]"#).utf8))!
check(saved.map(\.name), ["Claude Code 5 hours", "Claude Code Week", "Claude Code Week Fable"], "the session, the week and one model's week")
check(saved.map(\.used), [34, 37, 9], "percent used")
check(saved[0].resets, 1_798_857_000, "when it resets")
check(saved[0].at, 5, "and when that was")
check(claudeLimits(Data(claudeFile(5, 34).utf8)), [Limit(tool: "Claude Code", minutes: 300, used: 34, resets: 1_798_857_000, at: 5)], "the older form")
check(claudeLimits(Data("{}".utf8)), [], "none saved yet")
check(claudeLimits(Data("{ half".utf8)), nil, "unreadable isn't the same as none")
check([cloudTool("claude-opus-5-6"), cloudTool("gpt-6.3-astra"), cloudTool("codex"), cloudTool("glm-5:cloud")], ["Claude Code", "Codex", "Codex", "Other"], "which tool a model belongs to")

// Asking Claude Code for them
check(askDue(age: 100, sinceLast: 9999, misses: 0, looking: true, needed: false), false, "fresh enough")
check(askDue(age: 200, sinceLast: 9999, misses: 0, looking: true, needed: false), true, "old, and someone is looking")
check(askDue(age: 200, sinceLast: 9999, misses: 0, looking: false, needed: true), false, "in the background it can wait")
check(askDue(age: 901, sinceLast: 9999, misses: 0, looking: false, needed: true), true, "but not for ever")
check(askDue(age: .infinity, sinceLast: 9999, misses: 0, looking: false, needed: false), false, "never if nobody needs it")
check(askDue(age: .infinity, sinceLast: 1000, misses: 3, looking: true, needed: true), false, "less often when it doesn't help")
let pretend = NSTemporaryDirectory() + "localume-claude-\(getpid())"
try! FileManager.default.createDirectory(atPath: pretend, withIntermediateDirectories: true)
try! claudeFile(100, 34).write(toFile: pretend + "/file", atomically: true, encoding: .utf8)
func command(_ name: String, _ script: String) -> String {
    let path = pretend + "/" + name
    try! ("#!/bin/sh\n" + script).write(toFile: path, atomically: true, encoding: .utf8)
    try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
    return path
}
let noHelp = command("old", "exit 1"), helps = command("new", "[ \"$1 $2 $3\" = '-p /usage --safe-mode' ] && [ -z \"$ANTHROPIC_API_KEY\" ] && printf '%s' '\(claudeFile(900, 50))' > '\(pretend)/file'")
let asker = ClaudeAsker(file: pretend + "/file") { [noHelp, helps] }, old = claudeLimits(FileManager.default.contents(atPath: pretend + "/file"))!
func waitForAnswer() { for _ in 0..<200 where asker.isAsking { usleep(20_000) } }
check(asker.ask(old, looking: false, needed: false, at: Date()), false, "nobody needs it")
check(asker.ask(old, looking: true, needed: false, at: Date()), true, "asks")
check(asker.ask(old, looking: true, needed: false, at: Date() + 9999), false, "one at a time")
waitForAnswer()
check(asker.ask(old, looking: true, needed: false, at: Date() + 200), false, "the first copy didn't help, so it waits longer")
check(asker.ask(old, looking: true, needed: false, at: Date() + 400), true, "then tries the other")
waitForAnswer()
check(claudeLimits(FileManager.default.contents(atPath: pretend + "/file"))?.first?.used, 50, "which brings new figures")
try? FileManager.default.removeItem(atPath: pretend)

// When a limit runs out
func five(_ used: Double, _ at: Double, resets: Double = 18000) -> Limit { Limit(tool: "Claude Code", minutes: 300, used: used, resets: resets, at: at) }
check(runsOut(five(50, 7200), at: 7200), 14400, "half used after two hours lasts two more")
check(runsOut(five(30, 7200), at: 7200), nil, "this lasts until it resets")
check(runsOut(five(50, 600), at: 600), nil, "too early to say")
check(runsOut(five(3, 1000), at: 1000), nil, "too little used to say")
check(runsOut(five(50, 7200), at: 9100), nil, "not in use any more")
check(runsOut(five(100, 7200), at: 7200), nil, "used up already")
check(runsOut(five(50, 7200), at: 18001), nil, "over already")
check(runsOut(five(60, 7200), before: five(40, 6000), at: 7200), 9600, "the last hour counts more than the average")
check(runsOut(five(60, 7200), before: five(60, 6000), at: 7200), nil, "nothing used lately")
check(runsOut(five(99.9, 7200), at: 7900), 7900, "never in the past")
let weekLimit = Limit(tool: "Codex", minutes: 10080, used: 50, resets: 604800, at: 172800)
check(runsOut(weekLimit, at: 172800), 345600, "a week, by its average")
check(runsOut(weekLimit, at: 172800 + 40000), 345600, "a week needs no fresh report")
var pace = Pace()
pace.see([five(40, 6000)]); pace.see([five(40, 6000)]); pace.see([five(60, 7200)])
check(pace.before(five(60, 7200))?.used, 40, "what it was earlier")
pace.see([five(70, 9900)]); check(pace.before(five(70, 9900))?.at, 7200, "no more than an hour back")
pace.see([five(2, 18100, resets: 36000)]); check(pace.before(five(2, 18100))?.used, 2, "a new window starts over")
check(runningLow([five(50, 0), five(91, 0)], ends: [:], at: 0)?.used, 91, "nearly used up")
check(runningLow([five(50, 0)], ends: ["Claude Code 5 hours": 2000], at: 0)?.used, 50, "about to run out")
check(runningLow([five(50, 0)], ends: ["Claude Code 5 hours": 9000], at: 0), nil, "not yet")
check(runningLow([five(95, 0)], ends: [:], at: 18001), nil, "has reset")
check(runningLow([five(95, 0)], ends: [:], at: 17700), nil, "back in a moment")
check(runningLow([Limit(tool: "Claude Code", minutes: 10080, used: 99, resets: 9, at: 0, model: "Fable")], ends: [:], at: 0), nil, "one model's limit doesn't stop the rest")

// The handover
let desk = NSTemporaryDirectory() + "localume-work-\(getpid())", there = desk + "/it's a project"
try! FileManager.default.createDirectory(atPath: there + "/.git", withIntermediateDirectories: true)
func logFile(_ name: String, _ lines: [[String: Any]]) -> String {
    let path = desk + "/" + name
    try! lines.map { String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) }.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    return path
}
func turn(_ type: String, _ content: Any, _ more: [String: Any] = [:]) -> [String: Any] { ["type": type, "cwd": there, "message": ["role": type, "content": content]].merging(more) { $1 } }
let claudeLog = logFile("a.jsonl", [turn("user", "before the summary"), turn("user", "SUMMARY", ["isCompactSummary": true]), turn("user", "fix the login"), turn("user", "<system-reminder>x</system-reminder>"),
    turn("user", [["type": "text", "text": "<system-reminder>secret</system-reminder>and the logout"]]), turn("user", [["type": "tool_result", "content": "file contents"]]), turn("user", "hidden", ["isMeta": true]),
    turn("assistant", [["type": "thinking", "thinking": "hmm"], ["type": "text", "text": "Login is fixed."]]), turn("assistant", [["type": "text", "text": "from a helper"]], ["isSidechain": true])])
let words = lastWords(claudeLog, codex: false)
check(words.asked, ["fix the login", "and the logout"], "what you asked, without notes from the system")
check(words.said, ["Login is fixed."], "what it said, without thoughts, tools and helpers")
check(words.summary, "SUMMARY", "the summary")
func item(_ role: String, _ text: String) -> [String: Any] { ["type": "response_item", "payload": ["type": "message", "role": role, "content": [["type": "input_text", "text": text]]]] }
let codexLog = logFile("b.jsonl", [["type": "session_meta", "payload": ["cwd": "/gone"]], ["type": "turn_context", "payload": ["cwd": there]], item("developer", "rules"), item("user", "<environment_context>x</environment_context>"), item("user", "add a test"), item("assistant", "Added.")])
check(lastWords(codexLog, codex: true).asked, ["add a test"], "the same from Codex"); check(lastWords(codexLog, codex: true).said, ["Added."], "and its answer")
check(sessionFolder(codexLog, codex: true), there, "where it was last")
let goneLog = logFile("c.jsonl", [turn("user", "x", ["cwd": "/nowhere/at/all"])])
// The test folder is a scratch folder, which has no project, so a link from elsewhere stands in for one
check(recentWork([(goneLog, false, 3), (claudeLog, false, 2)], home: "/Users/x"), [], "folders that are gone, and scratch folders, are left out")
let job = Work(tool: "Codex", folder: there, project: "p", file: codexLog, at: 0), opening = handover(job, (["do a\nthing", String(repeating: "x", count: 5000)], ["done"], ""))
check(opening.hasPrefix("I was working on this project with Codex") && opening.contains("- do a\nthing") && opening.contains("done") && !opening.contains("Summary"), true, "the first message")
check(opening.count < 2500, true, "stays short")

// The model that takes over
let stands = bestStands(omlxStands(["models": [["id": "draft", "loaded": false, "model_type": "llm"], ["id": "big", "loaded": true, "model_type": "vlm", "max_context_window": 131072], ["id": "e", "loaded": true, "model_type": "embedding"]]], url: "u", key: "k")
    + ollamaStands(loaded: ["models": [["name": "small", "context_length": 32768]]], all: ["models": [["name": "small"], ["name": "other"]]], url: "o")
    + lmStudioStands(["models": [["key": "lm", "type": "llm", "loaded_instances": [["id": "lm:2", "config": ["context_length": 70000]]]], ["key": "off", "type": "llm", "loaded_instances": []]]], url: "l"))
check(stands.map(\.id).sorted(), ["big", "lm:2", "small"], "loaded ones, without drafts and embeddings"); check(stands.last?.id, "small", "too little room comes last"); check(stands.last?.context, 32768, "how much room")
check(bestStands([Stand(engine: "", id: "a", name: "", url: "", used: 5), Stand(engine: "", id: "b", name: "", url: "", used: 9)]).map(\.id), ["b", "a"], "otherwise the one you use most")

// Starting it, with names that need care
let note = desk + "/the 'note'", script = desk + "/start", out = desk + "/out"
let fake = desk + "/claude"; try! "#!/bin/sh\n{ pwd; echo \"$ANTHROPIC_BASE_URL|$ANTHROPIC_AUTH_TOKEN|$ANTHROPIC_MODEL|$ANTHROPIC_API_KEY|$CLAUDE_CODE_MAX_CONTEXT_TOKENS|$CLAUDE_CODE_MAX_OUTPUT_TOKENS\"; printf '%s;' \"$@\"; } > '\(out)'; cp \"$5\" '\(out).mine'".write(toFile: fake, atomically: true, encoding: .utf8)
try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fake)
try! "say $(whoami) `id` \"it's\"\n$HOME".write(toFile: note, atomically: true, encoding: .utf8)
try! startScript(claude: fake, folder: there, model: Stand(engine: "", id: "m'$(x)", name: "M", url: "http://u", key: "k'y", context: 100000), message: note).write(toFile: script, atomically: true, encoding: .utf8)
let run = Process(); run.executableURL = URL(fileURLWithPath: "/bin/zsh"); run.arguments = [script]; run.environment = ["ANTHROPIC_API_KEY": "real", "TERM": "dumb", "PATH": "/usr/bin:/bin"]; run.standardOutput = FileHandle.nullDevice
try! run.run(); run.waitUntilExit()
let got = ((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").split(separator: "\n", maxSplits: 2).map(String.init)
check(got.first?.hasSuffix("/it's a project"), true, "in the project")
check(got.dropFirst().first, "http://u|k'y|m'$(x)||100000|8192", "the local model and nothing of yours")
let args = got.last?.split(separator: ";", maxSplits: 5).map(String.init) ?? []
check(args.count == 6 ? Array(args[0..<4]) : [], ["--strict-mcp-config", "--permission-mode", "default", "--settings"], "asks before changing anything")
check(args.last, "--model;m'$(x);say $(whoami) `id` \"it's\"\n$HOME;", "the message as it is, and nothing in it is run")
// Settings files can name another server or key; these are given to Claude Code to win over them
func given() -> [String: Any] { (try? JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: out + ".mine")))) as? [String: Any] ?? [:] }
let forced = given()["env"] as? [String: String] ?? [:]
check([forced["ANTHROPIC_BASE_URL"], forced["ANTHROPIC_AUTH_TOKEN"], forced["ANTHROPIC_DEFAULT_HAIKU_MODEL"], forced["ANTHROPIC_API_KEY"], given()["apiKeyHelper"] as? String],
      ["http://u", "k'y", "m'$(x)", "", ""], "settings files can't send it elsewhere")
check(args.count == 6 && !FileManager.default.fileExists(atPath: args[4]), true, "its settings, with the key in them, are gone afterwards")

// A server whose model can't take Claude Code's system message in the middle gets it folded into yours, and only then
let picky = desk + "/picky.py"; try! """
from http.server import *; import json, sys
class A(BaseHTTPRequestHandler):
    def do_POST(s):
        m = json.loads(s.rfile.read(int(s.headers['content-length'])))['messages']
        bad = sys.argv[1] == 'picky' and any(x['role'] == 'system' for x in m)
        b = json.dumps(m).encode(); s.send_response(500 if bad else 200); s.send_header('content-length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def do_GET(s):
        n = 8192 if sys.argv[1] == 'small' else 131072
        b = json.dumps({"models": [{"key": "e", "loaded_instances": []}, {"key": "m", "name": "m", "context_length": n, "loaded_instances": [{"id": "m", "config": {"context_length": n}}]}]}).encode()
        s.send_response(200); s.send_header('content-length', str(len(b))); s.end_headers(); s.wfile.write(b)
    def log_message(*a): pass
h = HTTPServer(('127.0.0.1', 0), A); print(h.server_port, flush=True); h.serve_forever()
""".write(toFile: picky, atomically: true, encoding: .utf8)
try! "#!/bin/sh\necho $ANTHROPIC_BASE_URL > '\(out)'\ncp \"$5\" '\(out).mine'\ncurl -s $ANTHROPIC_BASE_URL/v1/messages -d '{\"messages\":[{\"role\":\"user\",\"content\":\"a\"},{\"role\":\"system\",\"content\":[{\"type\":\"text\",\"text\":\"b\"}]}]}' >> '\(out)'".write(toFile: fake, atomically: true, encoding: .utf8)
for kind in ["picky", "easy"] {
    let server = Process(), said = Pipe(); server.executableURL = URL(fileURLWithPath: "/usr/bin/env"); server.arguments = ["python3", picky, kind]; server.standardOutput = said; try! server.run()
    let address = "http://127.0.0.1:" + String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    try! "x".write(toFile: note, atomically: true, encoding: .utf8)
    try! startScript(claude: fake, folder: there, model: Stand(engine: "llama.cpp", id: "m", name: "M", url: address, context: 65536), message: note).write(toFile: script, atomically: true, encoding: .utf8)
    let go = Process(); go.executableURL = URL(fileURLWithPath: "/bin/zsh"); go.arguments = [script]; go.environment = ["TERM": "dumb", "PATH": "/usr/bin:/bin", "http_proxy": "http://127.0.0.1:1", "HTTP_PROXY": "http://127.0.0.1:1"]; go.standardOutput = FileHandle.nullDevice   // a proxy must not get in the way
    try! go.run(); go.waitUntilExit(); server.terminate()
    let lines = ((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").split(separator: "\n", maxSplits: 1).map(String.init)
    check(lines.first == address, kind == "easy", "\(kind): goes straight there only if it can")
    check((given()["env"] as? [String: String])?["ANTHROPIC_BASE_URL"], lines.first, "\(kind): and its settings say the same")
    let sent = (try? JSONSerialization.jsonObject(with: Data((lines.last ?? "").utf8))) as? [[String: Any]] ?? []
    check(sent.map { $0["role"] as? String ?? "" }, kind == "easy" ? ["user", "system"] : ["user"], "\(kind): what the server gets")
}

// LM Studio's real context is only known once the model is loaded
for (kind, room) in [("small", ""), ("easy", "131072")] {
    let server = Process(), said = Pipe(); server.executableURL = URL(fileURLWithPath: "/usr/bin/env"); server.arguments = ["python3", picky, kind]; server.standardOutput = said; try! server.run()
    let address = "http://127.0.0.1:" + String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    try! "x".write(toFile: note, atomically: true, encoding: .utf8); try! "".write(toFile: out, atomically: true, encoding: .utf8)
    try! "#!/bin/sh\necho $CLAUDE_CODE_MAX_CONTEXT_TOKENS > '\(out)'".write(toFile: fake, atomically: true, encoding: .utf8)
    try! startScript(claude: fake, folder: there, model: Stand(engine: "LM Studio", id: "m", name: "M", url: address), message: note).write(toFile: script, atomically: true, encoding: .utf8)
    let go = Process(); go.executableURL = URL(fileURLWithPath: "/bin/zsh"); go.arguments = [script]; go.environment = ["TERM": "dumb", "PATH": "/usr/bin:/bin"]; go.standardOutput = FileHandle.nullDevice
    try! go.run(); go.waitUntilExit(); server.terminate()
    check(((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), room, "LM Studio, \(kind) context")
}
// Ollama: its context is read after loading, and too little stops it there
for (kind, room) in [("small", ""), ("easy", "131072|http")] {
    let server = Process(), said = Pipe(); server.executableURL = URL(fileURLWithPath: "/usr/bin/env"); server.arguments = ["python3", picky, kind]; server.standardOutput = said; try! server.run()
    let address = "http://127.0.0.1:" + String(decoding: said.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    try! "x".write(toFile: note, atomically: true, encoding: .utf8); try! "".write(toFile: out, atomically: true, encoding: .utf8)
    try! "#!/bin/sh\necho \"$CLAUDE_CODE_MAX_CONTEXT_TOKENS|$(grep -o http \"$5\" | head -1)\" > '\(out)'".write(toFile: fake, atomically: true, encoding: .utf8)
    try! startScript(claude: fake, folder: there, model: Stand(engine: "Ollama", id: "m", name: "M", url: address), message: note).write(toFile: script, atomically: true, encoding: .utf8)
    let go = Process(); go.executableURL = URL(fileURLWithPath: "/bin/zsh"); go.arguments = [script]; go.environment = ["TERM": "dumb", "PATH": "/usr/bin:/bin"]; go.standardOutput = FileHandle.nullDevice
    try! go.run(); go.waitUntilExit(); server.terminate()
    check(((try? String(contentsOfFile: out, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines), room, "Ollama, \(kind) context")
}
check([note, script].contains { FileManager.default.fileExists(atPath: $0) }, false, "both files are gone")
try? FileManager.default.removeItem(atPath: desk)

// Alerts
var alerts = Alerts()
func weekly(_ used: Double, _ resets: Double = 100_000) -> [Limit] { [Limit(tool: "Codex", minutes: 10080, used: used, resets: resets, at: 0)] }
check(alerts.limits(weekly(79), at: 0).count, 0, "nothing under 80%")
check(alerts.limits(weekly(81), at: 0).first?.title, "81% of Codex's weekly limit is used", "80% alert")
check(alerts.limits(weekly(85, 100_003), at: 0).count, 0, "said once, even if the reset time wobbles")
alerts = try! JSONDecoder().decode(Alerts.self, from: JSONEncoder().encode(alerts))
check(alerts.limits(weekly(85), at: 0).count, 0, "and not again after a restart")
check(alerts.limits(weekly(96), at: 0).count, 1, "95% alert")
check(alerts.limits(weekly(96), at: 100_001).map(\.title), ["Codex's weekly limit has reset"], "reset alert")
check(alerts.limits(weekly(96), at: 100_002).count, 0, "once")
check(alerts.limits([Limit(tool: "Claude Code", minutes: 300, used: 80, resets: 200_000, at: 0), Limit(tool: "Claude Code", minutes: 10080, used: 95, resets: 300_000, at: 0, model: "Fable")], at: 100_003).map(\.title), ["80% of Claude Code's 5-hour limit is used", "95% of Claude Code's weekly Fable limit is used"], "each limit by its own name")
check(alerts.work(busy: true, model: "Qwen 4", at: 0).count + alerts.work(busy: false, model: "", at: 50).count + alerts.work(busy: true, model: "", at: 60).count + alerts.work(busy: false, model: "", at: 130).count + alerts.work(busy: false, model: "", at: 140).count, 0, "a short gap isn't the end")
check(alerts.work(busy: false, model: "", at: 151), [Notice(title: "Qwen 4 has finished", body: "It worked for 2 min.")], "finished")
_ = alerts.work(busy: true, model: "x", at: 200); _ = alerts.work(busy: false, model: "x", at: 230)
check(alerts.work(busy: false, model: "x", at: 300).count, 0, "nothing for quick answers")
check(alerts.questions(["Needs a"]).count + alerts.questions(["Needs a"]).count, 1, "a question is asked once")
check([30, 3600, 3900, 90_000, 400_000].map { span($0) }, ["1 min", "1 h", "1 h 5 min", "1 day 1 h", "5 days"], "lengths of time")

print(failures == 0 ? "All tests passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
