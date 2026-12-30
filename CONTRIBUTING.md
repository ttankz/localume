# Contributing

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
| `Sources/Update.swift` | Built-in updates |
| `Sources/App.swift` | Watches the engines and draws the panel |

To draw the panel with sample data:

```bash
build/Localume.app/Contents/MacOS/Localume --demo --render shot.png
```

## Windows app

See [windows/README.md](windows/README.md). GitHub builds and tests it on every push that changes the `windows` folder.

## Releasing a new version

1. Raise `VERSION` in `build.sh` and `<Version>` in `windows/Localume/Localume.csproj`, add the changes to `CHANGELOG.md`, then commit and push.
2. On GitHub, publish a release tagged `v` followed by that number, such as `v1.6`.

Localume then offers the update to everyone, and `Localume.exe` is attached to the release automatically.
