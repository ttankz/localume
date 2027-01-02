// When a plan runs out: when that will be, and carrying on with a model on this Mac. No UI, no network.
import Foundation

// MARK: - Forecast

/// What the limits were a little earlier, to see how fast they are being used. Kept only while the app runs.
struct Pace {
    private var seen: [String: [Limit]] = [:]
    mutating func see(_ all: [Limit]) {
        for l in all {
            var old = seen[l.name] ?? []
            if let last = old.last {
                if l.at <= last.at { continue }
                if l.used < last.used || abs((l.resets ?? 0) - (last.resets ?? 0)) > 900 { old = [] }   // a new window
            }
            old.append(l)
            seen[l.name] = old.filter { l.at - $0.at <= 3600 }
        }
    }
    func before(_ l: Limit) -> Limit? { seen[l.name]?.first }
}

/// When it runs out at this pace, or nil if it lasts until the reset or there is too little to go on.
/// A short window goes by the last hour if that is known; a week by its average, as nobody works around the clock.
func runsOut(_ l: Limit, before: Limit? = nil, at time: Double) -> Double? {
    guard let resets = l.resets, resets > time, l.used > 0, l.used < 100 else { return nil }
    let length = l.minutes * 60, short = l.minutes < 1440, gone = l.at - (resets - length)
    if short, time - l.at > 1800 { return nil }   // nothing heard for a while, so probably not in use
    var rate = 0.0
    if short, let b = before, l.at - b.at >= 600 { rate = (l.used - b.used) / (l.at - b.at) }
    else if gone >= (short ? 900 : 86400), l.used >= 5 { rate = l.used / gone }
    guard rate > 0 else { return nil }
    let end = l.at + (100 - l.used) / rate
    return end < resets - 60 ? max(time, end) : nil
}

/// The limit to worry about, if there is one: nearly used up, or about to be, and not back in a moment. Limits of a single model don't stop the rest.
func runningLow(_ all: [Limit], ends: [String: Double], at time: Double) -> Limit? {
    all.filter { l in l.model.isEmpty && (l.resets ?? 0) > time + 600 && (l.used >= 90 || (ends[l.name].map { $0 - time <= 2700 } ?? false)) }
        .max { ($0.used, $0.resets ?? 0) < ($1.used, $1.resets ?? 0) }
}

// MARK: - What you were working on

struct Work: Equatable { var tool: String, folder: String, project: String, file: String, at: Double }

/// The last lines of a log, whole ones only.
private func ending(_ file: String, _ bytes: UInt64) -> [Data] {
    guard let f = FileHandle(forReadingAtPath: file) else { return [] }
    defer { try? f.close() }
    let size = (try? f.seekToEnd()) ?? 0, from = size > bytes ? size - bytes : 0
    guard (try? f.seek(toOffset: from)) != nil, let d = try? f.readToEnd() else { return [] }
    let lines = d.split(separator: 10)
    return (from > 0 ? lines.dropFirst() : lines[...]).map { Data($0) }
}
private func json(_ line: Data) -> [String: Any]? { (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] }

/// The folder a session was last in.
func sessionFolder(_ file: String, codex: Bool) -> String? {
    for bytes in [200_000, 4_000_000] as [UInt64] {
        for line in ending(file, bytes).reversed() where line.range(of: Data(#""cwd""#.utf8)) != nil {
            guard let d = json(line) else { continue }
            if let f = codex ? (d["payload"] as? [String: Any])?["cwd"] as? String : d["cwd"] as? String { return f }
        }
    }
    return nil
}

/// The newest session of each project, newest first. Logs are those used lately.
func recentWork(_ logs: [(file: String, codex: Bool, at: Double)], home: String, most: Int = 4) -> [Work] {
    var out: [Work] = []
    for l in logs.sorted(by: { $0.at > $1.at }).prefix(24) where out.count < most {
        var folder: ObjCBool = false
        guard !l.file.contains("/subagents/"), let f = sessionFolder(l.file, codex: l.codex), FileManager.default.fileExists(atPath: f, isDirectory: &folder), folder.boolValue else { continue }
        let name = projectName(f, home: home)
        if name == "No project" || out.contains(where: { $0.folder == f }) { continue }
        out.append(Work(tool: l.codex ? "Codex" : "Claude Code", folder: f, project: name, file: l.file, at: l.at))
    }
    return out
}

// MARK: - The handover

private func clipped(_ s: String, _ n: Int) -> String { s.count > n ? String(s.prefix(n)) + "…" : s }

/// What was said near the end of a session: your requests and the answers, without tools, files or notes from the system.
func lastWords(_ file: String, codex: Bool) -> (asked: [String], said: [String], summary: String) {
    var asked: [String] = [], said: [String] = [], summary = ""
    func add(_ text: String, mine: Bool) {
        var t = text
        for tag in ["system-reminder", "ide_selection", "ide_opened_file"] { t = t.replacingOccurrences(of: "<\(tag)>[\\s\\S]*?</\(tag)>", with: "", options: .regularExpression) }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || mine && (t.hasPrefix("<") || t.hasPrefix("# AGENTS.md") || t.hasPrefix("[Request interrupted") || t.hasPrefix("[Image:") || t.hasPrefix("Base directory for this skill:")) { return }
        if mine { if asked.last != t { asked.append(t) } } else { said.append(t) }
    }
    for line in ending(file, 12_000_000) {
        if codex {
            guard line.range(of: Data(#""message""#.utf8)) != nil, let d = json(line), d["type"] as? String == "response_item", let p = d["payload"] as? [String: Any], p["type"] as? String == "message",
                  let role = p["role"] as? String, role == "user" || role == "assistant" else { continue }
            for c in p["content"] as? [[String: Any]] ?? [] { if let t = c["text"] as? String { add(t, mine: role == "user") } }
        } else {
            guard line.range(of: Data(#""message""#.utf8)) != nil, let d = json(line), let type = d["type"] as? String, type == "user" || type == "assistant",
                  d["isMeta"] as? Bool != true, d["isSidechain"] as? Bool != true, let c = (d["message"] as? [String: Any])?["content"] else { continue }
            let texts = (c as? String).map { [$0] } ?? (c as? [[String: Any]] ?? []).compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            if d["isCompactSummary"] as? Bool == true { summary = texts.joined(separator: "\n"); asked = []; said = []; continue }
            texts.forEach { add($0, mine: type == "user") }
        }
    }
    return (asked.suffix(6), said.suffix(3), summary)
}

/// The first message to the local model. Short, as it reads slower and holds less than the one it takes over from.
func handover(_ w: Work, _ words: (asked: [String], said: [String], summary: String)) -> String {
    var t = "I was working on this project with \(w.tool) and reached my usage limit, so you are taking over on a local model."
    if !words.summary.isEmpty { t += "\n\n## Summary of the earlier work\n" + clipped(words.summary, 5000) }
    if !words.asked.isEmpty { t += "\n\n## What I asked for, oldest first\n" + words.asked.map { "- " + clipped($0, 1200) }.joined(separator: "\n") }
    if !words.said.isEmpty { t += "\n\n## The last things the other assistant said\n" + words.said.map { clipped($0, 1500) }.joined(separator: "\n\n") }
    return t + "\n\n## Now\nLook at the current state first (git status and git diff, if this is a repository). Then tell me in two or three sentences where things stand and what you would do next. Don't change anything until I say so."
}

// MARK: - The local model

/// A model that could take over. context is in tokens, if the engine says.
struct Stand: Equatable { var engine: String, id: String, name: String, url: String, key = "local", context: Double? = nil, loaded = false, used = 0.0 }

/// Claude Code's own instructions already take tens of thousands of tokens.
let leastContext = 64000.0

/// The best first: enough room, then already loaded, then the one you use most.
func bestStands(_ all: [Stand]) -> [Stand] {
    func rank(_ s: Stand) -> (Int, Int, Double) { ((s.context ?? leastContext) >= leastContext ? 1 : 0, s.loaded ? 1 : 0, s.used) }
    return all.filter { $0.loaded || $0.used > 0 }.sorted { rank($0) > rank($1) }
}

func omlxStands(_ json: [String: Any]?, url: String, key: String) -> [Stand] {
    (json?["models"] as? [[String: Any]] ?? []).compactMap { m in
        guard let id = m["id"] as? String, ["llm", "vlm"].contains(m["model_type"] as? String ?? "llm") else { return nil }
        return Stand(engine: "oMLX", id: id, name: id, url: url, key: key, context: (m["max_context_window"] as? NSNumber)?.doubleValue, loaded: m["loaded"] as? Bool ?? false)
    }
}
func ollamaStands(loaded: [String: Any]?, all: [String: Any]?, url: String) -> [Stand] {
    let live = (loaded?["models"] as? [[String: Any]] ?? []).compactMap { m in (m["name"] as? String).map { Stand(engine: "Ollama", id: $0, name: $0, url: url, context: (m["context_length"] as? NSNumber)?.doubleValue, loaded: true) } }
    return live + (all?["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }.filter { n in !live.contains { $0.id == n } }.map { Stand(engine: "Ollama", id: $0, name: $0, url: url) }
}
func lmStudioStands(_ json: [String: Any]?, url: String) -> [Stand] {
    (json?["models"] as? [[String: Any]] ?? []).compactMap { m in
        guard let key = m["key"] as? String, m["type"] as? String != "embedding" else { return nil }
        let live = (m["loaded_instances"] as? [[String: Any]])?.first
        return Stand(engine: "LM Studio", id: live?["id"] as? String ?? key, name: key, url: url, context: ((live?["config"] as? [String: Any])?["context_length"] as? NSNumber)?.doubleValue, loaded: live != nil)
    }
}

// MARK: - Starting it

func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

/// llama.cpp and LM Studio use the model's own chat template, and some, such as Qwen's, reject the system message Claude Code sends
/// in the middle of a conversation. This passes requests on to the engine with that message folded into yours.
private let relay = """
import json, socketserver, sys, urllib.request, urllib.error
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

def folded(messages):
    out = []
    for m in messages:
        if m.get("role") != "system":
            out.append(m)
            continue
        c = m.get("content")
        add = [{"type": "text", "text": c}] if isinstance(c, str) else list(c or [])
        if out and out[-1].get("role") == "user":
            old = out[-1].get("content")
            old = [{"type": "text", "text": old}] if isinstance(old, str) else list(old or [])
            out[-1] = dict(out[-1], content=old + add)
        else:
            out.append({"role": "user", "content": add})
    return out

class Relay(BaseHTTPRequestHandler):
    def pass_on(self):
        body = self.rfile.read(int(self.headers.get("content-length") or 0)) or None
        try:
            data = json.loads(body)
            data["messages"] = folded(data["messages"])
            body = json.dumps(data).encode()
        except Exception:
            pass
        head = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "content-length", "accept-encoding", "connection")}
        try:
            r = urllib.request.urlopen(urllib.request.Request(sys.argv[1] + self.path, body, head, method=self.command), timeout=1800)
        except urllib.error.HTTPError as e:
            r = e
        self.send_response(r.getcode())
        for k, v in r.headers.items():
            if k.lower() not in ("transfer-encoding", "connection", "content-length", "server", "date"):
                self.send_header(k, v)
        self.end_headers()
        while True:
            part = r.read1(65536)
            if not part:
                break
            self.wfile.write(part)
            self.wfile.flush()

    do_GET = do_POST = do_HEAD = pass_on

    def log_message(self, *a):
        pass

class Server(ThreadingHTTPServer):
    def server_bind(self):   # the usual one looks up this Mac's name, which can take half a minute
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

server = Server(("127.0.0.1", 0), Relay)
print(server.server_port, flush=True)
server.serve_forever()
"""

/// LM Studio loads a model that wasn't loaded with its usual context, often far too little, so look again once it has
private let lmStudioRoom = """
now=$(curl -s -m 10 "$ANTHROPIC_BASE_URL/api/v1/models" -H "authorization: Bearer $ANTHROPIC_AUTH_TOKEN"); room=0
for i in {0..99}; do
  id=$(print -r -- "$now" | plutil -extract "models.$i.loaded_instances.0.id" raw - 2>/dev/null) || continue
  [[ "$id" == "$ANTHROPIC_MODEL" ]] && room=$(print -r -- "$now" | plutil -extract "models.$i.loaded_instances.0.config.context_length" raw - 2>/dev/null)
done
if [[ "$room" == <1-> ]]; then
  if (( room < \(Int(leastContext)) )); then
    print -r -- "LM Studio gives this model $((room / 1024))K tokens of context, and Claude Code needs at least 64K."
    print -r -- "Load it again with a longer context in LM Studio, then try again from Localume."
    exit 1
  fi
  export CLAUDE_CODE_MAX_CONTEXT_TOKENS=$room
fi

"""

/// Opens Claude Code in the project with the local model. Only this one session: nothing in Claude Code's settings changes.
/// It asks before it does anything, whatever your usual mode: a smaller model shouldn't judge that by itself. Connected tools stay off, as their descriptions alone could fill it up.
/// The script and the message delete themselves as soon as they have been read.
func startScript(claude: String, folder: String, model: Stand, message: String) -> String {
    // Claude Code assumes far more room than these models have unless told. Shorter answers leave more of it for your project.
    var room = model.context.map { "export CLAUDE_CODE_MAX_CONTEXT_TOKENS=\(Int($0))\n" } ?? ""
    // Ollama loads a model again with its usual context when Claude Code comes along, so what it says before that doesn't count
    if model.engine == "Ollama" {
        room = """
        print -r -- \(quoted("Loading \(model.name)…"))
        curl -s -m 300 "$ANTHROPIC_BASE_URL/v1/messages" -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' -H 'x-api-key: local' -d '{"model":"'"$ANTHROPIC_MODEL"'","max_tokens":1,"messages":[{"role":"user","content":"hi"}]}' >/dev/null
        now=$(curl -s -m 10 "$ANTHROPIC_BASE_URL/api/ps"); room=0
        for i in 0 1 2 3 4 5; do
          [[ "$(print -r -- "$now" | plutil -extract "models.$i.name" raw - 2>/dev/null)" == "$ANTHROPIC_MODEL" ]] && room=$(print -r -- "$now" | plutil -extract "models.$i.context_length" raw - 2>/dev/null)
        done
        if [[ "$room" == <1-> ]]; then
          if (( room < \(Int(leastContext)) )); then
            print -r -- "Ollama gives this model $((room / 1024))K tokens of context, and Claude Code needs at least 64K."
            print -r -- "Raise the context length in Ollama's settings, then try again from Localume."
            exit 1
          fi
          export CLAUDE_CODE_MAX_CONTEXT_TOKENS=$room
        fi

        """
    }
    if model.engine == "llama.cpp" || model.engine == "LM Studio" {
        room += """
        print -r -- \(quoted("Checking \(model.name)…"))
        ask() { curl -s -m 300 -o /dev/null -w '%{http_code}' "$ANTHROPIC_BASE_URL/v1/messages" -H 'content-type: application/json' -H 'anthropic-version: 2023-06-01' -H "x-api-key: $ANTHROPIC_AUTH_TOKEN" -H "authorization: Bearer $ANTHROPIC_AUTH_TOKEN" -d '{"model":"'"$ANTHROPIC_MODEL"'","max_tokens":1,"messages":[{"role":"user","content":"hi"}'"$1"']}' }
        plain=$(ask '')
        \(model.engine == "LM Studio" ? lmStudioRoom : "")if [[ $plain == 200 && "$(ask ',{"role":"system","content":"hi"}')" != 200 ]]; then
          port=$(mktemp); python3 -c \(quoted(relay)) "$ANTHROPIC_BASE_URL" >$port 2>/dev/null &
          relaypid=$!
          for i in {1..600}; do [[ -s $port ]] && break; sleep 0.1; done
          [[ -s $port ]] && export ANTHROPIC_BASE_URL="http://127.0.0.1:$(<$port)" || print -r -- "The relay didn't start, so the model may not answer."
        fi

        """
    }
    // A settings file of yours or the project's can name another server or key, and would win over what is exported here.
    // Settings given to Claude Code directly win over those files. They hold the key, so they go in a file only you can read
    let forced: [String: Any] = ["apiKeyHelper": "", "env": [
        "ANTHROPIC_BASE_URL": "__URL__", "ANTHROPIC_AUTH_TOKEN": model.key, "ANTHROPIC_API_KEY": "", "ANTHROPIC_CUSTOM_HEADERS": "",
        "ANTHROPIC_MODEL": model.id, "ANTHROPIC_DEFAULT_OPUS_MODEL": model.id, "ANTHROPIC_DEFAULT_SONNET_MODEL": model.id,
        "ANTHROPIC_DEFAULT_HAIKU_MODEL": model.id, "CLAUDE_CODE_SUBAGENT_MODEL": model.id,
        "CLAUDE_CODE_USE_BEDROCK": "", "CLAUDE_CODE_USE_VERTEX": "", "CLAUDE_CODE_USE_FOUNDRY": "",
        "NO_PROXY": "127.0.0.1,localhost", "no_proxy": "127.0.0.1,localhost"]]
    let settings = String(decoding: (try? JSONSerialization.data(withJSONObject: forced, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data(), as: UTF8.self)
    return """
    #!/bin/zsh
    first=$(<\(quoted(message)))
    rm -f -- \(quoted(message)) "$0"
    cd -- \(quoted(folder)) || exit 1
    unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_CUSTOM_HEADERS CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY
    export PATH=\(quoted((claude as NSString).deletingLastPathComponent)):/opt/homebrew/bin:/usr/local/bin:$PATH
    export ANTHROPIC_BASE_URL=\(quoted(model.url)) ANTHROPIC_AUTH_TOKEN=\(quoted(model.key)) ANTHROPIC_MODEL=\(quoted(model.id))
    export ANTHROPIC_DEFAULT_OPUS_MODEL=\(quoted(model.id)) ANTHROPIC_DEFAULT_SONNET_MODEL=\(quoted(model.id)) ANTHROPIC_DEFAULT_HAIKU_MODEL=\(quoted(model.id)) CLAUDE_CODE_SUBAGENT_MODEL=\(quoted(model.id))
    export CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 CLAUDE_CODE_ATTRIBUTION_HEADER=0 CLAUDE_CODE_MAX_OUTPUT_TOKENS=8192 API_TIMEOUT_MS=1800000
    skip=${NO_PROXY:-$no_proxy}; export NO_PROXY="127.0.0.1,localhost${skip:+,$skip}"; export no_proxy=$NO_PROXY   # the engine is on this Mac
    relaypid= port= mine=
    trap '[[ -n $relaypid ]] && kill $relaypid 2>/dev/null; rm -f -- $port $mine' EXIT HUP TERM
    \(room)mine=$(mktemp) || exit 1
    settings=\(quoted(settings))
    print -r -- ${settings/__URL__/$ANTHROPIC_BASE_URL} >$mine
    clear
    print -r -- \(quoted("Claude Code with \(model.name) on this Mac. Your plan isn't used here. The first answer can take a minute."))
    \(quoted(claude)) --strict-mcp-config --permission-mode default --settings "$mine" --model \(quoted(model.id)) "$first"

    """
}
