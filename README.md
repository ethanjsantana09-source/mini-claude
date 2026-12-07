# Mini Claude

A floating macOS widget. Each running Claude Code session gets its own little pixel character ("mini") whose pose shows what that session is doing. A question mark over its head means Claude needs you.

![pose sheet](sheet.png)

## Requirements
- macOS 13 or later, Swift 5.9+ (Xcode or the Command Line Tools)
- [Claude Code](https://claude.com/claude-code) signed in (`claude` on your PATH). Assist runs use your own Claude usage.
- For **Do it**: [cua-driver](https://github.com/trycua/cua) in `~/.local/bin`, `/opt/homebrew/bin` or `/usr/local/bin`
- Optional: [Ollama](https://ollama.com) with `qwen3.5:4b` for the local fallback; [Lume](https://github.com/trycua/cua) for the virtual Mac (`vm-setup.sh` installs it)

## Art style: pixel art
Sprites are 16×16 text grids in `Sprites.swift`. Pixel art over flat vector because:
- it needs no drawing tool, and every sprite change shows up in a diff
- most poses are the base body plus a ~10-pixel prop
- it stays crisp at the widget's 3× size (48 px), where vector art goes soft
- an automatic white sticker edge keeps every shape readable on any wallpaper

The character is a wide terracotta block with side nubs, two square black eyes and four legs.

## Poses and triggers
Rules are checked top to bottom, and the first match wins. The logic lives in `Classifier.swift`.

| Pose | Prop | Trigger |
|---|---|---|
| oops | sweat drop | tool error (4 s, then back to the previous pose) |
| celebrate | arms up + confetti | `Stop` (3 s, then idle) |
| thinking | eyes up, "…" | `UserPromptSubmit` |
| researching | magnifying glass | WebSearch / WebFetch / browser tools |
| reading | open book | Read / Grep / Glob |
| shipping | parcel | `git commit`, `git push`, `gh pr` |
| testing | test tube | Bash with test / jest / pytest / vitest |
| building | hard hat | Bash with install / build / make / cargo |
| terminal | `>_` screen | any other Bash |
| designing | brush + palette | edits to css/svg/png, Figma or Canva tools |
| writing | quill + scroll | edits to md/txt |
| **gaming** | **controller** | code edits in a game project (Godot, Unity, Unreal, LÖVE, phaser/three/pixi) |
| **app** | **at a computer** | code edits in an app project (Xcode, SwiftPM, Gradle, Flutter, react/next/vue/electron/expo) |
| coding | laptop | code edits anywhere else |
| delegating | holding a tiny white copy of itself | Agent / Task tool |
| idle → sleeping | blinking → "Z" | 3 s after Stop → 10 min after Stop |

A long-running command never makes a mini fall asleep. Only a finished session can go idle.

## Question mark
The question mark floats above the head and doesn't replace the pose, so you can still see what the mini was doing.

| Priority | Kind | Look | Set by | Cleared by |
|---|---|---|---|---|
| 1 | permission | yellow `?` + padlock, fast bounce (mini bounces too) | `Notification` permission prompt | the next tool, prompt or stop event |
| 2 | question | blue `?` | `AskUserQuestion` / `ExitPlanMode` | that tool finishing, or your next prompt |
| 3 | reminder | grey `?`, slow bounce | idle notification, or 60 s after Stop with no reply | your next prompt |

Hover a mini to see the project, its current pose, and Claude's message.

## Several tasks at once
- Each Claude session writes its own file, `~/.claude/mini-claude/sessions/<session_id>.json`, and gets its own mini.
- Minis appear left to right in start order. Past 6 the rest collapse into a `+N` chip.
- `SessionEnd` removes a mini, and a session with no events for 30 min is hidden.

## Moving around
- **Roaming:** every 2.5 to 5 minutes the minis walk together to a random corner on any of your screens. They stay put while any mini shows a `?`, while your pointer is on them, and they never walk to the corner your pointer is in.
- With **Reduce Motion** on (System Settings › Accessibility › Display), the minis don't roam.
- **Pin:** drag the widget anywhere and it stays there, even after a restart. A pin badge shows while it's pinned.
- **Unpin:** triple-click it, or right-click → Unpin. It walks to the nearest corner and starts roaming again.
- **Jump:** double-click a mini to go to its session. It waits for the system double-click interval first, so a triple-click doesn't also jump.

| Session runs in | Double-click goes to |
|---|---|
| Terminal / iTerm2 | the exact window and tab. macOS asks once for permission to control that app |
| VS Code, Cursor, Windsurf | the editor window for that project folder |
| Claude desktop app, anything else | brings that app forward |

A mini with a permission `?` jumps to the same place, since that's where the prompt is.

## Assist mode
Press **⌃⌥Space**, right-click the widget → Assist…, or run `mini-claude assist`.

1. If you have text highlighted in the front app, it's used directly. Otherwise the screen dims and you drag a box around what you want help with (Esc or a plain click cancels).
2. A bubble appears next to it. Type a request and press Return, or click **Explain**, **Fix** or **Do it**.
3. Claude Code runs in the background (`claude -p`, your normal login) and answers in the bubble, with **Copy** and **Ask again**. While it works it also shows up as its own mini.

| Button | What Claude may do |
|---|---|
| Ask, Explain, Fix | read the screenshot or text, search the web; answer only, no file changes |
| Do it | operate your apps in the background with cua-driver (click, type, fill fields, pick menus, drive Chrome tabs) and edit files in the most recently active Claude session's project folder |

**How "Do it" stays in check**
- The bubble shows live progress ("Opening Mail…", "Typing…") with a **Stop** button.
- **Always asks (enforced):** every shell command and AppleScript, file edits outside the project folder, and the cua-driver tools that would take the real screen or reach further (`kill_app`, `move_cursor`, `drag`, file uploads, downloads, installers, recording, scripts). Allow has no Return shortcut, so approving takes a real click.
- **Irreversible buttons (enforced):** every click, key press, typing and batch is checked against the real name of the button it hits. Buttons named like Send, Submit, Post, Delete, Trash, Buy, Pay, Order, Transfer, Confirm, Sign or Accept, pressing Return, typing a line break, and buttons it can't read the name of all ask first. Exception: clicks inside web pages driven through Chrome aren't checked yet, because their button names aren't mapped.
- **Second layer (relies on Claude):** Claude is also told to check with you through a `confirm` card before sending, deleting, buying or changing account settings, covering cases a button name doesn't reveal.
- **Never:** typing passwords, card or bank details, or completing purchases and transfers. It stops and hands those to you.
- Claude Code itself runs some read-only commands without asking (for example `echo`, `ls`).
- Closing the bubble stops the task and denies anything still waiting.
- Assist runs in a clean Claude Code: your plugins and their hooks (claude-mem, superpowers, ponytail…) are switched off for the run, and it gets only cua-driver plus Mini Claude's approval server. Your organization's managed plugins and your CLAUDE.md still apply.
- "Do it" runs are capped at 15 minutes, other requests at 5.

- **Screenshots** are saved to `~/.claude/mini-claude/assist/` and deleted when the bubble closes. What you pick is sent to Anthropic.
- **Permissions** are asked once:
  - Screen Recording, to capture the area. After granting it, click **Restart Mini Claude** in the bubble.
  - Accessibility, to read highlighted text. Box mode works without it.
- Each request takes roughly 10-20 seconds, uses your Claude usage, and is capped at 5 minutes.

## Modes
Like Claude Code's permission modes. Switch with the mode chip in the bubble or **⇧⇥**. Set the default from the widget's right-click menu → **Default mode**.

| Mode | Like Claude Code's | What asks you |
|---|---|---|
| **Ask** | Default | every click, keystroke, typing and command (looking around is free) |
| **Normal** | Accept edits | risky buttons (Send, Delete, Buy…), Return, line breaks, commands, risky tools |
| **Plan** | Plan mode | nothing runs: it only looks, then shows a numbered plan with **Go** / **Go (Ask)** |
| **Auto** | Bypass permissions | nothing, except a floor that always asks: buying, paying, orders, transfers, password or card fields, `sudo` / `rm -rf` |

- Every action goes through Mini Claude's approval check, which applies the mode. Only read-only lookups skip it.
- The runner wears a badge for Ask, Plan and Auto.
- The record notes which mode a request ran in.

## Document mode
The **Document** button runs a document workflow:
1. **Brief:** `brief.md` with the goal, audience, sections, length and a rubric. It uses the assignment's own rubric when one is on screen.
2. **Gather:** pulls facts from the highlighted material, memory, the web and project files. Anything missing is listed under Gaps; it never invents facts.
3. **Write:** into a copy of the open document (never the original), or a new file.
4. **Grade and revise:** scores the draft against the rubric in `rubric.md` (1–4 per criterion, with evidence), revises the weakest parts once, and re-scores.

Everything lands in `~/Desktop/Mini-Claude-Mem/Documents/<title>/`, and the bubble reports the scores and gaps. It doesn't run AI-detector checks or try to make the writing pass them.

## Team mode
Tick **Team** and pick 2–4 minis, then use Do it or Document:
1. **Split:** a planner divides the request into independent tasks and shows you the split with **Start team** and the approximate usage (tasks + 2 runs).
2. **Work:** each mini runs at the same time with its own tagged runner ("Mini 1", "Mini 2"…). The bubble shows each mini's live step.
3. **Shared brain:** a task board plus notes in the run folder. Minis read it first, post findings with `brain_note`, and finish with `task_done`.
4. **No collisions:** the first mini to act on an app owns it until it's done. Another mini trying the same app is refused and told who has it.
5. **Merge:** a final pass combines the results (and assembles the document, for Document). One record covers the whole team, with a section per mini.

It only speeds things up when the pieces are really separate (different apps, documents or research). Work inside one app goes one mini at a time. **Stop team** stops everything.

## Models and advisor
The **Models** menu in the bubble (the chip with the chip icon) has two parts:
- **Who does the work:** tick Haiku, Sonnet, Opus and/or Fable. A single run uses the first one ticked. Team minis take turns through the list (Mini 1 Haiku, Mini 2 Sonnet, …). With nothing ticked, Claude Code's default is used.
- **Lead / advisor:** Your default, Sonnet, Opus or Fable.
  - In Team mode the lead plans the split and merges the results, while the minis do the work ("Opus running Haiku/Sonnet agents").
  - It's also set as Claude Code's advisor for every run, so the workers can consult it mid-task.

Runner tags show each mini's model ("Mini 2 · sonnet"), and the record lists the models used.

## When Claude runs out: local fallback
If a run fails because Claude hit its usage limit (5-hour limit, rate limit, quota), Mini Claude restarts the same task on **qwen3.5:4b** in Ollama:
- It gets the original request plus the steps already done, and is told not to repeat them.
- The same mode, approvals and app locks apply. Team minis fall back one by one.
- The bubble says so, the runner wears a `qwen` badge, and the record notes the switch.

`install.sh` creates `mini-claude-qwen`: the same qwen3.5:4b weights with a 32k context, because Claude Code's instructions don't fit Ollama's default.

**Know this:** a 4B model is much weaker than Claude. It handles simple steps and lookups, but it can't be trusted with complex, multi-step app control. In a test it ran a cua-driver lookup correctly in about 80 s.

Turn it off from the widget menu → "Fall back to local model". If Ollama isn't running, the run stops with a message saying so.

## Voice
- **Hold ⌃⌥V** and talk, or click the 🎤 in the bubble. Recognition runs on your Mac when it can.
- **Starting words pick the button:** "do it …", "document …", "plan …", "team 3 …", "explain …", "fix …". Anything else is a question.
- **With the bubble open**, your words fill it in, and a starting word runs it straight away. **With no bubble**, the request runs immediately and the runner pops out while it's listening.
- **Speak answers** (widget menu) reads the first couple of sentences of each answer aloud.
- macOS asks once for Microphone and Speech Recognition permission.

## Schedules
- **Creating:** type a request and click the 🕐 in the bubble. Pick the button, a time, and once / every day / weekdays / every hour. It runs with your current mode and models.
- **Managing:** widget menu → **Schedules**: Run now, Pause, Delete.
- **When it runs:** only while your Mac is awake and Mini Claude is running. If the Mac was asleep at the time, it runs once when it can, then moves to the next time. It never interrupts you while you're typing a request.
- **Approvals:** they show in the runner's bubble, and on your phone if Phone control is on. Unanswered ones count as Deny after 10 minutes.
- Records say "Started from: Scheduled".

## Control from your phone (iCloud Drive)
Turn on widget menu → **Phone control**. That creates `iCloud Drive/Mini Claude/` with `inbox/`, `outbox/` and `approvals/`.
- **Request:** save a text file into `inbox/`. Start it with "do", "doc", "plan" or "team 3" to pick the button; otherwise it's a question.
- **Answer:** Mini Claude picks it up within a few seconds of iCloud syncing, runs it, and writes the answer to `outbox/<same name>.md`.
- **Approvals:** each one also appears in `approvals/<id>.txt`. Save `<id>.answer` containing `allow`, `deny`, or your answer. Whichever answers first (Mac bubble or phone) wins.

**iPhone Shortcut 1, "Ask Mini Claude":** Ask for Input (Text) → Text: the input → Save File to `iCloud Drive/Mini Claude/inbox/` (file name: Current Date as `yyyyMMdd-HHmmss`.txt, turn off "Ask Where to Save") → Wait 30 seconds → Get File from `Mini Claude/outbox/<same name>.md` (turn off "Error if not found") → Show Result.

**iPhone Shortcut 2, "Mini Claude approvals":** Get Contents of Folder `Mini Claude/approvals` → Repeat with each item: Show the file's text, then Choose from Menu (Allow / Deny) → Save Text ("allow" or "deny") as `<item name without .txt>.answer` in the same folder.

**Limits:**
- iCloud sync takes seconds to a minute each way, and the Mac must be awake.
- Anyone who can write to your iCloud Drive can send requests, which normally means only your own devices.
- iMessage control wasn't used, because reading Messages needs Full Disk Access.

## Phone notifications (ntfy)
Turn on widget menu → **Phone notifications (ntfy)…**. Mini Claude makes a private topic (copied to your clipboard), shows the setup steps, and sends a test.

On your iPhone, install **ntfy**, tap **+** and subscribe to that topic (server ntfy.sh).

**What notifies you:**
- **Finished:** a task started from your phone, a schedule or voice, or any task that took over a minute.
- **Needs you:** right away for phone, scheduled and voice tasks; after 20 s unanswered for others. Approvals carry **Allow / Deny** buttons, and questions carry up to three choices. Tapping one answers it, and whichever answers first (Mac bubble, phone file, or notification) wins.

Answers travel back through `<topic>-reply`, which Mini Claude checks every 3 s while something is waiting.

**Privacy:**
- **The topic is the password.** Anyone who knows it could read your notifications or send answers, so keep it private (turn it off and on again from the menu to get a new one).
- **Notification text goes through ntfy.sh's servers.** That's the task title, a short result, and the approval question.

## Where Mini Claude works
Right-click the widget › **Where Mini Claude works** to switch at any time. The switch applies to the next request.
1. **On your desktop:** the default. cua-driver acts on your apps in the background without taking your mouse, but it's the same screen, apps and clipboard you're using.
2. **Another desktop:** you stay on, say, Desktop 3 while Mini Claude works in apps that live on Desktop 1. It never brings an app forward (that would pull you over), opens apps in the background and acts on windows that aren't on screen. Picking it shows a short guide: pin each app it uses to that desktop once (switch to Desktop 1, right-click the app's Dock icon › Options › Assign To › This Desktop). It shares your real apps, accounts and clipboard, so don't use those apps yourself while it works, and a few apps that only take input in front won't work this way. Keep at least one window of each app open on that desktop: cua-driver can't open a new window in an app that has none without briefly bringing it forward.
3. **Virtual Mac:** a separate macOS virtual machine (Lume, by the makers of cua-driver) with its own screen, mouse, keyboard, clipboard and accounts. Claude still runs on your Mac and reaches cua-driver inside the VM over SSH, so approvals, modes, Team, records and notifications work the same.
   - **Set up once:** run `./vm-setup.sh`. It installs Lume to `~/.local`, downloads the macOS image (about 18 GB; about 26 GB on disk), sizes the VM at 4 cores and 6 GB, adds an SSH key in `~/.claude/mini-claude/`, and copies cua-driver in.
   - **Your part, inside the VM window:** allow CuaDriver under Accessibility and Screen Recording (or run `cua-driver permissions grant` there), and sign in to any accounts you want it to use.
   - **Menu:** picking Virtual Mac boots it in the background. **Show the virtual Mac** opens its window so you can watch (drag it onto Desktop 1 in Mission Control to keep it there), and **Stop the virtual Mac** frees its memory. If it's off when a request comes in, Mini Claude starts it and asks you to try again in a minute.
   - Files edited with Claude's file tools are on your Mac, not the VM.
   - To remove it: `~/.local/bin/lume delete mini-claude-vm`.

## Watching it work: the runner mini
During a "Do it", a second mini leaves the widget and acts it out:
- It walks to each button Claude presses and hops on it, and stands on text fields while Claude types (laptop pose). After a moment with nothing to do, it walks back to the widget.
- **Finding the spot:** cua-driver names each button ("Send"), and Mini Claude finds where that button is through macOS accessibility. If it can't, it uses the window's middle.
- **Window not visible:** if the app is on another desktop or minimized, the runner stays home labelled "working in Mail (hidden)". If another window covers it, the runner still goes to the spot, labelled "in Mail (behind)".
- **It only illustrates:** it follows Claude's progress reports, so it can trail the real click by about half a second. It ignores your clicks and never gets in the way.
- **Asking you:** when Claude needs you, the runner walks to wherever your pointer is (any desktop or screen) and asks in a speech bubble above its head, with a chime:
  - approvals show **Allow / Deny**
  - questions show choices or a text box (Claude now asks instead of guessing)
  - the bubble jumps to your pointer every 10 seconds and holds still in between, and never moves while your pointer is on it, so it can't slip away as you click
- `mini-claude demo TextEdit` sends the runner to any app's window, free, no Claude involved.

## Mini-Claude-Mem
- Every assist request (done, failed or stopped) is written to `~/Desktop/Mini-Claude-Mem/<date time> — <title>.md`: what you asked, what it did (step by step), how (tools, commands, every check with your answer), and the outcome with duration and approximate cost.
- The screenshot you picked is saved next to it.
- `index.md` lists every record. Assist reads it as memory, so "same as last time" works, and it opens a record only when it's relevant.
- macOS asks once for Desktop folder access.

## Skills
- Assist can use your personal skills (`~/.claude/skills`) plus the **watch**, **impeccable** and **agent-skills** plugins if you have them (`assistPlugins` in `Assist.swift`). All other plugins stay off for assist runs; `blockedSkills` lists skills that never load.
- Pick a skill from the **Skills** menu in the bubble, or let Claude choose one when it fits.
- **Bundled plugins:** put Claude Code plugins in `Plugins/` and `install.sh` builds them into the app, so they load in every run. See `Plugins/README.md`. That folder is git-ignored apart from its README.
  - A plugin named `humanizer` gets a level prompt: if you don't name a level, the pointer bubble asks (Professional, Semi-Professional, Casual or MLA). Skip means Professional. Phone and scheduled runs use Professional.
  - A plugin named `ai-checker` gets a popup: its scores appear at your pointer, the same way approvals do.

## Install
```bash
./install.sh
```
It builds `~/Applications/Mini Claude.app`, signs it with your first Apple Development certificate (or ad hoc if you have none), links `~/.local/bin/mini-claude` to it (for the CLI and hooks), and (re)loads the login item. It has to be a real signed app: macOS tracks a bare program file by path and signature, so its permissions break on every update and can't be reset.
Then merge `hooks.json` into `~/.claude/settings.json`.

**Launch at login** is handled by `~/Library/LaunchAgents/com.miniclaude.widget.plist`. It restarts the widget after a crash, but not after you choose Quit. To start it again after quitting:
```bash
launchctl kickstart gui/$(id -u)/com.miniclaude.widget
```

**Uninstall:**
```bash
launchctl bootout gui/$(id -u)/com.miniclaude.widget; rm ~/Library/LaunchAgents/com.miniclaude.widget.plist ~/.local/bin/mini-claude; mv ~/Applications/Mini\ Claude.app ~/.Trash/
```
Then remove the `mini-claude hook` entries from `~/.claude/settings.json`, or restore `~/.claude/settings.json.bak-mini-claude`.
Right-click the widget to pin, unpin or quit.

## Other commands
- `mini-claude sheet out.png`: writes the pose sheet as a PNG
- `mini-claude preview out.html`: writes an animated HTML sheet
- `mini-claude assist`: opens assist mode in the running widget
- `mini-claude do|ask|document [--mode ask|normal|plan|auto] [--team 2-4] [--model haiku,sonnet] [--advisor opus] [--local] "<request>"`: run a request straight away (Shortcuts, scripts). With `--team` it starts the team without showing the split first. `--model` / `--advisor` also become your saved picks. `--local` runs on the qwen fallback directly (for testing)
- `mini-claude demo <App>`: watch the runner walk to an app's window
- `mini-claude mcp`: the approval server Claude Code starts for "Do it" runs (not for direct use)
- `mini-claude jump <session-id>`: same as double-clicking that session's mini
- `MINI_CLAUDE_HOP_SECONDS=5 mini-claude`: roam every 5 s, for testing
- `swift test`: 50+ tests covering the classifier, question-mark logic, sprites, the hook, corner math, click mapping and assist prompt/permissions

## Security and privacy
- **What leaves your Mac:** the text or screenshot you pick, sent to Anthropic through Claude Code. With ntfy on, task titles, short results and approval questions go through ntfy.sh. Nothing else is sent anywhere.
- **What's stored:** records with your request, the selected text and the screenshot go to `~/Desktop/Mini-Claude-Mem/`. Delete them whenever you like.
- **Approvals:** every action that changes something goes through Mini Claude's approval server. **Auto** mode skips most of them, including shell commands other than `sudo` / `rm -rf`, so use it only for tasks you'd trust a script with.
- **Phone control** trusts anything written to `iCloud Drive/Mini Claude/`, and **ntfy** trusts anyone who knows the topic. Phone requests run in your default mode, so keep that on Normal or Ask if you turn these on.
- **Virtual Mac:** the Lume image keeps its default login (`lume` / `lume`) with SSH on. It's only reachable from your Mac's private VM network; change it inside the VM if that matters to you. `vm-setup.sh` downloads Lume's installer from the `main` branch of trycua/cua; read it first if you prefer.
- Mini Claude never types passwords or card details and never completes purchases; it hands those to you.

Found a security problem? Please open a private security advisory on GitHub instead of a public issue.

## Limits
- macOS 13+ only.
- Only Claude Code sessions are tracked: CLI and the desktop app's Code tab, not claude.ai chats.
- Double-clicking a Claude desktop app session only brings the Claude app forward; there's no public link to a specific session.
- Notification banners sit above the widget, so a mini in a top corner can be briefly hidden.
- If a subagent's tool event arrives while the parent session waits on a permission prompt, the `?` clears early.
- Bash poses are guessed from keywords, so `rm -rf build` shows the hard hat.
- "Do it" is unreliable with drag-and-drop, canvas apps (Figma, games) and apps that hide controls from accessibility, and it can't get past CAPTCHAs.
- Without a signing certificate, every rebuild resets macOS permissions.
- Only one widget runs at a time: starting another copy (opening the app by hand, say) makes the older one quit.
- Each run's raw output is kept in its run folder (`~/.claude/mini-claude/assist/run-*/run.jsonl`) while it runs, for troubleshooting. Run folders are deleted when the run ends.
