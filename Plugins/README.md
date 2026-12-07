# Bundled plugins (optional)

Put Claude Code plugins here (each folder needs `.claude-plugin/plugin.json`) and `./install.sh`
copies them into the app. Every assist run loads them with `--plugin-dir`, so their skills work
without the Claude desktop app.

Mini Claude has extra UI for two plugin names if you add them:
- `humanizer`: asks you for a writing level (Professional, Semi-Professional, Casual, MLA) when the request doesn't name one.
- `ai-checker`: shows its scores in a popup at your pointer, like an approval.

Everything in this folder except this file is git-ignored, so your own plugins stay private.
