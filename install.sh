#!/bin/bash
# Build, sign and (re)install Mini Claude as ~/Applications/Mini Claude.app.
# A real, signed app bundle is what lets macOS keep its permissions (Screen Recording, Accessibility,
# Automation) attached across updates; a bare executable is tracked by path and loses them.
# Override the certificate with MINI_CLAUDE_SIGN_IDENTITY.
set -euo pipefail
cd "$(dirname "$0")"

swift build -c release

APP="$HOME/Applications/Mini Claude.app"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/mini-claude "$APP/Contents/MacOS/mini-claude"
# optional plugins from Plugins/ (see Plugins/README.md), loaded into every run with --plugin-dir
rm -rf "$APP/Contents/Resources/Plugins"
mkdir -p "$APP/Contents/Resources/Plugins"
for d in Plugins/*; do
  if [ -f "$d/.claude-plugin/plugin.json" ]; then cp -R "$d" "$APP/Contents/Resources/Plugins/"; fi
done
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.miniclaude.widget</string>
  <key>CFBundleName</key><string>Mini Claude</string>
  <key>CFBundleDisplayName</key><string>Mini Claude</string>
  <key>CFBundleExecutable</key><string>mini-claude</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.8</string>
  <key>CFBundleVersion</key><string>18</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSMicrophoneUsageDescription</key>
  <string>Mini Claude listens while you hold ⌃⌥V or click the mic, so you can talk to it instead of typing.</string>
  <key>NSSpeechRecognitionUsageDescription</key>
  <string>Mini Claude turns what you say into a request. Recognition runs on your Mac when possible.</string>
  <key>NSAppleEventsUsageDescription</key>
  <string>Mini Claude switches to the Terminal or iTerm2 tab where a Claude session is running when you double-click it.</string>
</dict>
</plist>
PLIST

IDENTITY="${MINI_CLAUDE_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}"
if [ -n "$IDENTITY" ]; then
  codesign --force --sign "$IDENTITY" "$APP"
else
  # ad-hoc signature: runs fine, but macOS asks for permissions again after each rebuild
  codesign --force --sign - "$APP"
  echo "No Apple Development certificate found; signed ad hoc (macOS will re-ask for permissions after each update)." >&2
fi
# make the bundle ID known to macOS right away (so tccutil and System Settings see "Mini Claude")
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP"

# local fallback model: qwen3.5:4b with room for Claude Code's instructions (same weights, no new download)
MODELS="$(command -v ollama >/dev/null && ollama list 2>/dev/null || true)"  # captured first: grep -q + pipefail misreports
if grep -q "^qwen3.5:4b" <<<"$MODELS" && ! grep -q "^mini-claude-qwen" <<<"$MODELS"; then
  printf 'FROM qwen3.5:4b\nPARAMETER num_ctx 32768\n' > "${TMPDIR:-/tmp}/mini-claude-qwen.Modelfile"
  ollama create mini-claude-qwen -f "${TMPDIR:-/tmp}/mini-claude-qwen.Modelfile" >/dev/null && echo "Created local fallback model mini-claude-qwen"
fi

# the CLI and the Claude Code hooks keep using ~/.local/bin/mini-claude
mkdir -p ~/.local/bin
ln -sf "$APP/Contents/MacOS/mini-claude" ~/.local/bin/mini-claude

# start at login; restart after a crash but not after Quit
AGENT="$HOME/Library/LaunchAgents/com.miniclaude.widget.plist"
mkdir -p "$(dirname "$AGENT")"
cat > "$AGENT" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>com.miniclaude.widget</string>
  <key>ProgramArguments</key><array><string>$APP/Contents/MacOS/mini-claude</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <key>ProcessType</key><string>Interactive</string>
</dict>
</plist>
PLIST
launchctl bootout "gui/$(id -u)/com.miniclaude.widget" 2>/dev/null || true
# bootout finishes asynchronously; retry until the old job is gone
for _ in 1 2 3 4 5 6 7 8 9 10; do
  launchctl bootstrap "gui/$(id -u)" "$AGENT" 2>/dev/null && break
  sleep 0.5
done
launchctl print "gui/$(id -u)/com.miniclaude.widget" >/dev/null
echo "Installed $APP"
