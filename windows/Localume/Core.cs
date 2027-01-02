// What the engines' answers mean, and counting their tokens. No UI, no network.
// The Mac app's Sources/Engines.swift does the same job; keep them in step.
using System.Globalization;
using System.Text.Json;

namespace Localume;

public record Slot(int Id, int Task, bool Busy, double Total, double Processed, double Cached, double Decoded);
public record Added(double Input, double Cached, double Output, double Requests, double Seconds);
public record Loaded(string Model, double Memory, string Expires);

public class Record
{
    public long Time { get; set; }        // the hour, in Unix seconds
    public string Model { get; set; } = "";
    public double Input { get; set; }
    public double Cached { get; set; }
    public double Output { get; set; }
    public double Requests { get; set; }
    public double Seconds { get; set; }
}

public static class Core
{
    static double Num(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Number ? v.GetDouble() : 0;
    static string Str(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString()! : "";
    static IEnumerable<JsonElement> List(JsonElement e, string name) =>
        e.ValueKind == JsonValueKind.Object && e.TryGetProperty(name, out var v) && v.ValueKind == JsonValueKind.Array ? v.EnumerateArray() : [];

    /// The saved token history. A damaged file is moved aside, so the next save doesn't wipe it.
    public static List<Record> LoadHistory(string path)
    {
        try
        {
            if (!File.Exists(path)) return [];
            return JsonSerializer.Deserialize<List<Record>>(File.ReadAllText(path), new JsonSerializerOptions { PropertyNameCaseInsensitive = true }) ?? [];
        }
        catch (JsonException)
        {
            try { File.Move(path, $"{path}.damaged-{DateTimeOffset.UtcNow.ToUnixTimeSeconds()}"); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
            return [];
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return []; }
    }

    public static JsonElement? Parse(string? text)
    {
        if (text is null) return null;
        try { using var d = JsonDocument.Parse(text); return d.RootElement.Clone(); }
        catch (JsonException) { return null; }
    }

    public static List<Slot> Slots(JsonElement json) =>
        json.ValueKind != JsonValueKind.Array ? [] : json.EnumerateArray().Select(s =>
        {
            double decoded = 0;
            if (s.TryGetProperty("next_token", out var next))
            {
                if (next.ValueKind == JsonValueKind.Array && next.GetArrayLength() > 0) next = next[0];
                decoded = Num(next, "n_decoded");
            }
            var busy = s.TryGetProperty("is_processing", out var p) && p.ValueKind == JsonValueKind.True;
            return new Slot((int)Num(s, "id"), s.TryGetProperty("id_task", out var t) ? t.GetInt32() : -1, busy,
                Num(s, "n_prompt_tokens"), Num(s, "n_prompt_tokens_processed"), Num(s, "n_prompt_tokens_cache"), decoded);
        }).ToList();

    /// llama.cpp's Prometheus page, without the "llamacpp:" prefix. Empty if metrics are off.
    public static Dictionary<string, double> Metrics(string text)
    {
        var found = new Dictionary<string, double>();
        foreach (var line in text.Split('\n'))
        {
            if (!line.StartsWith("llamacpp:")) continue;
            var parts = line[9..].Trim().Split(' ');
            if (parts.Length == 2 && double.TryParse(parts[1], CultureInfo.InvariantCulture, out var v)) found[parts[0]] = v;
        }
        return found;
    }

    /// Exact usage between two readings of running totals. A restarted server starts again from zero.
    public static Added? Difference(Dictionary<string, double> old, Dictionary<string, double> now)
    {
        double Up(string k) { var a = old.GetValueOrDefault(k); var b = now.GetValueOrDefault(k); return b >= a ? b - a : b; }
        var cached = Up("prompt_tokens_cached_total");
        var output = Up("tokens_predicted_total");
        var input = Up("prompt_tokens_total") + cached;
        return input == 0 && output == 0 ? null : new Added(input, cached, output, output > 0 ? 1 : 0, Up("tokens_predicted_seconds_total"));
    }

    public static void Add(List<Record> history, Added a, string model, double time)
    {
        var hour = (long)(time / 3600) * 3600;
        var r = history.FindLast(x => x.Time == hour && x.Model == model);
        if (r is null) history.Add(r = new Record { Time = hour, Model = model });
        r.Input += a.Input; r.Cached += a.Cached; r.Output += a.Output; r.Requests += a.Requests; r.Seconds += a.Seconds;
    }

    /// Ollama's /api/ps, most recently used first. Null if Ollama didn't answer.
    public static List<Loaded>? Ollama(JsonElement? json) =>
        json is not { ValueKind: JsonValueKind.Object } j || !j.TryGetProperty("models", out _) ? null :
        List(j, "models").Select(m => new Loaded(Str(m, "name"), m.TryGetProperty("size_vram", out _) ? Num(m, "size_vram") : Num(m, "size"), Str(m, "expires_at")))
            .OrderByDescending(m => m.Expires, StringComparer.Ordinal).ToList();

    public static List<Loaded>? LmStudio(JsonElement? json) =>
        json is not { } j ? null :
        List(j, "models").Where(m => List(m, "loaded_instances").Any() && Str(m, "type") != "embedding")
            .Select(m => new Loaded(Str(m, "key"), Num(m, "size_bytes"), "")).ToList();

    /// Models a llama.cpp server is running; null if something else is on that port.
    public static (List<string> Ids, bool Router)? Llama(JsonElement? json)
    {
        if (json is not { } j) return null;
        var data = List(j, "data").ToList();
        if (data.Count == 0 || data.Any(m => Str(m, "owned_by") != "llamacpp")) return null;
        var router = data.Any(m => m.TryGetProperty("status", out _));
        var live = data.Where(m => !router || (m.TryGetProperty("status", out var s) && Str(s, "value") == "loaded"));
        return (live.Select(m => Str(m, "id")).ToList(), router);
    }

    public static string ModelName(string id)
    {
        if (!id.Contains('/') && !id.Contains('\\') && id.Split(':') is [var name, var tag]) return tag == "latest" ? name : $"{name} {tag}";
        var file = id.Split('/', '\\')[^1].Split(':')[0];
        return file.EndsWith(".gguf", StringComparison.OrdinalIgnoreCase) ? file[..^5] : file;
    }

    public static string Short(double n) =>
        n >= 999_950 ? (n / 1e6).ToString("0.0", CultureInfo.InvariantCulture) + "M" :
        n >= 1000 ? (n / 1e3).ToString("0.0", CultureInfo.InvariantCulture) + "K" : ((int)n).ToString();
}

/// Follows the slots from one look to the next: live speed, and what each finished request used.
public class SlotWatch
{
    record Run(Slot Slot, double Began, double Seen);
    readonly Dictionary<int, Run> runs = [];
    public double Speed { get; private set; }
    public bool Busy => runs.Count > 0;
    public bool Reading => Busy && runs.Values.All(r => r.Slot.Decoded == 0);

    public List<Added> See(IEnumerable<Slot> now, double time)
    {
        var done = new List<Added>();
        double rate = 0;
        foreach (var s in now)
        {
            if (runs.TryGetValue(s.Id, out var last) && (!s.Busy || s.Task != last.Slot.Task))
            {
                var u = last.Slot;
                var written = u.Decoded;
                // An idle slot keeps the final total, so the tail since the last look isn't lost
                if (s.Task == u.Task && s.Total > u.Total) written += s.Total - u.Total;
                if (written > 0) done.Add(new Added(u.Processed + u.Cached, u.Cached, written, 1, Math.Max(0, time - last.Began)));
                runs.Remove(s.Id);
            }
            if (!s.Busy) continue;
            var had = runs.TryGetValue(s.Id, out var before);
            if (had && time > before!.Seen && s.Decoded > before.Slot.Decoded) rate += (s.Decoded - before.Slot.Decoded) / (time - before.Seen);
            runs[s.Id] = new Run(s, had ? before!.Began : time, time);
        }
        if (rate > 0) Speed = rate;
        return done;
    }
}
