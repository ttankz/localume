<p align="center">
  <img src="docs/banner.png" alt="Localume: hit your Claude or Codex limit? Keep working on your Mac">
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

**Hit your Claude Code or Codex limit? Keep working.** When your plan is about to run out, Localume opens your project on an AI model that runs on your own Mac, with a short summary of where you were.

It is a small, native menu bar app. Click it to see how much of your Claude Code and Codex limits is left, which model is loaded, how fast it is writing, and how many tokens you have used. It also works out what running AI on your own Mac has saved you.

<p align="center">
  <a href="#continue-on-this-mac"><img src="docs/demo.gif" width="100%" alt="Claude Code reaches 92% of its limit. One click on Continue on this Mac opens the project in Claude Code on a local model, which reads the code and says what is left to do."></a>
  <br><sub>Shown with sample data.</sub>
</p>

## Features

- **Continue on this Mac:** when Claude Code or Codex is about to run out, one button carries on with your local model
- **Forecast:** when a limit runs out at your current pace
- **Money saved:** what the same work would have cost online, counting up as your model writes
- **Live status:** loading, reading, writing or ready, with the speed in tokens per second
- **Token history:** today, the last 7 days and all time, split by model
- **Full breakdown:** hover to see what was written, newly read and read from cache
- **Local and cloud:** flick between models on your Mac and your Codex and Claude Code use, or hover for the two combined
- **Plan limits:** how much of your Claude Code and Codex allowance is used, and when it resets, on the Cloud side
- **Details window:** an activity calendar, the cost of each model and project, and export to a spreadsheet
- **Share card:** a picture of your month in AI, ready to post
- **Notifications, if you want them:** a plan limit is close, or a long local job has finished
- **Free up memory:** unload a model with one click
- **Several engines:** finds them by itself, with nothing to set up in most cases
- **Private:** your usage stays on your Mac, with no account and no tracking
- **Built-in updates:** a dot on the gear tells you when there is a new version

<p align="center">
  <a href="#install">
    <picture>
      <source media="(prefers-reduced-motion: reduce)" srcset="docs/ad-still.jpg">
      <source type="image/avif" srcset="docs/ad.avif">
      <img src="docs/ad-still.jpg" width="100%" alt="Is your local AI thinking, or is it stuck? Localume shows its speed, memory, tokens, plan limits and how much money you have saved, right from the menu bar.">
    </picture>
  </a>
  <br><sub>Shown with sample data.</sub>
</p>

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

## Codex and Claude Code

If you use either, a **Local / Cloud** switch appears above the chart. There is nothing to connect: Localume reads the token counts both tools already save on your Mac.

- Hover over the total to see local, cloud and combined.
- **Plan limits:** both appear by themselves. Codex writes its limits in its logs. For Claude Code, Localume runs `claude -p /usage` in the background, at most every three minutes while the panel is open. Claude Code then checks with Anthropic, as it does when you type `/usage`. This uses no tokens, and Localume never sees your login. It reads only the saved limits from `~/.claude.json`. Switching off **Codex and Claude Code** in Settings stops it.
- **Forecast:** a limit that won't last until its reset shows when it runs out at your current pace. It is an estimate.
- **Projects** are named after the folder you worked in.
- Costs are what the same tokens would be at public API prices, not your subscription bill.
- It counts use on this Mac only, not the websites, phone apps or your other computers.
- Claude Code deletes old logs, so Localume keeps its own totals from the day you first open it.
- Local models you run through either tool stay out of the cloud total.

You can switch this off in Settings.

## Continue on this Mac

When a plan is nearly used up, or will be within 45 minutes, a **Continue on this Mac** button appears. It opens your project in Claude Code, in a new Terminal window, running on your local model. You can also press **Use my Mac** beside Plan Limits at any time.

- You need [Claude Code](https://code.claude.com/docs) and a model in oMLX, Ollama, llama.cpp or LM Studio with at least 64K tokens of context. For Ollama, you may need to raise the context length in its settings. Magnitude isn't supported.
- It starts a new session, whether you came from Claude Code or Codex. The model gets a short summary: your last requests, the last answers and where to look. That text goes only to the engine on your Mac, and its file is deleted as soon as it has been read.
- It asks before changing anything, and connected tools (MCP servers) are off to save space.
- Some models on llama.cpp and LM Studio, such as Qwen, reject one of Claude Code's messages. Localume then runs a small relay on your Mac that rearranges it, until you close the session. (In the next release; 1.6 doesn't have it yet.)
- Your Claude Code settings and login stay as they are. Only that one window uses the local model.
- Local models are usually slower and weaker than the online ones, so check their work.
- When your limit resets, a notification tells you that you can switch back.

## API equivalent

Online models are priced as themselves. A local model is priced as the most expensive frontier model, older flagships included, that it realistically performs like. Open **Details** to see each model. Savings don't count the electricity your Mac used.

| Local model | Score | Priced as | Score |
| --- | :---: | --- | :---: |
| Qwen 4 35B | 21% | Claude Opus 4.8 | 22–24% |
| Muse Glimmer 1.5 | 35% | Claude Opus 4.8 | 22–24% |
| DeepSeek V4.1 Flash 1214 | 57% | Claude Fable 5.1 | 57% |
| DeepSeek V4.1 Flash, earlier versions | 39% | Claude Opus 4.8 | 22–24% |
| gpt-oss 20B | 905 | GPT-4o | 875 |
| Gemma 4, Qwen 3.5 9B, Devstral Small 2 | – | GPT-4o | Estimate |

Percentages are [Terminal-Bench 4.1](https://benchmarklist.com/benchmarks/terminal_bench_4_1/), a coding test, and gpt-oss uses Design Arena website ratings; both checked on 1 January 2027. Test setups differ slightly, and one test is not the whole picture: Opus 4.8 is still ahead of Qwen 4 in some others.

Scores are for the original models at high effort, so a compressed or modified copy may do worse. Any other local model uses its own online price if you set one. To choose a different match, open **Your Models** from Settings.

## Updating

Localume checks for a new version when it opens and then once a day. When there is one, a blue dot appears on the gear: open Settings and press **Update**. It downloads the release from this repository, builds it on your Mac and restarts.

You can switch the automatic check off in Settings. See the [changelog](CHANGELOG.md) for what's new.

## Settings

Click the gear to choose what the panel and menu bar show, notifications, the currency, and whether Localume opens at login. **Your Models** is where you rename a model or change what it is compared with.

<details>
<summary><b>Settings file: model names, prices and ports</b></summary>

In Settings, press **Open Settings File**, then copy what you need from [config.example.json](config.example.json). Changes apply when you save.

| Key | Meaning | Default |
| --- | --- | --- |
| `models[].match` | Part of a model id | |
| `models[].name` | Name to show | Worked out from the id |
| `models[].price` | The model's own [OpenRouter](https://openrouter.ai/models) id. Also helps match a file with an unclear name | None |
| `models[].equivalent` | OpenRouter id of the model to price it as | See [above](#api-equivalent) |
| `models[].uncensored` | Show the red badge | If the id says so |
| `compareModel` | OpenRouter id to price a local model as when it has no match | None |
| `currency` | ISO code such as `GBP` | Your Mac's currency |
| `port` | oMLX port | Read from `~/.omlx/settings.json` |
| `ollamaPort` | Ollama port | 11434 |
| `llamaPort` | llama.cpp port | 8080 and 9931 |
| `lmStudioPort` | LM Studio port | 1234 |
| `magnitudeMemoryGB` | Memory your Magnitude model uses | Not shown |

Costs are estimates based on current list prices.

</details>

## Privacy

Your usage is read on your Mac and stays there. Codex and Claude Code logs also contain your conversations; Localume saves only times, model names, project folder names, token counts and its place in each log. Only **Continue on this Mac** uses the conversation itself, and only to write its short summary. The share card never includes project names. About once a day, Localume fetches three public things:

| From | What |
| --- | --- |
| openrouter.ai | Model prices |
| frankfurter.dev | An exchange rate, unless you use US dollars |
| github.com | The latest version number (can be switched off) |

None of these requests includes anything about you or your usage. If you use Claude Code, Localume also has it look up its own limits, as described under [Codex and Claude Code](#codex-and-claude-code).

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
