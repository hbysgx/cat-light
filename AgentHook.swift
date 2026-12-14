import Foundation

enum LampStatus: String, Codable, Comparable, CaseIterable {
    case idle, working, waiting

    private var priority: Int {
        switch self {
        case .idle: 0
        case .working: 1
        case .waiting: 2
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.priority < rhs.priority }

    var title: String {
        switch self {
        case .idle: "空闲"
        case .working: "执行中"
        case .waiting: "等待交互"
        }
    }
}

enum HookAgent: String, CaseIterable, Identifiable {
    case codex, claude, traeCN, doubao

    var id: String { rawValue }
    var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case .traeCN: "Trae CN"
        case .doubao: "豆包"
        }
    }

    var config: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .codex:
            let directory = ProcessInfo.processInfo.environment["CODEX_HOME"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? home.appendingPathComponent(".codex", isDirectory: true)
            return directory.appendingPathComponent("hooks.json")
        case .claude:
            let directory = ProcessInfo.processInfo.environment["CLAUDE_CONFIG_DIR"]
                .map { URL(fileURLWithPath: $0, isDirectory: true) }
                ?? home.appendingPathComponent(".claude", isDirectory: true)
            return directory.appendingPathComponent("settings.json")
        case .doubao:
            return HookStore.doubaoPlugin.appendingPathComponent("com.doubao/hooks/hooks.json")
        case .traeCN:
            return home.appendingPathComponent(".trae-cn", isDirectory: true)
                .appendingPathComponent("hooks.json")
        }
    }

    var events: [String] {
        let common = ["UserPromptSubmit", "PreToolUse", "PermissionRequest", "PostToolUse", "Stop", "SessionEnd"]
        switch self {
        case .codex: return common + ["Interrupt"]
        case .claude: return common + ["PostToolUseFailure", "StopFailure"]
        case .doubao: return ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Stop"]
        case .traeCN: return ["UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop"]
        }
    }
}

struct HookSession: Codable {
    var waitingOn: Set<String> = []
    var status: LampStatus { waitingOn.isEmpty ? .working : .waiting }
}

enum HookStore {
    static let root = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/Agent Lamp", isDirectory: true)
    static let executable = root.appendingPathComponent("agent-lamp-hook")
    static let doubaoPlugin = root.appendingPathComponent("doubao-plugin", isDirectory: true)
    static let doubaoArchive = root.appendingPathComponent("cat-light-doubao.zip")
    static let doubaoHelper = doubaoPlugin.appendingPathComponent("com.doubao/hooks/scripts/agent-lamp-hook")
    static let marker = ": agent-lamp-hook-v1;"
    static let expiry: TimeInterval = 8 * 3600

    static func directory(_ agent: HookAgent) -> URL {
        root.appendingPathComponent(agent.rawValue, isDirectory: true)
    }

    static func status(for agents: Set<HookAgent>) -> LampStatus {
        agents.reduce(.idle) { status, agent in
            let files = (try? FileManager.default.contentsOfDirectory(
                at: directory(agent), includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles]
            )) ?? []
            let sessions = files.compactMap { file -> LampStatus? in
                guard file.pathExtension == "json",
                      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      Date().timeIntervalSince(modified) <= expiry,
                      let data = try? Data(contentsOf: file) else { return nil }
                return (try? JSONDecoder().decode(HookSession.self, from: data))?.status
            }
            return max(status, sessions.max() ?? .idle)
        }
    }
}
