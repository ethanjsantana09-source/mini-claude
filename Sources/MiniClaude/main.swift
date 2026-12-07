import Foundation
import MiniClaudeCore

let args = CommandLine.arguments.dropFirst()
switch args.first {
case "hook":
    runHook(stdin: FileHandle.standardInput.readDataToEndOfFile())
case "preview":
    let path = args.dropFirst().first ?? "preview.html"
    try previewHTML().write(toFile: path, atomically: false, encoding: .utf8)
    print("wrote \(path)")
case "sheet":
    let path = args.dropFirst().first ?? "sheet.png"
    FileManager.default.createFile(atPath: path, contents: sheetPNG())
    print("wrote \(path)")
case "mcp":  // approval server for "Do it" runs; started by Claude Code, not by hand
    runMCPServer()
case "do", "ask", "document":
    // mini-claude do [--mode ask|normal|plan|auto] [--team 2-4] [--model haiku,sonnet] [--advisor opus] [--local] "…"
    var rest = Array(args.dropFirst())
    var info: [String: String] = ["action": ["do": "doIt", "ask": "ask", "document": "document"][args.first!]!]
    while let flag = rest.first, flag.hasPrefix("--") {
        if flag == "--local" { info["local"] = "1"; rest.removeFirst(); continue }  // run on the fallback model
        guard rest.count >= 2 else { break }
        info[String(flag.dropFirst(2))] = rest[1]   // --mode, --team, --model haiku,sonnet, --advisor opus
        rest.removeFirst(2)
    }
    info["request"] = rest.joined(separator: " ")
    DistributedNotificationCenter.default().postNotificationName(
        .init("com.miniclaude.assist.do"), object: nil, userInfo: info, deliverImmediately: true)
case "demo":  // watch the runner walk to an app's window: mini-claude demo TextEdit
    DistributedNotificationCenter.default().postNotificationName(
        .init("com.miniclaude.demo"), object: nil, userInfo: ["app": args.dropFirst().joined(separator: " ")], deliverImmediately: true)
case "assist":  // open assist mode in the running widget
    DistributedNotificationCenter.default().postNotificationName(.init("com.miniclaude.assist"), object: nil, userInfo: nil, deliverImmediately: true)
case "jump":  // jump to a session by id, same as double-clicking its mini
    if let id = args.dropFirst().first, let s = loadSessions().first(where: { $0.id == id })?.state { jump(to: s) }
default:
    runWidget()
}
