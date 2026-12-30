# Localume for Windows

A tray icon that shows what your local AI is doing: grey when nothing is loaded, blue when ready, green while working. Click it for the model, speed, memory and tokens used (read and written together).

It works with **Ollama**, **llama.cpp server** and **LM Studio** (LM Studio: loaded model only). It is simpler than the Mac app: no cost estimates, task list or settings screen.

## Install

Download `Localume.exe` from the [latest release](https://github.com/ttankz/localume/releases/latest) and run it. The app is not code-signed, so Windows may show a SmartScreen warning.

To build it yourself, install the [.NET 10 SDK](https://dotnet.microsoft.com/download), then:

```powershell
dotnet publish windows/Localume -c Release -r win-x64 --self-contained -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -o out
```

## Settings

Only needed if an engine is on an unusual port. Create `%APPDATA%\Localume\config.json`:

```json
{ "ollamaPort": 11434, "llamaPort": 8080, "lmStudioPort": 1234 }
```

llama.cpp is looked for on ports 8080 and 9931. Start it with `--metrics` for exact token counts. Token history is kept in `%APPDATA%\Localume\history.json` and only covers time Localume was open.

Localume only talks to engines on your own PC.
