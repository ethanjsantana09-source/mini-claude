import AppKit
import MiniClaudeCore

/// Brings the user to the place a session runs: the exact Terminal/iTerm2 tab, the editor window
/// for its folder, or else just the host app (the Claude desktop app has no public per-session link).
func jump(to s: SessionState) {
    let bundle = s.hostApp ?? ""
    // only a plain tty path is ever spliced into AppleScript
    let tty = s.tty.flatMap { $0.range(of: #"^/dev/ttys\d+$"#, options: .regularExpression) != nil ? $0 : nil }

    if let tty, bundle == "com.apple.Terminal" || s.termProgram == "Apple_Terminal",
       runAppleScript(terminalScript(tty)) { return }
    if let tty, bundle == "com.googlecode.iterm2" || s.termProgram == "iTerm.app",
       runAppleScript(itermScript(tty)) { return }

    guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else {
        NSSound.beep()
        return
    }
    let config = NSWorkspace.OpenConfiguration()
    config.activates = true
    if s.termProgram == "vscode", !s.cwd.isEmpty {
        // VS Code, Cursor, Windsurf…: opening the folder focuses the window that has it
        NSWorkspace.shared.open([URL(fileURLWithPath: s.cwd)], withApplicationAt: appURL, configuration: config)
    } else {
        NSWorkspace.shared.openApplication(at: appURL, configuration: config)
    }
}

func runAppleScript(_ source: String) -> Bool {
    var error: NSDictionary?
    let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
    return error == nil && result?.stringValue == "found"
}

func terminalScript(_ tty: String) -> String {
    """
    tell application "Terminal"
      repeat with w in windows
        repeat with t in tabs of w
          if tty of t is "\(tty)" then
            set selected of t to true
            set index of w to 1
            activate
            return "found"
          end if
        end repeat
      end repeat
    end tell
    return "missing"
    """
}

func itermScript(_ tty: String) -> String {
    """
    tell application "iTerm2"
      repeat with w in windows
        repeat with t in tabs of w
          repeat with s in sessions of t
            if tty of s is "\(tty)" then
              select w
              select t
              select s
              activate
              return "found"
            end if
          end repeat
        end repeat
      end repeat
    end tell
    return "missing"
    """
}
