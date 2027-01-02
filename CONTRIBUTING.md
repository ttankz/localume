# Contributing

## Where to start

Pick an issue labelled [good first issue](https://github.com/ttankz/localume/labels/good%20first%20issue). Several need no coding, only trying Localume on your own setup. For questions and ideas, use [Discussions](https://github.com/ttankz/localume/discussions).

## Mac app

```bash
./test.sh            # run the tests
./build.sh           # build into ./build
./build.sh install   # build, copy to ~/Applications and open
```

| File | What it does |
| --- | --- |
| `Sources/Core.swift` | Reads usage and adds it up |
| `Sources/Engines.swift` | Understands Ollama, llama.cpp and LM Studio |
| `Sources/Cloud.swift` | Reads Codex and Claude Code logs, and keeps their totals |
| `Sources/Limits.swift` | Plan limits and the alerts about them |
| `Sources/Continue.swift` | The limit forecast, and carrying on with a local model |
| `Sources/Panel.swift` | The panel, its chart and the settings in it |
| `Sources/Update.swift` | Built-in updates |
| `Sources/App.swift` | Watches the engines, and the menu bar icon |
| `Sources/Windows.swift` | Details, Your Models, the share card and the welcome |
| `Tests/Drive.swift` | Drives the real app for testing. Built only with `-D TESTING` |

To draw the panel with sample data:

```bash
build/Localume.app/Contents/MacOS/Localume --demo --render shot.png
```

Add `--show details`, `models`, `share` or `welcome` to draw one of the windows instead.

## Windows app

See [windows/README.md](windows/README.md). GitHub builds and tests it on every push that changes the `windows` folder.

## Releasing a new version

1. Raise `VERSION` in `build.sh` and `<Version>` in `windows/Localume/Localume.csproj`, add the changes to `CHANGELOG.md`, then commit and push.
2. On GitHub, publish a release tagged `v` followed by that number, such as `v1.6`.

Localume then offers the update to everyone, and `Localume.exe` is attached to the release automatically.
