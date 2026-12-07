import Foundation
import MiniClaudeCore

// The virtual Mac (a Lume VM): Mini Claude's own screen, mouse and keyboard. Set up once with vm-setup.sh;
// runs reach cua-driver inside it over SSH with a key in ~/.claude/mini-claude.

var currentWorkspace: Workspace {
    get { Workspace(saved: UserDefaults.standard.string(forKey: "workspace")) }
    set { UserDefaults.standard.set(newValue.rawValue, forKey: "workspace") }
}

enum VM {
    static let name = "mini-claude-vm"
    static let dir = FileManager.default.homeDirectoryForCurrentUser.path + "/.claude/mini-claude"
    static var key: String { dir + "/vm_key" }
    static var knownHosts: String { dir + "/vm_known_hosts" }
    static let remoteDriver = "/Applications/CuaDriver.app/Contents/MacOS/cua-driver"   // vm-setup.sh copies the app there
    static var lume: String? {
        let path = FileManager.default.homeDirectoryForCurrentUser.path + "/.local/bin/lume"
        return FileManager.default.isExecutableFile(atPath: path) ? path : nil
    }
    static var isSetUp: Bool { lume != nil && FileManager.default.fileExists(atPath: key) }

    /// Status ("running", "stopped", …) and IP from `lume get`. Blocking, under a second.
    static func info() -> (status: String, ip: String?)? {
        guard let out = run(["get", name, "--format", "json"]),
              let json = try? JSONSerialization.jsonObject(with: Data(out.utf8)) else { return nil }
        let vm = (json as? [[String: Any]])?.first ?? json as? [String: Any]
        guard let vm else { return nil }
        let ip = (vm["ipAddress"] ?? vm["ip"] ?? vm["ip_address"]) as? String
        return ((vm["status"] as? String ?? "unknown").lowercased(), ip?.isEmpty == false ? ip : nil)
    }

    static func start() { _ = run(["run", name, "--display", "none", "--detach"], wait: false) }
    static func stop() { _ = run(["stop", name], wait: false) }
    static func show() { _ = run(["attach", name], wait: false) }

    /// The cua-driver command for a run, or why the virtual Mac can't be used right now.
    static func cuaCommand() -> Result<[String], LaunchError> {
        guard isSetUp else {
            return .failure(LaunchError("The virtual Mac isn't set up yet. Run vm-setup.sh in the mini-claude folder, or switch \"Where Mini Claude works\" back to your desktop."))
        }
        guard let i = info(), i.status == "running", let ip = i.ip else {
            // shortcut: fails this run while it boots; queue the run instead if the wait bothers anyone
            start()
            return .failure(LaunchError("Starting the virtual Mac (about a minute). Ask again once it's up."))
        }
        return .success(vmSSHCommand(ip: ip, key: key, knownHosts: knownHosts, remoteDriver: remoteDriver))
    }

    @discardableResult
    private static func run(_ args: [String], wait: Bool = true) -> String? {
        guard let lume else { return nil }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: lume)
        p.arguments = args
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        guard wait else { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }
}
