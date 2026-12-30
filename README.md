# Localume

A macOS menu bar app (with a [Windows tray version](windows/README.md)) that shows what your local AI is doing: the loaded model, speed, memory, tokens used, and what the same work would have cost online.

<img src="docs/screenshot.png" width="330" alt="Localume panel, shown with demo data">

## What it works with

| Source | What you get |
| --- | --- |
| oMLX | Model, status, memory and usage history |
| Magnitude | Usage history, speed and status |
| llama.cpp, Ollama, LM Studio | See [Engines](#engines) |
| Hermes, T3 Code | Optional: titles of the tasks running now |

You need at least one of these engines. Anything not installed is skipped.

Speed and the "Reading" status for oMLX come from per-model logs in `~/.omlx/logs/splash/`. Without those logs they stay blank.

## Install

Needs macOS 14 or later and Apple's command line tools (`xcode-select --install`). Full Xcode is not needed.

```bash
git clone https://github.com/ttankz/localume.git
cd localume
./build.sh install
```

The app is built on your own Mac and signed locally. It appears in the menu bar, not the Dock.

On macOS 26 or later the tabs and switches use Liquid Glass. Animations turn off when Reduce Motion is on.

## Engines

| Engine | Model and state | Speed | Token history |
|---|---|---|---|
| oMLX | yes | yes | yes, from its own records |
| Magnitude | yes | yes | yes, from its own records |
| llama.cpp server | yes | yes | counted while Localume is open; exact with `--metrics` |
| Ollama | yes | yes | counted while Localume is open; very short requests can be missed |
| LM Studio | loaded model only | no | no |

llama.cpp is looked for on ports 8080 and 9931. LM Studio needs its local server switched on. Other ports can be set in the settings file (`llamaPort`, `ollamaPort`, `lmStudioPort`).

## Updating

Localume checks for a new version when it opens and then once a day, and puts a blue dot on the gear when there is one. You can turn this off under **Updates** in Settings, or check yourself: click the gear, then **Check for Updates**. If there is a newer release, **Update** downloads its source from this repository, builds it on your Mac and restarts Localume. This works if you installed from a `git clone` of the GitHub repository.

## Settings (optional)

Click the gear in the panel to choose what is shown, the currency, and whether Localume opens at login.

For model names, prices and the engine port, copy [config.example.json](config.example.json) to `~/Library/Application Support/Localume/config.json`, keep only what you need, then quit and reopen the app.

| Key | Meaning | Default |
| --- | --- | --- |
| `models[].match` | Part of a model id | |
| `models[].name` | Name to show | Worked out from the id |
| `models[].price` | [OpenRouter](https://openrouter.ai/models) id, used for "Same models" cost | None |
| `models[].uncensored` | Show the red badge | If the id says so |
| `compareModel`, `compareName` | Model to compare cost against | Claude Opus 4.8 |
| `currency` | ISO code such as `GBP` | Your Mac's currency |
| `port` | oMLX port | Read from `~/.omlx/settings.json` |
| `magnitudeMemoryGB` | Memory your Magnitude model uses | Not shown |

Costs are estimates based on current list prices.

## Privacy

Your usage data is read locally and stays on your Mac. The app makes three kinds of outside request, about once a day: public model prices from openrouter.ai, an exchange rate from frankfurter.dev, and the latest version number from github.com. None of them includes anything about you or your usage. The version check can be turned off in Settings.

## Develop

```bash
./test.sh     # tests
./build.sh    # build into ./build
```

`--demo --render shot.png` draws the panel with made-up data, for screenshots.

### Releasing a new version

1. Raise `VERSION` in `build.sh`, commit and push.
2. On GitHub, create a release with the tag `v` followed by that number, such as `v1.4`.

Everyone who presses **Check for Updates** is then offered it.

## Licence

[MIT](LICENSE)
