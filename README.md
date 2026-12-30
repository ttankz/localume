<p align="center">
  <img src="docs/banner.png" alt="Localume: see what your local AI is doing, right from the menu bar">
</p>

<p align="center">
  <a href="https://github.com/ttankz/localume/releases/latest"><img src="https://img.shields.io/github/v/release/ttankz/localume?label=release&color=4f6bf5" alt="Latest release"></a>
  <a href="https://github.com/ttankz/localume/actions/workflows/mac.yml"><img src="https://img.shields.io/github/actions/workflow/status/ttankz/localume/mac.yml?branch=main&label=tests" alt="Mac tests"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-4f6bf5?logo=apple&logoColor=white" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Windows-early%20version-8a8f98" alt="Windows: early version">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/ttankz/localume?color=4f6bf5" alt="MIT licence"></a>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#supported-engines">Engines</a> ·
  <a href="#settings">Settings</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#questions">Questions</a> ·
  <a href="windows/README.md">Windows</a>
</p>

Localume is a small, native menu bar app for people who run AI models on their own Mac. Click it to see which model is loaded, how fast it is writing, how much memory it takes, how many tokens you have used, and what the same work would have cost online.

<p align="center">
  <img src="docs/demo.gif" width="430" alt="Localume in use: token history, hovering for a breakdown, and settings">
  <br><sub>Shown with sample data.</sub>
</p>

## Features

- **Live status:** loading, reading, writing or ready, with the speed in tokens per second
- **Token history:** today, the last 7 days and all time, split by model
- **Full breakdown:** hover to see what was written, newly read and read from cache
- **Cost if online:** what your usage would have cost at public API prices
- **Several engines:** finds them by itself, with nothing to set up in most cases
- **Private:** your usage stays on your Mac, with no account and no tracking
- **Built-in updates:** a dot on the gear tells you when there is a new version

## Install

Paste this into Terminal:

```bash
curl -fsSL https://raw.githubusercontent.com/ttankz/localume/main/install.sh | bash
```

It downloads the latest release, builds it on your own Mac, puts it in `~/Applications` and opens it. Look for Localume in the menu bar, not the Dock.

You need macOS 14 or later and Apple's command line tools. If you don't have the tools, run `xcode-select --install` first. Full Xcode is not needed.

<details>
<summary><b>Prefer to do it by hand?</b></summary>

You can [read the installer](install.sh) first, or skip it:

```bash
git clone https://github.com/ttankz/localume.git
cd localume
./build.sh install
```

</details>

**On Windows?** There is an early, simpler [tray version](windows/README.md).

## Supported engines

You need at least one. Anything not installed is skipped.

| Engine | Model and status | Speed | Token history |
| --- | :---: | :---: | --- |
| **oMLX** | ✓ | ✓ | From its own records |
| **Magnitude** | ✓ | ✓ | From its own records |
| **llama.cpp** server | ✓ | ✓ | Counted while Localume is open |
| **Ollama** | ✓ | ✓ | Counted while Localume is open |
| **LM Studio** | Loaded model only | – | – |

<details>
<summary><b>Notes for each engine</b></summary>

- **oMLX:** speed and the "Reading" status come from per-model logs in `~/.omlx/logs/splash/`. Without those logs they stay blank. Models that oMLX hands to Splash are labelled Splash.
- **llama.cpp:** looked for on ports 8080 and 9931. Start it with `--metrics` for exact token counts.
- **Ollama:** very short requests can be missed.
- **LM Studio:** its local server needs to be switched on.
- **Hermes and T3 Code:** if you use them, the titles of running tasks are shown too.

</details>

## Updating

Localume checks for a new version when it opens and then once a day. When there is one, a blue dot appears on the gear: open Settings and press **Update**. It downloads the release from this repository, builds it on your Mac and restarts.

You can switch the automatic check off in Settings. See the [changelog](CHANGELOG.md) for what's new.

## Settings

Click the gear to choose what is shown, the currency, and whether Localume opens at login.

<details>
<summary><b>Settings file: model names, prices and ports</b></summary>

In Settings, press **Open Settings File**, copy what you need from [config.example.json](config.example.json), then press **Reopen Localume**.

| Key | Meaning | Default |
| --- | --- | --- |
| `models[].match` | Part of a model id | |
| `models[].name` | Name to show | Worked out from the id |
| `models[].price` | [OpenRouter](https://openrouter.ai/models) id, used for "Same models" cost | None |
| `models[].uncensored` | Show the red badge | If the id says so |
| `compareModel`, `compareName` | Model to compare cost against | Claude Opus 4.8 |
| `currency` | ISO code such as `GBP` | Your Mac's currency |
| `port` | oMLX port | Read from `~/.omlx/settings.json` |
| `ollamaPort` | Ollama port | 11434 |
| `llamaPort` | llama.cpp port | 8080 and 9931 |
| `lmStudioPort` | LM Studio port | 1234 |
| `magnitudeMemoryGB` | Memory your Magnitude model uses | Not shown |

Costs are estimates based on current list prices.

</details>

## Privacy

Your usage is read on your Mac and stays there. About once a day, Localume fetches three public things:

| From | What |
| --- | --- |
| openrouter.ai | Model prices |
| frankfurter.dev | An exchange rate, unless you use US dollars |
| github.com | The latest version number (can be switched off) |

None of these requests includes anything about you or your usage.

## Questions

<details>
<summary><b>It says "Engine off". What do I do?</b></summary>

Start one of the [supported engines](#supported-engines) and load a model. If it is already running, it may be using an unusual port, which you can set in the [settings file](#settings).

</details>

<details>
<summary><b>Why is my token count so high?</b></summary>

The total includes everything the model read as well as what it wrote. Chat apps and coding agents send the whole conversation again at every step, so reading is usually far larger. Hover over the total to see the split.

</details>

<details>
<summary><b>Why do I have to build it myself?</b></summary>

macOS warns about downloaded apps that Apple hasn't checked, and that check needs a paid developer account. Building it on your own Mac avoids the warning, and you can read exactly what you are running.

</details>

<details>
<summary><b>How do I remove it?</b></summary>

Turn off **Open at login** in Settings, quit Localume, then delete `~/Applications/Localume.app` and `~/Library/Application Support/Localume`. The second folder holds your settings and any token history Localume counted itself.

</details>

## Contributing

Bug reports and ideas are welcome in [Issues](https://github.com/ttankz/localume/issues). To work on the code, see [CONTRIBUTING.md](CONTRIBUTING.md).

## Licence

[MIT](LICENSE)
