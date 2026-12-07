import XCTest
@testable import MiniClaudeCore

final class ClassifierTests: XCTestCase {
    func ev(_ name: String, tool: String? = nil, input: [String: Any] = [:], extra: [String: Any] = [:]) -> HookEvent {
        var j: [String: Any] = ["hook_event_name": name, "tool_input": input]
        if let tool { j["tool_name"] = tool }
        j.merge(extra) { $1 }
        return HookEvent(json: j)
    }

    func run(_ events: [HookEvent], type: ProjectType = .code) -> SessionState {
        var s = SessionState()
        s.projectType = type
        for e in events { s = apply(e, to: s, now: 100) }
        return s
    }

    func testToolPoses() {
        let cases: [(String, [String: Any], ProjectType, Pose)] = [
            ("WebSearch", [:], .code, .researching),
            ("mcp__Claude_Browser__navigate", [:], .code, .researching),
            ("Read", [:], .code, .reading),
            ("Grep", [:], .code, .reading),
            ("Bash", ["command": "npx vitest run"], .code, .testing),
            ("Bash", ["command": "git commit -m 'add tests'"], .code, .shipping),
            ("Bash", ["command": "gh pr create"], .code, .shipping),
            ("Bash", ["command": "npm install three"], .code, .building),
            ("Bash", ["command": "ls -la"], .code, .terminal),
            ("Edit", ["file_path": "/a/style.css"], .game, .designing),
            ("Write", ["file_path": "/a/README.md"], .app, .writing),
            ("Edit", ["file_path": "/a/player.ts"], .game, .gaming),
            ("Edit", ["file_path": "/a/App.swift"], .app, .app),
            ("Edit", ["file_path": "/a/x.py"], .code, .coding),
            ("Agent", [:], .code, .delegating),
            ("mcp__figma__use_figma", [:], .code, .designing),
        ]
        for (tool, input, type, want) in cases {
            XCTAssertEqual(run([ev("PreToolUse", tool: tool, input: input)], type: type).pose, want, tool)
        }
    }

    func testUnknownToolKeepsPose() {
        let s = run([ev("PreToolUse", tool: "Read"), ev("PreToolUse", tool: "mcp__x__thing")])
        XCTAssertEqual(s.pose, .reading)
    }

    func testLifecycle() {
        XCTAssertEqual(run([ev("UserPromptSubmit")]).pose, .thinking)
        let stopped = run([ev("UserPromptSubmit"), ev("Stop")])
        XCTAssertEqual(display(stopped, now: 101).pose, .celebrate)
        XCTAssertEqual(display(stopped, now: 110).pose, .idle)
        XCTAssertNil(display(stopped, now: 110).ask)
        XCTAssertEqual(display(stopped, now: 170).ask, .reminder)
        XCTAssertEqual(display(stopped, now: 800).pose, .sleeping)
    }

    func testLongRunningToolDoesNotSleep() {
        let s = run([ev("PreToolUse", tool: "Bash", input: ["command": "make"])])
        XCTAssertEqual(display(s, now: 1000).pose, .building)
    }

    func testOopsRevertsToPreviousPose() {
        let s = run([ev("PreToolUse", tool: "Read"), ev("PostToolUseFailure", tool: "Read")])
        XCTAssertEqual(display(s, now: 101).pose, .oops)
        XCTAssertEqual(display(s, now: 106).pose, .reading)
    }

    func testPermissionSetAndCleared() {
        let perm = ev("Notification", extra: ["notification_type": "permission_prompt", "message": "Claude needs your permission to use Bash"])
        var s = run([ev("PreToolUse", tool: "Bash", input: ["command": "rm x"]), perm])
        XCTAssertEqual(display(s, now: 100).ask, .permission)
        XCTAssertEqual(s.pose, .terminal, "pose stays visible under the question mark")
        s = apply(ev("PostToolUse", tool: "Bash"), to: s, now: 101)
        XCTAssertNil(display(s, now: 101).ask)
    }

    func testQuestionFromAskTool() {
        let s = run([ev("PreToolUse", tool: "AskUserQuestion", input: ["questions": [["question": "Pick one?"]]])])
        XCTAssertEqual(display(s, now: 100).ask, .question)
        XCTAssertEqual(s.message, "Pick one?")
        XCTAssertNil(display(apply(ev("PostToolUse", tool: "AskUserQuestion"), to: s, now: 101), now: 101).ask)
    }

    func testPriorityPermissionBeatsReminder() {
        let s = run([
            ev("Notification", extra: ["notification_type": "idle_prompt"]),
            ev("Notification", extra: ["notification_type": "permission_prompt"]),
        ])
        XCTAssertEqual(display(s, now: 100).ask, .permission)
        XCTAssertEqual(run([ev("Notification", extra: ["notification_type": "idle_prompt"])]).asks, [.reminder])
    }

    func testProjectTypeDetection() throws {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        XCTAssertEqual(detectProjectType(tmp.path), .code)
        try #"{"dependencies":{"react":"18"}}"#.write(to: tmp.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(detectProjectType(tmp.path), .app)
        try #"{"dependencies":{"phaser":"3","react":"18"}}"#.write(to: tmp.appendingPathComponent("package.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(detectProjectType(tmp.path), .game)
    }
}

final class SpriteAndHookTests: XCTestCase {
    func testEveryPoseRendersAndRowsAreSixteenWide() {
        for l in [body, standardLegs, armsDown, armLeft, armsUp] + faces.values + art.values.flatMap({ $0.layers + ($0.alt ?? []) }) {
            for row in l.rows { XCTAssertEqual(row.count, 16, row) }
        }
        for ask in Ask.allCases { for row in askLayer(ask) { XCTAssertEqual(row.count, 16, row) } }
        for p in Pose.allCases {
            XCTAssertEqual(renderRGBA(Display(pose: p, ask: .permission), t: 0.6).count, spriteWidth * spriteHeight * 4)
        }
    }

    func testHookWritesAndDeletesSessionFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        func send(_ j: [String: Any]) { runHook(stdin: try! JSONSerialization.data(withJSONObject: j), dir: dir, now: 10) }
        send(["session_id": "../evil/abc", "hook_event_name": "PreToolUse", "tool_name": "Read", "cwd": "/tmp"])
        let sessions = loadSessions(dir: dir)
        XCTAssertEqual(sessions.map(\.id), ["evilabc"], "session id is sanitised to a plain file name")
        XCTAssertEqual(sessions.first?.state.pose, .reading)
        XCTAssertEqual(sessions.first?.state.project, "tmp")
        send(["session_id": "../evil/abc", "hook_event_name": "SessionEnd"])
        XCTAssertTrue(loadSessions(dir: dir).isEmpty)
        runHook(stdin: Data("not json".utf8), dir: dir)  // must not crash
    }
}

final class RoamingTests: XCTestCase {
    let main = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let side = CGRect(x: 1000, y: 0, width: 500, height: 400)
    let size = CGSize(width: 100, height: 80)

    func testCornersCoverEveryScreen() {
        XCTAssertEqual(allCorners([main, side]).count, 8)
        let br = Corner(screen: main, right: true, top: false).origin(for: size)
        XCTAssertEqual(br, CGPoint(x: 884, y: 16))
        XCTAssertEqual(Corner(screen: side, right: false, top: true).origin(for: size), CGPoint(x: 1016, y: 304))
    }

    func testNearestCorner() {
        let c = nearestCorner(to: CGPoint(x: 1390, y: 10), size: size, screens: [main, side])
        XCTAssertEqual(c, Corner(screen: side, right: true, top: false))
    }

    func testClampKeepsPinnedWidgetOnScreen() {
        XCTAssertEqual(clamp(CGPoint(x: 950, y: 790), size: size, screens: [main]), CGPoint(x: 900, y: 720))
        // screen it was on is gone: falls back to the first screen
        XCTAssertEqual(clamp(CGPoint(x: 3000, y: 50), size: size, screens: [main]), CGPoint(x: 900, y: 50))
    }

    func testCellIndex() {
        func idx(_ x: CGFloat) -> Int? { cellIndex(atX: x, padding: 6, cell: 64, spacing: 4, count: 3) }
        XCTAssertNil(idx(3))
        XCTAssertEqual(idx(10), 0)
        XCTAssertNil(idx(72))   // gap between cells
        XCTAssertEqual(idx(80), 1)
        XCTAssertEqual(idx(150), 2)
        XCTAssertNil(idx(230))  // past the last mini
    }
}

final class AssistTests: XCTestCase {
    func testOnlyDoItCanActAndRisksGoThroughApproval() {
        let ask = assistArguments(action: .explain, prompt: "p", shotDir: "/s", mcpConfig: "/m.json", settings: "{}")
        XCTAssertFalse(ask.contains("acceptEdits"))
        XCTAssertFalse(ask.contains("--permission-prompt-tool"))
        XCTAssertFalse(ask.joined(separator: " ").contains("cua-driver"))
        let doIt = assistArguments(action: .doIt, prompt: "p", shotDir: "/s", mcpConfig: "/m.json", settings: "{}")
        XCTAssertTrue(doIt.contains("acceptEdits"))
        XCTAssertEqual(doIt[doIt.firstIndex(of: "--permission-prompt-tool")! + 1], approveTool)
        let allowed = doIt[doIt.firstIndex(of: "--allowedTools")! + 1].components(separatedBy: ",")
        XCTAssertTrue(allowed.contains("mcp__cua-driver__get_window_state"))
        XCTAssertTrue(allowed.contains(confirmTool))
        XCTAssertTrue(allowed.contains(askTool))
        // these must always reach `approve` (which checks button labels or asks)
        for risky in ["Bash", "mcp__cua-driver__click", "mcp__cua-driver__press_key", "mcp__cua-driver__type_text",
                      "mcp__cua-driver__run_steps", "mcp__cua-driver__run_script",
                      "mcp__cua-driver__kill_app", "mcp__cua-driver__move_cursor", "mcp__cua-driver__drag",
                      "mcp__cua-driver__browser_set_input_files", "mcp__cua-driver__install_extension", approveTool] {
            XCTAssertFalse(allowed.contains(risky), risky)
        }
    }

    func testRunsAreIsolatedFromUserPluginsAndServers() {
        for action in AssistAction.allCases {
            let args = assistArguments(action: action, prompt: "p", shotDir: "/s", mcpConfig: "/m.json", settings: "{}")
            XCTAssertTrue(args.contains("--strict-mcp-config"), action.rawValue)
            XCTAssertTrue(args.contains("Skill(socratic-tutor),Skill(browserclaw),Skill(anthropic-skills:complete)"), action.rawValue)
            XCTAssertTrue(args[args.firstIndex(of: "--allowedTools")! + 1].contains("Skill"))
            XCTAssertEqual(args[args.firstIndex(of: "--settings")! + 1], "{}")
        }
        let off = pluginsOffSettings(userSettings: Data(#"{"enabledPlugins":{"claude-mem@x":true,"ponytail@y":true,"watch@claude-video":true},"theme":"dark"}"#.utf8))
        XCTAssertEqual(off, #"{"enabledPlugins":{"claude-mem@x":false,"ponytail@y":false,"watch@claude-video":true}}"#)
        XCTAssertNil(pluginsOffSettings(userSettings: nil))
        let explain = assistMCPConfig(action: .explain, miniClaude: "/mc", cuaDriver: "/cua", approvalDir: "/d")
        XCTAssertTrue((explain["mcpServers"] as! [String: Any]).isEmpty)
        let doIt = assistMCPConfig(action: .doIt, miniClaude: "/mc", cuaDriver: "/cua", approvalDir: "/d")["mcpServers"] as! [String: Any]
        XCTAssertEqual(Set(doIt.keys), ["miniclaude", "cua-driver"])
    }

    func testStreamParsing() {
        XCTAssertEqual(parseStreamEvents(#"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t1","name":"mcp__cua-driver__type_text","input":{"text":"hi"}}]}}"#),
                       [.toolUse(id: "t1", name: "mcp__cua-driver__type_text", inputJSON: #"{"text":"hi"}"#)])
        XCTAssertEqual(parseStreamEvents(#"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t1","content":[{"type":"text","text":"ok"}]}]}}"#),
                       [.toolResult(id: "t1", text: "ok")])
        XCTAssertEqual(parseStreamEvents(#"{"type":"result","subtype":"success","is_error":false,"result":" Sent. ","total_cost_usd":0.12}"#),
                       [.result("Sent.", isError: false, cost: 0.12)])
        XCTAssertEqual(progressLine("\nFound the reply box.\nMore"), "Found the reply box.")
        XCTAssertEqual(describeTool("mcp__cua-driver__launch_app", input: ["name": "Mail"]), "Opening Mail…")
        XCTAssertTrue(parseStreamEvents(#"{"type":"system","subtype":"init"}"#).isEmpty)
        XCTAssertTrue(parseStreamEvents("not json").isEmpty)
    }

    func testApprovalText() {
        XCTAssertEqual(approvalText(toolName: "Bash", input: ["command": "osascript -e 'x'"]).title, "Run this AppleScript?")
        XCTAssertEqual(approvalText(toolName: "Bash", input: ["command": "ls"]).detail, "ls")
        XCTAssertEqual(approvalText(toolName: "mcp__cua-driver__kill_app", input: ["pid": 4]).title, "Allow “kill app”?")
    }

    func testPromptMentionsInputs() {
        let p = assistPrompt(action: .fix, request: "why red?", imagePath: "/s/shot.png", selectedText: "let x = 1", folder: "/proj")
        XCTAssertTrue(p.contains("/s/shot.png"))
        XCTAssertTrue(p.contains("let x = 1"))
        XCTAssertTrue(p.contains("why red?"))
        XCTAssertTrue(p.contains("Do not change any files"))
        XCTAssertTrue(assistPrompt(action: .doIt, request: "r", imagePath: nil, selectedText: nil, folder: "/p").contains("Carry it out"))
        XCTAssertFalse(assistPrompt(action: .explain, request: "r", imagePath: nil, selectedText: nil, folder: "/p").contains("screenshot"))
    }

    func testScreencaptureRectFlipsY() {
        // a 200x100 box whose top edge is 50pt below the top of a 900pt-tall primary screen
        XCTAssertEqual(screencaptureRect(CGRect(x: 10, y: 750, width: 200, height: 100), primaryHeight: 900), "10,50,200,100")
    }

    func testAssistFolderPicksMostRecentExistingProject() {
        var a = SessionState(); a.cwd = "/old"; a.updatedAt = 1
        var b = SessionState(); b.cwd = "/new"; b.updatedAt = 5
        var c = SessionState(); c.cwd = "/gone"; c.updatedAt = 9
        XCTAssertEqual(assistFolder(sessions: [a, b, c], fallback: "/fb", exists: { $0 != "/gone" }), "/new")
        XCTAssertEqual(assistFolder(sessions: [], fallback: "/fb", exists: { _ in true }), "/fb")
    }
}

final class ApprovalBoxTests: XCTestCase {
    func testAskWaitsForAnswer() {
        let dir = NSTemporaryDirectory() + "mc-approve-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        for allow in [true, false] {
            let answered = expectation(description: "answered")
            var result: Bool?
            DispatchQueue.global().async {
                result = ApprovalBox.ask("Run this command?", "ls", isCode: true, dir: dir, timeout: 5, poll: 0.02)
                answered.fulfill()
            }
            var req: ApprovalRequest?
            for _ in 0..<200 where req == nil { req = ApprovalBox.pending(dir: dir); Thread.sleep(forTimeInterval: 0.01) }
            XCTAssertEqual(req?.detail, "ls")
            ApprovalBox.answer(req!.id, allow: allow, dir: dir)
            wait(for: [answered], timeout: 5)
            XCTAssertEqual(result, allow)
            XCTAssertNil(ApprovalBox.pending(dir: dir))
        }
    }

    func testClosedBubbleDenies() {
        let dir = NSTemporaryDirectory() + "mc-approve-" + UUID().uuidString
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.1) { try? FileManager.default.removeItem(atPath: dir) }
        XCTAssertFalse(ApprovalBox.ask("t", "d", isCode: false, dir: dir, timeout: 5, poll: 0.02))
    }
}


final class DoItTests: XCTestCase {
    let stateText = """
    window_id=79 pid=1717 size=1366x858 elements=943 snapshot_id=s00000003 ui_tree_revision=1
    element_token for row [N] = s00000003:N (row [2] is "s00000003:2")

    - [0] AXWindow "Mail" [actions=[raise]]
      - AXGroup "Toolbar"
        - [6] AXButton "Send" [actions=[press]]
        - [7] AXButton "Reply" [actions=[press]]
        - [9] AXTextField "To:" [actions=[]]
    """

    func elementsMap() -> [String: ElementInfo] { elements(fromWindowState: stateText, input: ["pid": 1717, "window_id": 79]) }

    func testWindowTreeAndElements() {
        let tree = parseWindowTree(stateText)
        XCTAssertEqual(tree[6]?.label, "Send")
        XCTAssertEqual(tree[9]?.role, "AXTextField")
        XCTAssertNil(tree[1])
        let map = elementsMap()
        XCTAssertEqual(map["s00000003:7"], ElementInfo(role: "AXButton", label: "Reply", pid: 1717, windowId: 79, shotWidth: 1366, shotHeight: 858))
        // JSON form (structured content) works too
        let json = #"{"snapshot_id":"s9","pid":5,"screenshot_width":100,"screenshot_height":50,"tree_markdown":"- [3] AXButton \"OK\""}"#
        XCTAssertEqual(elements(fromWindowState: json, input: ["window_id": 2])["s9:3"]?.label, "OK")
    }

    func testActionTargets() {
        let map = elementsMap()
        let t = actionTargets(toolName: "mcp__cua-driver__click", input: ["pid": 1717, "window_id": 79, "element_token": "s00000003:7"], elements: map)
        XCTAssertEqual(t.first?.kind, .click)
        XCTAssertEqual(t.first?.element?.label, "Reply")
        let batch = actionTargets(toolName: "mcp__cua-driver__run_steps", input: ["steps": [
            ["tool": "click", "args": ["pid": 1717, "window_id": 79, "element_token": "s00000003:9"]],
            ["tool": "type_text", "args": ["pid": 1717, "window_id": 79, "text": "sam@example.com"]],
        ]], elements: map)
        XCTAssertEqual(batch.map(\.kind), [.click, .type])
        XCTAssertTrue(actionTargets(toolName: "mcp__cua-driver__get_window_state", input: [:], elements: map).isEmpty)
    }

    func testRiskyButtonsAskAndSafeOnesDont() {
        let map = elementsMap()
        func decide(_ tool: String, _ input: [String: Any]) -> ApprovalDecision {
            approvalDecision(toolName: "mcp__cua-driver__" + tool, input: input, elements: map, appName: "Mail")
        }
        XCTAssertEqual(decide("click", ["element_token": "s00000003:7"]), .allow)
        XCTAssertEqual(decide("click", ["element_token": "s00000003:6"]),
                       .ask(title: "Click “Send” in Mail?", detail: "This looks like it can't be undone.", isCode: false))
        if case .allow = decide("click", ["element_token": "s99:1"]) { XCTFail("unknown button must ask") }
        if case .allow = decide("press_key", ["key": "return"]) { XCTFail("Return must ask") }
        XCTAssertEqual(decide("press_key", ["key": "tab"]), .allow)
        XCTAssertEqual(decide("type_text", ["text": "hello"]), .allow)
        XCTAssertEqual(decide("run_steps", ["steps": [["tool": "set_value", "args": ["element_token": "s00000003:9", "value": "a\nb"]]]]), .allow)
        if case .allow = decide("type_text", ["text": "hello\n"]) { XCTFail("typing a newline must ask") }
        if case .allow = decide("run_steps", ["steps": [["tool": "click", "args": ["element_token": "s00000003:7"]],
                                                       ["tool": "click", "args": ["element_token": "s00000003:6"]]]]) {
            XCTFail("a batch containing Send must ask")
        }
        if case .allow = decide("run_script", ["script": "x"]) { XCTFail("scripts must ask") }
        if case .allow = approvalDecision(toolName: "Bash", input: ["command": "ls"], elements: map, appName: nil) { XCTFail("shell must ask") }
        XCTAssertTrue(isRiskyLabel("Delete Message"))
        XCTAssertFalse(isRiskyLabel("Reply"))
        XCTAssertFalse(isRiskyLabel("Postcard"))
    }

    func testBatchFormats() {
        let map = elementsMap()
        let forms: [[String: Any]] = [
            ["tool": "click", "args": ["element_token": "s00000003:6"]],
            ["tool": "click", "element_token": "s00000003:6", "expect": [["gone": true]]],
            ["click": ["element_token": "s00000003:6"]],
            ["tool": "click", "args": ["role": "AXButton", "name": "Send"]],
        ]
        for f in forms {
            let input: [String: Any] = ["steps": [f]]
            XCTAssertEqual(normalizedSteps(input).first?.tool, "click")
            if case .allow = approvalDecision(toolName: "mcp__cua-driver__run_steps", input: input, elements: map, appName: nil) {
                XCTFail("Send inside \(f) must ask")
            }
        }
        // steps passed as a JSON string, plus a pure wait step that has no action
        let stringy: [String: Any] = ["steps": #"[{"wait_for":{"name":"Untitled"}},{"type_text":{"text":"Hello"}}]"#]
        XCTAssertEqual(normalizedSteps(stringy).map(\.tool), ["type_text"])
        XCTAssertEqual(approvalDecision(toolName: "mcp__cua-driver__run_steps", input: stringy, elements: map, appName: nil), .allow)
        XCTAssertEqual(recordStep(toolName: "mcp__cua-driver__run_steps", input: stringy, elements: map, appName: "TextEdit"),
                       "Typed “Hello” in TextEdit")
        if case .allow = approvalDecision(toolName: "mcp__cua-driver__run_steps", input: ["steps": [["tool": "drag", "args": [:]]]],
                                          elements: map, appName: nil) { XCTFail("drag in a batch must ask") }
    }

    func testRecordSteps() {
        let map = elementsMap()
        XCTAssertEqual(recordStep(toolName: "mcp__cua-driver__click", input: ["element_token": "s00000003:7"], elements: map, appName: "Mail"),
                       "Clicked “Reply” in Mail")
        XCTAssertEqual(recordStep(toolName: "mcp__cua-driver__type_text", input: ["text": "On my way", "element_token": "s00000003:9"], elements: map, appName: "Mail"),
                       "Typed “On my way” into “To:” in Mail")
        XCTAssertNil(recordStep(toolName: "mcp__cua-driver__get_window_state", input: [:], elements: map, appName: nil))
    }

    func testRecordRendering() {
        var r = AssistRecord(started: Date(timeIntervalSince1970: 0), action: .doIt, request: "Reply saying I'm on my way",
                             typedRequest: "Reply saying I'm on my way", app: "Mail", selectedText: nil,
                             screenshotFile: "shot.png", folder: "/proj")
        r.finished = Date(timeIntervalSince1970: 42)
        r.steps = ["Clicked “Reply” in Mail", "Typed “On my way” in Mail"]
        r.tools = ["click": 1, "type_text": 1]
        r.checks = [("Click “Send” in Mail?", "Allowed")]
        r.result = "Sent the reply."
        r.cost = 0.31
        let md = renderRecord(r)
        for part in ["# Reply saying I'm on my way", "## What you asked", "## What it did", "1. Clicked “Reply” in Mail",
                     "## How it did it", "click ×1", "Click “Send” in Mail? → **Allowed**", "## Outcome", "Sent the reply.",
                     "Done in 42 s", "$0.31", "![The area you picked](<shot.png>)"] {
            XCTAssertTrue(md.contains(part), part)
        }
        XCTAssertTrue(recordFileName(r).hasSuffix(" — Reply saying I'm on my way.md"))
        XCTAssertTrue(indexLine(r, fileName: "a.md").contains("[Reply saying I'm on my way](<a.md>) · Done"))
        var plain = r
        plain.typedRequest = ""
        XCTAssertEqual(plain.title, "Do it in Mail")
    }

    func testQuestionRoundTrip() {
        let dir = NSTemporaryDirectory() + "mc-q-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let answered = expectation(description: "answered")
        var reply: String?
        DispatchQueue.global().async {
            reply = ApprovalBox.question("Which Sam?", choices: ["Sam Lee", "Sam Ortiz"], dir: dir, timeout: 5, poll: 0.02)
            answered.fulfill()
        }
        var req: ApprovalRequest?
        for _ in 0..<200 where req == nil { req = ApprovalBox.pending(dir: dir); Thread.sleep(forTimeInterval: 0.01) }
        XCTAssertEqual(req?.choices, ["Sam Lee", "Sam Ortiz"])
        XCTAssertTrue(req?.isQuestion == true)
        ApprovalBox.answer(req!.id, text: "Sam Ortiz", dir: dir)
        wait(for: [answered], timeout: 5)
        XCTAssertEqual(reply, "Sam Ortiz")
    }
}

final class ModeAndTeamTests: XCTestCase {
    let map: [String: ElementInfo] = [
        "s1:1": ElementInfo(role: "AXButton", label: "Reply", pid: 7, windowId: 9, shotWidth: 0, shotHeight: 0),
        "s1:2": ElementInfo(role: "AXButton", label: "Send", pid: 7, windowId: 9, shotWidth: 0, shotHeight: 0),
        "s1:3": ElementInfo(role: "AXButton", label: "Place order", pid: 7, windowId: 9, shotWidth: 0, shotHeight: 0),
        "s1:4": ElementInfo(role: "AXSecureTextField", label: "", pid: 7, windowId: 9, shotWidth: 0, shotHeight: 0),
    ]
    func decide(_ tool: String, _ input: [String: Any], _ mode: AssistMode) -> ApprovalDecision {
        approvalDecision(toolName: tool, input: input, elements: map, appName: "Mail", mode: mode)
    }
    func isAllow(_ d: ApprovalDecision) -> Bool { d == .allow }
    func isAsk(_ d: ApprovalDecision) -> Bool { if case .ask = d { return true }; return false }
    func isDeny(_ d: ApprovalDecision) -> Bool { if case .deny = d { return true }; return false }

    func testModeTable() {
        let reply: (String, [String: Any]) = ("mcp__cua-driver__click", ["element_token": "s1:1"])
        let send: (String, [String: Any]) = ("mcp__cua-driver__click", ["element_token": "s1:2"])
        let order: (String, [String: Any]) = ("mcp__cua-driver__click", ["element_token": "s1:3"])
        let password: (String, [String: Any]) = ("mcp__cua-driver__type_text", ["element_token": "s1:4", "text": "hunter2"])
        let launch: (String, [String: Any]) = ("mcp__cua-driver__launch_app", ["name": "Mail"])
        let look: (String, [String: Any]) = ("mcp__cua-driver__get_window_state", [:])
        let shell: (String, [String: Any]) = ("Bash", ["command": "ls"])
        let sudo: (String, [String: Any]) = ("Bash", ["command": "sudo rm x"])

        // looking is always free
        for mode in AssistMode.allCases { XCTAssertTrue(isAllow(decide(look.0, look.1, mode)), mode.rawValue) }
        // Ask: every action asks
        for a in [reply, send, launch, shell] { XCTAssertTrue(isAsk(decide(a.0, a.1, .ask)), "\(a.0) in Ask") }
        // Normal: harmless and ordinary actions run, risky ones ask
        XCTAssertTrue(isAllow(decide(reply.0, reply.1, .normal)))
        XCTAssertTrue(isAllow(decide(launch.0, launch.1, .normal)))
        XCTAssertTrue(isAsk(decide(send.0, send.1, .normal)))
        XCTAssertTrue(isAsk(decide(shell.0, shell.1, .normal)))
        // Plan: anything that changes something is refused
        for a in [reply, launch, shell] { XCTAssertTrue(isDeny(decide(a.0, a.1, .plan)), "\(a.0) in Plan") }
        // Auto: runs, except the floor
        for a in [reply, send, launch, shell] { XCTAssertTrue(isAllow(decide(a.0, a.1, .auto)), "\(a.0) in Auto") }
        for a in [order, password, sudo] { XCTAssertTrue(isAsk(decide(a.0, a.1, .auto)), "\(a.0) floor in Auto") }
        // the floor also catches a payment buried in a batch
        XCTAssertTrue(isAsk(decide("mcp__cua-driver__run_steps", ["steps": [["tool": "click", "args": ["element_token": "s1:3"]]]], .auto)))
    }

    func testModeCyclingAndArgs() {
        XCTAssertEqual(AssistMode.ask.next, .normal)
        XCTAssertEqual(AssistMode.auto.next, .ask)
        func args(_ mode: AssistMode, _ action: AssistAction = .doIt) -> [String] {
            assistArguments(action: action, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil, mode: mode, docsDir: "/docs")
        }
        XCTAssertTrue(args(.normal).contains("acceptEdits"))
        XCTAssertTrue(args(.auto).contains("acceptEdits"))
        XCTAssertFalse(args(.ask).contains("acceptEdits"))
        XCTAssertFalse(args(.plan).contains("acceptEdits"))
        XCTAssertFalse(args(.ask)[args(.ask).firstIndex(of: "--allowedTools")! + 1].contains("Edit"))
        XCTAssertTrue(args(.plan).joined(separator: " ").contains("PLAN MODE"))
        let doc = args(.normal, .document)
        XCTAssertTrue(doc.joined(separator: " ").contains("DOCUMENT MODE"))
        XCTAssertTrue(doc.contains("/docs"))
        XCTAssertFalse(args(.normal).joined(separator: " ").contains("DOCUMENT MODE"))
        // no action tool is pre-allowed: they all go through `approve`
        let allowed = args(.auto)[args(.auto).firstIndex(of: "--allowedTools")! + 1]
        for tool in ["click", "type_text", "set_value", "launch_app"] { XCTAssertFalse(allowed.contains("mcp__cua-driver__\(tool),")) }
        let worker = assistArguments(action: .doIt, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil, teamWorker: true)
        XCTAssertTrue(worker[worker.firstIndex(of: "--allowedTools")! + 1].contains("mcp__miniclaude__brain_note"))
        let env = (assistMCPConfig(action: .doIt, miniClaude: "/mc", cuaDriver: nil, approvalDir: "/d", mode: .ask,
                                   worker: "Mini 2", brainDir: "/b", taskId: "2")["mcpServers"] as! [String: [String: Any]])["miniclaude"]!["env"] as! [String: String]
        XCTAssertEqual(env["MINI_CLAUDE_MODE"], "ask")
        XCTAssertEqual(env["MINI_CLAUDE_WORKER"], "Mini 2")
        XCTAssertEqual(env["MINI_CLAUDE_TASK"], "2")
    }

    func testTeamPlanParsing() {
        let reply = """
        Here's the split:
        ```json
        {"tasks":[{"id":1,"title":"Draft intro","instructions":"Write the intro","app":"TextEdit"},
                  {"id":"2","title":"Find sources","instructions":"Search the web","app":null},
                  {"id":"3","title":"Extra","instructions":"x"}],
         "merge":"Put the intro first"}
        ```
        """
        let plan = parseTeamPlan(reply, maxTasks: 2)
        XCTAssertEqual(plan?.tasks.map(\.title), ["Draft intro", "Find sources"])
        XCTAssertEqual(plan?.tasks.first?.id, "1")
        XCTAssertEqual(plan?.tasks.first?.app, "TextEdit")
        XCTAssertNil(plan?.tasks.last?.app)
        XCTAssertEqual(plan?.merge, "Put the intro first")
        XCTAssertNil(parseTeamPlan("I can't split this.", maxTasks: 3))
        XCTAssertNil(parseTeamPlan(#"{"tasks":[],"merge":"x"}"#, maxTasks: 3))
        XCTAssertNil(parseTeamPlan("{not json}", maxTasks: 3))
        XCTAssertTrue(teamWorkerPrompt(task: plan!.tasks[0], worker: "Mini 1", request: "r", others: plan!.tasks).contains("Find sources"))
    }

    func testBrainBoardNotesAndLocks() {
        let dir = NSTemporaryDirectory() + "mc-brain-" + UUID().uuidString
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let plan = TeamPlan(tasks: [TeamTask(id: "1", title: "A", instructions: "a"), TeamTask(id: "2", title: "B", instructions: "b")], merge: "m")
        Brain.create(dir: dir, plan: plan)
        Brain.update(task: "1", dir: dir) { $0.owner = "Mini 1"; $0.status = "done"; $0.result = "did A" }
        Brain.note("TextEdit is open", from: "Mini 2", dir: dir)
        XCTAssertEqual(Brain.board(dir: dir).first?.result, "did A")
        XCTAssertTrue(Brain.notes(dir: dir).contains("**Mini 2:** TextEdit is open"))
        XCTAssertTrue(Brain.summary(dir: dir).contains("[done] A (Mini 1)"))
        // locks: first worker on an app owns it; others are told who has it; release frees it
        XCTAssertNil(Brain.claim(pid: 42, worker: "Mini 1", dir: dir))
        XCTAssertNil(Brain.claim(pid: 42, worker: "Mini 1", dir: dir))
        XCTAssertEqual(Brain.claim(pid: 42, worker: "Mini 2", dir: dir), "Mini 1")
        XCTAssertNil(Brain.claim(pid: 43, worker: "Mini 2", dir: dir))
        Brain.release(worker: "Mini 1", dir: dir)
        XCTAssertNil(Brain.claim(pid: 42, worker: "Mini 2", dir: dir))
        // concurrent notes don't lose writes
        DispatchQueue.concurrentPerform(iterations: 20) { i in Brain.note("n\(i)", from: "Mini \(i % 3)", dir: dir) }
        XCTAssertEqual(Brain.notes(dir: dir).components(separatedBy: "\n").filter { $0.hasPrefix("- ") }.count, 21)
    }

    func testRecordShowsModeTeamAndDocuments() {
        var r = AssistRecord(started: Date(timeIntervalSince1970: 0), action: .document, request: "Essay", typedRequest: "Essay",
                             app: nil, selectedText: nil, screenshotFile: nil, folder: "/p")
        r.mode = .plan
        r.team = [("Mini 1", "Intro", "done", "Wrote it"), ("Mini 2", "Sources", "failed", "No access")]
        r.documents = ["/docs/Essay"]
        let md = renderRecord(r)
        XCTAssertTrue(md.contains("**Mode:** Plan"))
        XCTAssertTrue(md.contains("(Team of 2)"))
        XCTAssertTrue(md.contains("**Mini 2**, Sources (failed): No access"))
        XCTAssertTrue(md.contains("`/docs/Essay`"))
    }
}

final class ModelsFallbackScheduleTests: XCTestCase {
    func testUsageLimitDetection() {
        for msg in ["Claude AI usage limit reached|1795920000", "You've hit your 5-hour limit", "API Error: 429 rate_limit_error",
                    "Your credit balance is too low", "overloaded_error"] {
            XCTAssertTrue(isUsageLimit(msg), msg)
        }
        for msg in ["Claude Code stopped (exit 1).", "Couldn't find the window", "permission denied"] {
            XCTAssertFalse(isUsageLimit(msg), msg)
        }
        let p = fallbackPrompt(original: "Reply to Sam", steps: ["Opened Mail", "Clicked “Reply” in Mail"])
        XCTAssertTrue(p.hasPrefix("Reply to Sam"))
        XCTAssertTrue(p.contains("2. Clicked “Reply” in Mail"))
        XCTAssertTrue(fallbackPrompt(original: "x", steps: []).contains("nothing yet"))
    }

    func testModelAndAdvisorArgs() {
        let args = assistArguments(action: .doIt, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil, model: "haiku")
        XCTAssertEqual(args[args.firstIndex(of: "--model")! + 1], "haiku")
        XCTAssertFalse(assistArguments(action: .ask, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil).contains("--model"))
        let s = pluginsOffSettings(userSettings: Data(#"{"enabledPlugins":{"claude-mem@x":true}}"#.utf8), advisor: "opus")
        XCTAssertEqual(s, #"{"advisorModel":"opus","enabledPlugins":{"claude-mem@x":false}}"#)
        XCTAssertEqual(pluginsOffSettings(userSettings: nil, advisor: "fable"), #"{"advisorModel":"fable"}"#)
        XCTAssertNil(pluginsOffSettings(userSettings: nil))
        XCTAssertEqual((0..<4).map { workerModel($0, picked: ["haiku", "sonnet"]) }, ["haiku", "sonnet", "haiku", "sonnet"])
        XCTAssertNil(workerModel(0, picked: []))
    }

    func testScheduleTiming() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func date(_ s: String) -> Date {
            let f = DateFormatter(); f.calendar = cal; f.timeZone = cal.timeZone; f.dateFormat = "yyyy-MM-dd HH:mm"
            return f.date(from: s)!
        }
        // Friday 2026-11-27 10:00
        let friday = date("2026-11-27 10:00")
        XCTAssertEqual(Schedule.firstRun(hour: 9, minute: 0, repeatRule: .daily, after: friday, calendar: cal), date("2026-11-28 09:00"))
        XCTAssertEqual(Schedule.firstRun(hour: 11, minute: 30, repeatRule: .daily, after: friday, calendar: cal), date("2026-11-27 11:30"))
        XCTAssertEqual(Schedule.firstRun(hour: 9, minute: 0, repeatRule: .weekdays, after: friday, calendar: cal), date("2026-11-30 09:00"),
                       "weekdays skips Saturday and Sunday")
        XCTAssertEqual(Schedule.firstRun(hour: 0, minute: 15, repeatRule: .hourly, after: friday, calendar: cal), date("2026-11-27 10:15"))
        var once = Schedule(request: "r", action: "doIt", mode: "normal", repeatRule: .once, hour: 11, minute: 0, now: friday, calendar: cal)
        XCTAssertFalse(once.isDue(friday))
        XCTAssertTrue(once.isDue(date("2026-11-27 11:00")))
        XCTAssertNil(once.following(ranAt: date("2026-11-27 11:00"), calendar: cal), "a one-time schedule finishes")
        once.paused = true
        XCTAssertFalse(once.isDue(date("2026-11-27 12:00")))
        let daily = Schedule(request: "r", action: "doIt", mode: "normal", repeatRule: .daily, hour: 9, minute: 0, now: friday, calendar: cal)
        // overdue after the Mac slept through several runs: runs once, next run is the following 9:00
        XCTAssertEqual(daily.following(ranAt: date("2026-11-30 14:00"), calendar: cal), date("2026-12-01 09:00"))
        XCTAssertEqual(daily.summary, "every day at 09:00")
        // store round trip
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        ScheduleStore.save([daily, once], url)
        XCTAssertEqual(ScheduleStore.load(url).map(\.id), [daily.id, once.id])
    }

    func testSpokenAndPhoneRequests() {
        XCTAssertEqual(parseSpokenRequest("Do it: reply to Sam saying yes"), ParsedRequest(action: .doIt, mode: nil, team: nil, request: "reply to Sam saying yes"))
        XCTAssertEqual(parseSpokenRequest("do clean up my desktop").action, .doIt)
        XCTAssertEqual(parseSpokenRequest("doc a one page summary").action, .document)
        XCTAssertEqual(parseSpokenRequest("Plan, tidy my downloads"), ParsedRequest(action: .doIt, mode: .plan, team: nil, request: "tidy my downloads"))
        XCTAssertEqual(parseSpokenRequest("team 9 research cameras"), ParsedRequest(action: .doIt, mode: nil, team: 4, request: "research cameras"))
        XCTAssertEqual(parseSpokenRequest("team research cameras").team, 3)
        XCTAssertEqual(parseSpokenRequest("what time is it in Tokyo").action, .ask)
        XCTAssertEqual(parseSpokenRequest("what time is it in Tokyo").request, "what time is it in Tokyo")
        XCTAssertEqual(parseSpokenRequest("explain this error").action, .explain)
        XCTAssertEqual(parseSpokenRequest("  ").request, "")
    }

    func testRecordShowsModelsOriginAndFallback() {
        var r = AssistRecord(started: Date(timeIntervalSince1970: 0), action: .doIt, request: "x", typedRequest: "x",
                             app: nil, selectedText: nil, screenshotFile: nil, folder: "/p")
        r.models = "Haiku, lead/advisor Opus"
        r.origin = "Phone"
        r.fellBack = true
        let md = renderRecord(r)
        XCTAssertTrue(md.contains("**Started from:** Phone"))
        XCTAssertTrue(md.contains("**Models:** Haiku, lead/advisor Opus"))
        XCTAssertTrue(md.contains("local model (qwen3.5:4b) finished"))
    }
}

final class NtfyTests: XCTestCase {
    func testTopicAndMessages() {
        let t = makeNtfyTopic()
        XCTAssertTrue(t.hasPrefix("mini-claude-"))
        XCTAssertEqual(t.count, "mini-claude-".count + 20)
        XCTAssertNotEqual(t, makeNtfyTopic())
        let buttons = ntfyAnswerButtons(topic: t, requestId: "R1", choices: nil)
        XCTAssertEqual(buttons.map { $0["label"] as? String }, ["Allow", "Deny"])
        XCTAssertEqual(buttons.first?["body"] as? String, "R1 allow")
        XCTAssertEqual(buttons.first?["url"] as? String, "https://ntfy.sh/\(t)-reply")
        let choices = ntfyAnswerButtons(topic: t, requestId: "R2", choices: ["Sam Lee", "Sam Ortiz", "Sam Park", "Other"])
        XCTAssertEqual(choices.count, 3, "ntfy allows three buttons")
        XCTAssertEqual(choices[1]["body"] as? String, "R2 Sam Ortiz")
        XCTAssertTrue(ntfyAnswerButtons(topic: t, requestId: "R3", choices: []).isEmpty, "free-text questions get no buttons")
        let m = ntfyMessage(topic: t, title: "Hi", message: String(repeating: "x", count: 2000), actions: buttons)
        XCTAssertEqual((m["message"] as? String)?.count, 1000)
        XCTAssertEqual((m["actions"] as? [[String: Any]])?.count, 2)
    }

    func testReplyParsingAndFinishRule() {
        XCTAssertEqual(parseNtfyReply(#"{"id":"abc","event":"message","message":"R1 allow"}"#),
                       NtfyReply(id: "abc", requestId: "R1", answer: "allow"))
        XCTAssertEqual(parseNtfyReply(#"{"id":"d","event":"message","message":"R2 Sam Ortiz"}"#)?.answer, "Sam Ortiz")
        XCTAssertNil(parseNtfyReply(#"{"id":"k","event":"keepalive"}"#))
        XCTAssertNil(parseNtfyReply(#"{"id":"e","event":"message","message":"noanswer"}"#))
        XCTAssertNil(parseNtfyReply("garbage"))
        XCTAssertTrue(shouldNotifyFinish(origin: "Phone", seconds: 2))
        XCTAssertTrue(shouldNotifyFinish(origin: nil, seconds: 75))
        XCTAssertFalse(shouldNotifyFinish(origin: nil, seconds: 10))
    }
}

final class SkillPopupTests: XCTestCase {
    func testHumanizerLevelAskedOnlyWhenMissing() {
        XCTAssertTrue(needsHumanizerLevel("Use the /humanizer:humanizer skill: fix this paragraph"))
        XCTAssertTrue(needsHumanizerLevel("humanize this"))
        XCTAssertFalse(needsHumanizerLevel("Humanizer MLA on this essay"))
        XCTAssertFalse(needsHumanizerLevel("humanize this (Humanizer Casual)"))
        XCTAssertFalse(needsHumanizerLevel("Humanizer 3"))
        XCTAssertFalse(needsHumanizerLevel("explain this error"))
    }

    func testBubbleMovesEveryTenSecondsButNotUnderThePointer() {
        let t0 = Date()
        XCTAssertFalse(bubbleShouldMove(lastMove: t0, now: t0.addingTimeInterval(9), pointerOnBubble: false))
        XCTAssertTrue(bubbleShouldMove(lastMove: t0, now: t0.addingTimeInterval(10), pointerOnBubble: false))
        XCTAssertFalse(bubbleShouldMove(lastMove: t0, now: t0.addingTimeInterval(30), pointerOnBubble: true))
    }

    func testPluginDirsPassedToClaude() {
        let args = assistArguments(action: .ask, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil, pluginDirs: ["/a", "/b"])
        XCTAssertEqual(args.indices.filter { args[$0] == "--plugin-dir" }.map { args[$0 + 1] }, ["/a", "/b"])
        XCTAssertTrue(args.joined(separator: " ").contains("Skill(anthropic-skills:complete)"))
    }
}

final class WorkspaceTests: XCTestCase {
    func testVMRunsReachCuaDriverOverSSH() {
        let ssh = vmSSHCommand(ip: "192.168.64.5", key: "/k", knownHosts: "/h", remoteDriver: "/d/cua-driver")
        let cfg = assistMCPConfig(action: .doIt, miniClaude: "/mc", cuaDriver: "/local/cua-driver", approvalDir: "/a", cuaCommand: ssh)
        let cua = (cfg["mcpServers"] as! [String: Any])["cua-driver"] as! [String: Any]
        XCTAssertEqual(cua["command"] as? String, "/usr/bin/ssh")
        let args = cua["args"] as! [String]
        XCTAssertEqual(Array(args.suffix(3)), ["lume@192.168.64.5", "/d/cua-driver", "mcp"])
        XCTAssertTrue(args.contains("BatchMode=yes"))  // never hangs on a password prompt
    }

    func testDesktopKeepsLocalCuaDriver() {
        let cfg = assistMCPConfig(action: .doIt, miniClaude: "/mc", cuaDriver: "/local/cua-driver", approvalDir: "/a")
        let cua = (cfg["mcpServers"] as! [String: Any])["cua-driver"] as! [String: Any]
        XCTAssertEqual(cua["command"] as? String, "/local/cua-driver")
        XCTAssertEqual(cua["args"] as? [String], ["mcp"])
    }

    func testWorkspaceRulesReachTheRun() {
        func rules(_ w: Workspace) -> String {
            let a = assistArguments(action: .doIt, prompt: "p", shotDir: "/s", mcpConfig: "/m", settings: nil, workspace: w)
            return a[a.firstIndex(of: "--append-system-prompt")! + 1]
        }
        XCTAssertFalse(rules(.desktop).contains("ANOTHER DESKTOP") || rules(.desktop).contains("VIRTUAL MAC"))
        XCTAssertTrue(rules(.otherDesktop).contains("ANOTHER DESKTOP"))
        XCTAssertFalse(rules(.otherDesktop).contains("cmd+h"))
        XCTAssertTrue(rules(.vm).contains("VIRTUAL MAC"))
    }

    func testSavedHiddenSettingBecomesAnotherDesktop() {
        XCTAssertEqual(Workspace(saved: "hidden"), .otherDesktop)
        XCTAssertEqual(Workspace(saved: "vm"), .vm)
        XCTAssertEqual(Workspace(saved: nil), .desktop)
    }
}
