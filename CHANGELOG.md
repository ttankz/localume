# Changelog

## Unreleased

- Continue on this Mac now works with Qwen models on llama.cpp and LM Studio. Their chat templates rejected one of Claude Code's messages, so it only retried. Localume now passes requests through a small relay on your Mac when the engine needs it.
- Claude Code is now told how much context the local model really has. It assumed far more, so a longer session could overflow before it compacted.
- An LM Studio model that loads on demand with too little context is now reported, instead of failing after it starts.
- The welcome window no longer cuts off its first hint.
- Windows: a damaged token history file is kept aside instead of being overwritten.
- Continue on this Mac now works when your shell has a proxy set.
- Continue on this Mac stays on your Mac even if a Claude Code settings file names another server or API key. In 1.6 such a file took priority, so the session could go online.

## 1.6 (2 January 2027)

**Mac**
- Codex and Claude Code usage, with a **Local / Cloud** switch. Hover over the total to see local, cloud and combined
- Plan limits for Claude Code and Codex, on the Cloud side of the panel
- **Continue on this Mac**: when a plan is about to run out, one button opens your project in Claude Code on your local model, with a short summary of where you were. A notification tells you when the plan is back
- Forecast: see when a limit runs out at your current pace
- The panel keeps its size when you switch views
- Less work in the background while the panel is closed
- **Details** window: activity calendar, cost of each model and project, and export to a spreadsheet
- **Share** card with your last 30 days or all time
- Notifications for plan limits and finished local work, off until you switch them on
- Unload a model from the panel to free its memory
- Choose what the menu bar shows: the model, tokens today, money saved, limit used or only the icon
- **Your Models**: rename a model or change what it is compared with, without editing a file
- Costs are real API equivalents: online models at their own price, local ones as the frontier model they perform most like
- A welcome window for new users
- Fixed: memory use grew each time a number changed on screen
- Fixed: models were sometimes named after whoever published them
- Settings file changes apply at once. `compareModel` now only covers local models with no match, and `compareName` is no longer used

## 1.5 (30 December 2026)

**Mac**
- One **Tokens Used** total, with a breakdown when you hover over it
- Checks for new versions daily, with a blue dot on the gear
- Models that oMLX hands to Splash are labelled Splash
- One engine's unreadable records no longer hide usage from the others
- Warns about mistakes in the settings file
- No longer freezes on slow internet
- Clearer first screen for new users

**Windows**
- Shows total tokens, read and written together

## 1.4 (25 December 2026)

- Works with Ollama, llama.cpp and LM Studio
- First, early Windows version

## 1.3 (25 December 2026)

- First public release: oMLX and Magnitude, settings, animations and built-in updates
