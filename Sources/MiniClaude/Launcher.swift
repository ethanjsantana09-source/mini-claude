import AppKit
import MiniClaudeCore

// Starts one isolated `claude -p` run and turns its stream into events on the main thread.
// Used by single assist requests, the Team planner, each Team worker and the Team merge.

struct LaunchSpec {
    var action: AssistAction
    var mode: AssistMode
    var prompt: String
    var folder: String          // working folder ("Do it" may edit here)
    var runDir: String          // approvals + elements.json + mcp.json for this run
    var shotDir: String
    var memoryDir: String?
    var docsDir: String?
    var worker: String?         // Team: "Mini 2"
    var brainDir: String?
    var taskId: String?
    var model: String?          // nil = Claude Code's default
    var advisor: String?        // nil = the user's own advisorModel setting
    var local = false           // running on the Ollama fallback model
    var workspace = currentWorkspace
}

enum RunEvent {
    case progress(String)
    case step(String)
    case tool(String)
    case command(String)
    case targets([ActionTarget], [Int: CGSize])
    case finished(text: String?, isError: Bool, cost: Double?, errText: String, status: Int32)
    case fellBack(Process)      // Claude ran out; the task continues on the local model in this new process
}

var localFallbackEnabled: Bool { UserDefaults.standard.object(forKey: "localFallback") as? Bool ?? true }

/// Is Ollama running with the fallback model? (blocking; call off the main thread)
func localModelReady() -> Bool {
    guard let url = URL(string: ollamaURL + "/api/tags") else { return false }
    var ok = false
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: url) { data, _, _ in
        ok = data.map { String(decoding: $0, as: UTF8.self).contains("\"\(fallbackModel)") } ?? false
        done.signal()
    }.resume()
    _ = done.wait(timeout: .now() + 3)
    return ok
}

struct LaunchError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

private let home = FileManager.default.homeDirectoryForCurrentUser.path

func findClaude() -> URL? {
    ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
}

/// Plugins that ship inside the app (humanizer, ai-checker, complete): Resources/Plugins/<name>.
func bundledPluginDirs() -> [String] {
    guard let root = Bundle.main.resourcePath.map({ $0 + "/Plugins" }) else { return [] }
    return ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).sorted()
        .map { root + "/" + $0 }.filter { FileManager.default.fileExists(atPath: $0 + "/.claude-plugin/plugin.json") }
}

func findCuaDriver() -> String? {
    ["\(home)/.local/bin/cua-driver", "/opt/homebrew/bin/cua-driver", "/usr/local/bin/cua-driver"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
}

/// Returns the running process, or an error message.
func launchClaude(_ spec: LaunchSpec, events: @escaping (RunEvent) -> Void) -> Result<Process, LaunchError> {
    guard let claude = findClaude() else {
        return .failure(LaunchError("Couldn't find the `claude` command. Install Claude Code, or link it to ~/.local/bin/claude."))
    }
    let fm = FileManager.default
    try? fm.createDirectory(atPath: spec.runDir, withIntermediateDirectories: true)
    if let docs = spec.docsDir { try? fm.createDirectory(atPath: docs, withIntermediateDirectories: true) }
    var cuaCommand: [String]?
    if spec.action.canEdit, spec.workspace == .vm {
        switch VM.cuaCommand() {
        case .success(let c): cuaCommand = c
        case .failure(let e): return .failure(e)
        }
    }
    let mcpPath = spec.runDir + "/mcp.json"
    let mcp = assistMCPConfig(action: spec.action, miniClaude: Bundle.main.executablePath ?? "\(home)/.local/bin/mini-claude",
                              cuaDriver: findCuaDriver(), approvalDir: spec.runDir, mode: spec.mode,
                              worker: spec.worker, brainDir: spec.brainDir, taskId: spec.taskId,
                              cuaCommand: cuaCommand)
    try? JSONSerialization.data(withJSONObject: mcp).write(to: URL(fileURLWithPath: mcpPath))
    let settings = pluginsOffSettings(userSettings: try? Data(contentsOf: URL(fileURLWithPath: "\(home)/.claude/settings.json")),
                                      advisor: spec.local ? fallbackModel : spec.advisor)

    let p = Process()
    p.executableURL = claude
    p.arguments = assistArguments(action: spec.action, prompt: spec.prompt, shotDir: spec.shotDir, mcpConfig: mcpPath,
                                  settings: settings, memoryDir: spec.memoryDir, mode: spec.mode, docsDir: spec.docsDir,
                                  teamWorker: spec.worker != nil, model: spec.local ? fallbackModel : spec.model,
                                  pluginDirs: bundledPluginDirs(), workspace: spec.workspace)
    p.currentDirectoryURL = URL(fileURLWithPath: spec.folder)
    var env = ProcessInfo.processInfo.environment
    env["PATH"] = "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
    env["MCP_TOOL_TIMEOUT"] = "900000"  // approvals wait for you; don't let Claude Code give up on them
    if spec.local {
        // Ollama speaks the Anthropic Messages API, so Claude Code itself runs on the local model
        env["ANTHROPIC_BASE_URL"] = ollamaURL
        env["ANTHROPIC_AUTH_TOKEN"] = "ollama"
        env["ANTHROPIC_API_KEY"] = ""
    }
    p.environment = env
    let out = Pipe(), err = Pipe()
    p.standardOutput = out
    p.standardError = err
    p.standardInput = FileHandle.nullDevice
    do { try p.run() } catch { return .failure(LaunchError("Couldn't start Claude Code: \(error.localizedDescription)")) }

    let canAct = spec.action.canEdit
    DispatchQueue.global().async {
        var stderrData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async { stderrData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        var buffer = Data()
        var result: (String, Bool, Double?)?
        var elements: [String: ElementInfo] = [:]   // cua-driver element tokens → role/label/window
        var pending: [String: (name: String, input: [String: Any])] = [:]
        var steps: [String] = []   // handed to the local model if Claude runs out
        // this run's raw output, kept locally for troubleshooting (overwritten by the next run in this folder)
        let logPath = spec.runDir + "/run.jsonl"
        fm.createFile(atPath: logPath, contents: nil)
        let log = FileHandle(forWritingAtPath: logPath)
        defer { try? log?.close() }
        let handle = out.fileHandleForReading
        func send(_ e: RunEvent) { DispatchQueue.main.async { events(e) } }

        while case let chunk = handle.availableData, !chunk.isEmpty {
            buffer.append(chunk)
            while let nl = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                log?.write(Data((line + "\n").utf8))
                for event in parseStreamEvents(line) {
                    switch event {
                    case .text(let text):
                        if let line = progressLine(text) { send(.progress(line)) }
                    case .toolUse(let id, let name, _):
                        let input = event.input
                        pending[id] = (name, input)
                        let app = (input["pid"] as? Int).flatMap { NSRunningApplication(processIdentifier: pid_t($0))?.localizedName }
                        let step = recordStep(toolName: name, input: input, elements: elements, appName: app)
                        send(.progress(step ?? describeTool(name, input: input)))
                        send(.tool(name == "Skill" ? "Skill(\((input["skill"] as? String) ?? "?"))" : name.components(separatedBy: "__").last ?? name))
                        if let step { send(.step(step)); steps.append(step) }
                        if name == "Bash", let cmd = input["command"] as? String { send(.command(cmd)) }
                        if canAct {
                            let targets = actionTargets(toolName: name, input: input, elements: elements)
                            if !targets.isEmpty {
                                let shots = Dictionary(elements.values.map { ($0.windowId, CGSize(width: $0.shotWidth, height: $0.shotHeight)) },
                                                       uniquingKeysWith: { a, _ in a })
                                send(.targets(targets, shots))
                            }
                        }
                    case .toolResult(let id, let text):
                        guard let tool = pending.removeValue(forKey: id) else { break }
                        if tool.name.hasSuffix("__get_window_state") {
                            elements.merge(MiniClaudeCore.elements(fromWindowState: text, input: tool.input)) { _, new in new }
                            // the approval server reads this to check what a click would press
                            try? JSONEncoder().encode(elements).write(to: URL(fileURLWithPath: spec.runDir + "/elements.json"), options: .atomic)
                        }
                    case .result(let text, let isError, let cost):
                        result = (text, isError, cost)
                    }
                }
            }
        }
        group.wait()
        p.waitUntilExit()
        let errText = String(decoding: stderrData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        let isError = result?.1 ?? true
        // Claude ran out: continue the same task on the local model, if it's available
        if isError, !spec.local, p.terminationReason == .exit, localFallbackEnabled,
           isUsageLimit((result?.0 ?? "") + "\n" + errText) {
            guard localModelReady() else {
                send(.finished(text: nil, isError: true, cost: result?.2,
                               errText: "Claude hit its usage limit, and the local fallback (\(fallbackBaseModel) in Ollama) isn't available. Start Ollama, or run install.sh to set up the model.",
                               status: p.terminationStatus))
                return
            }
            var local = spec
            local.local = true
            local.prompt = fallbackPrompt(original: spec.prompt, steps: steps)
            DispatchQueue.main.async {
                switch launchClaude(local, events: events) {
                case .success(let next): events(.fellBack(next))
                case .failure(let e): events(.finished(text: nil, isError: true, cost: nil, errText: e.message, status: 1))
                }
            }
            return
        }
        send(.finished(text: result?.0, isError: isError, cost: result?.2, errText: errText, status: p.terminationStatus))
    }
    return .success(p)
}
