using Localume;

var failed = 0;
void Check<T>(T got, T wanted, string what)
{
    if (!EqualityComparer<T>.Default.Equals(got, wanted)) { Console.WriteLine($"FAIL {what}: got {got}, wanted {wanted}"); failed++; }
}

var slot = Core.Slots(Core.Parse("""[{"id":0,"id_task":7,"is_processing":true,"n_prompt_tokens":167,"next_token":[{"n_decoded":157}]}]""")!.Value);
Check(slot[0].Decoded, 157, "reads a busy llama.cpp slot");

static Slot[] At(int task, bool busy, double total, double decoded) => [new Slot(0, task, busy, total, 10, 5, decoded)];
var w = new SlotWatch();
Check(w.See(At(1, true, 15, 0), 100).Count, 0, "started");
Check(w.Reading, true, "no words yet means reading");
w.See(At(1, true, 115, 100), 102);
Check(w.Speed, 50, "live speed");
var done = w.See(At(1, false, 135, 0), 103);
Check(done[0].Output, 120, "idle slot's total fills in the tail");
Check(done[0].Input, 15, "input includes cached");
Check(w.Busy, false, "finished");

var one = Core.Metrics("# HELP x\nllamacpp:prompt_tokens_total 10\r\nllamacpp:tokens_predicted_total 40\r\n");
var two = new Dictionary<string, double> { ["prompt_tokens_total"] = 12, ["prompt_tokens_cached_total"] = 10, ["tokens_predicted_total"] = 80 };
Check(Core.Difference(one, two)!.Input, 12, "counter change, cached included");
Check(Core.Difference(one, two)!.Output, 40, "counter change");
Check(Core.Difference(one, one) is null, true, "nothing new");
Check(Core.Difference(two, one)!.Output, 40, "a restarted server counts from zero");

var kept = new List<Record>();
Core.Add(kept, new Added(1, 0, 2, 1, 0), "m", 7205);
Core.Add(kept, new Added(1, 0, 3, 1, 0), "m", 7300);
Check(kept.Count, 1, "one row an hour");
Check(kept[0].Output, 5, "summed");

Check(Core.Ollama(Core.Parse("""{"models":[{"name":"a","size_vram":5,"expires_at":"1"},{"name":"b","size":9,"expires_at":"2"}]}"""))![0].Model, "b", "most recent Ollama model first");
Check(Core.LmStudio(Core.Parse("""{"models":[{"key":"disk","loaded_instances":[]},{"key":"in","loaded_instances":[{}]}]}"""))![0].Model, "in", "only loaded LM Studio models");
Check(Core.Llama(Core.Parse("""{"data":[{"id":"q","owned_by":"library"}]}""")) is null, true, "something else on the port");
Check(Core.Llama(Core.Parse("""{"data":[{"id":"a","owned_by":"llamacpp","status":{"value":"unloaded"}},{"id":"b","owned_by":"llamacpp","status":{"value":"loaded"}}]}"""))!.Value.Ids[0], "b", "router: loaded ones only");
Check(Core.Parse("not json") is null, true, "junk");

Check(Core.ModelName("gpt-oss:20b"), "gpt-oss 20b", "Ollama tag");
Check(Core.ModelName(@"C:\models\qwen.gguf"), "qwen", "Windows path");
Check(Core.Short(1500), "1.5K", "thousands");

var folder = Directory.CreateTempSubdirectory().FullName;
var saved = Path.Combine(folder, "history.json");
Check(Core.LoadHistory(saved).Count, 0, "no history yet");
File.WriteAllText(saved, """[{"time":3600,"model":"m","output":5}]""");
Check(Core.LoadHistory(saved)[0].Output, 5, "reads saved history");
File.WriteAllText(saved, """[{"time":36""");
Check(Core.LoadHistory(saved).Count, 0, "damaged history starts empty");
Check(Directory.GetFiles(folder, "history.json.damaged-*").Length, 1, "damaged history is kept");
Directory.Delete(folder, true);

Console.WriteLine(failed == 0 ? "All tests passed" : $"{failed} failed");
return failed == 0 ? 0 : 1;
