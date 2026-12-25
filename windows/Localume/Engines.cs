// Asking the engines on this PC what they are doing. Everything stays on 127.0.0.1.
using System.Management;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Localume;

public record Status(string Engine, string Model, double Memory, string State, double Speed)
{
    public bool Busy => State is "Reading" or "Writing" or "Working";
}

public class Settings
{
    public int? OllamaPort { get; set; }
    public int? LlamaPort { get; set; }
    public int? LmStudioPort { get; set; }
}

public class Engines
{
    public static readonly string Folder = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "Localume");
    static readonly string HistoryFile = Path.Combine(Folder, "history.json");
    static readonly HttpClient Http = new(new HttpClientHandler { UseProxy = false }) { Timeout = TimeSpan.FromMilliseconds(700) };

    readonly Settings settings = Load<Settings>(Path.Combine(Folder, "config.json")) ?? new();
    public List<Record> History { get; } = Load<List<Record>>(HistoryFile) ?? [];
    readonly Dictionary<string, SlotWatch> watches = [];
    readonly Dictionary<string, Dictionary<string, double>> totals = [];
    readonly Dictionary<string, string> expires = [];
    bool changed;

    static T? Load<T>(string path) where T : class
    {
        try { return JsonSerializer.Deserialize<T>(File.ReadAllText(path), new JsonSerializerOptions { PropertyNameCaseInsensitive = true }); }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { return null; }
    }

    static async Task<string?> Page(string url)
    {
        try
        {
            using var r = await Http.GetAsync(url);
            return r.IsSuccessStatusCode ? await r.Content.ReadAsStringAsync() : null;
        }
        catch (Exception e) when (e is HttpRequestException or TaskCanceledException) { return null; }
    }

    static double Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;

    void Keep(Added a, string model) { Core.Add(History, a, model, Now); changed = true; }

    async Task<SlotWatch?> Watch(string key, string url, string query, string model, bool counting)
    {
        if (Core.Parse(await Page(url + "/slots" + query)) is not { } json) return null;
        if (!watches.TryGetValue(key, out var w)) watches[key] = w = new SlotWatch();
        foreach (var a in w.See(Core.Slots(json), Now)) if (counting) Keep(a, model);
        return w;
    }

    /// Ollama starts a llama.cpp server on a random port for each model.
    static List<int> OllamaRunnerPorts()
    {
        var ports = new List<int>();
        try
        {
            using var search = new ManagementObjectSearcher("SELECT CommandLine FROM Win32_Process WHERE Name = 'llama-server.exe'");
            foreach (var p in search.Get())
            {
                var line = p["CommandLine"] as string ?? "";
                var m = Regex.Match(line, @"--port\s+(\d+)");
                if (m.Success && line.Contains("ollama", StringComparison.OrdinalIgnoreCase)) ports.Add(int.Parse(m.Groups[1].Value));
            }
        }
        catch (ManagementException) { }
        return ports;
    }

    /// One entry for each engine that has a model loaded.
    public async Task<List<Status>> Look()
    {
        var found = new List<Status>();
        var ollama = Core.Ollama(Core.Parse(await Page($"http://127.0.0.1:{settings.OllamaPort ?? 11434}/api/ps")));
        if (ollama is [var first, ..])
        {
            string state = "Ready"; double speed = 0; var seen = false;
            foreach (var port in await Task.Run(OllamaRunnerPorts))
            {
                if (await Watch($"ollama{port}", $"http://127.0.0.1:{port}", "", first.Model, true) is not { } w) continue;
                seen = true;
                if (w.Busy) state = w.Reading ? "Reading" : "Writing";
                if (w.Speed > 0) speed = w.Speed;
            }
            // No slots to look at: the unload time moves while a request is running
            if (!seen && expires.TryGetValue(first.Model, out var old) && old != first.Expires) state = "Working";
            expires[first.Model] = first.Expires;
            found.Add(new Status("Ollama", first.Model, first.Memory, state, speed));
        }
        foreach (var port in settings.LlamaPort is { } only ? new[] { only } : [8080, 9931])
        {
            var url = $"http://127.0.0.1:{port}";
            if (Core.Llama(Core.Parse(await Page(url + "/v1/models"))) is not { } llama) continue;
            var (ids, router) = llama;
            foreach (var id in ids)
            {
                var query = router ? "?autoload=false&model=" + Uri.EscapeDataString(id) : "";
                var key = $"llama{port} {id}";
                var metrics = Core.Metrics(await Page(url + "/metrics" + query) ?? "");
                // Running totals are exact; the slots are the fallback when metrics are switched off
                if (metrics.Count > 0)
                {
                    if (totals.TryGetValue(key, out var old) && Core.Difference(old, metrics) is { } a) Keep(a, id);
                    totals[key] = metrics;
                }
                var w = await Watch(key, url, query, id, metrics.Count == 0);
                var state = w is { Busy: true } ? (w.Reading ? "Reading" : "Writing") : "Ready";
                found.Add(new Status("llama.cpp", id, 0, state, w?.Speed ?? 0));
            }
        }
        var lm = Core.LmStudio(Core.Parse(await Page($"http://127.0.0.1:{settings.LmStudioPort ?? 1234}/api/v1/models")));
        if (lm is [var loaded, ..]) found.Add(new Status("LM Studio", loaded.Model, loaded.Memory, "Ready", 0));
        if (changed) Save();
        return found;
    }

    void Save()
    {
        try
        {
            Directory.CreateDirectory(Folder);
            File.WriteAllText(HistoryFile + ".new", JsonSerializer.Serialize(History));
            File.Move(HistoryFile + ".new", HistoryFile, true);
            changed = false;
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }   // tried again next time
    }
}
