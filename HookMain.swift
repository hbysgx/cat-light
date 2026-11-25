import Foundation
import CryptoKit

@main
struct HookMain {
    private struct Event: Decodable {
        let session_id: String
        let hook_event_name: String
        let tool_name: String?
        let tool_use_id: String?
        let agent_id: String?
    }

    static func main() {
        let environment = ProcessInfo.processInfo.environment
        guard environment["ORCA_PANE_KEY"]?.isEmpty != false,
              let name = CommandLine.arguments.dropFirst().first,
              let agent = HookAgent(rawValue: name),
              let event = try? JSONDecoder().decode(
                Event.self, from: FileHandle.standardInput.readDataToEndOfFile()
              ), !event.session_id.isEmpty, event.agent_id == nil else { return }

        let directory = HookStore.directory(agent)
        let lock = open(directory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR, 0o600)
        guard lock >= 0 else { return }
        defer { close(lock) }
        guard flock(lock, LOCK_EX) == 0 else { return }

        let identifier = SHA256.hash(data: Data(event.session_id.utf8))
            .map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent(identifier + ".json")
        if ["Stop", "StopFailure", "Interrupt", "SessionEnd"].contains(event.hook_event_name) {
            try? FileManager.default.removeItem(at: file)
            return
        }

        let previous = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(HookSession.self, from: $0) }
        var session = previous ?? HookSession()
        let tool = event.tool_name ?? ""
        let inputTools = ["AskUserQuestion", "request_user_input", "request_user_input_async"]
        switch event.hook_event_name {
        case "UserPromptSubmit":
            session = HookSession()
        case "PermissionRequest":
            session.waitingOn.insert(tool)
        case "PreToolUse":
            if inputTools.contains(tool) {
                session.waitingOn.insert(event.tool_use_id ?? tool)
            }
        case "PostToolUse", "PostToolUseFailure":
            session.waitingOn.remove(tool)
            if let id = event.tool_use_id { session.waitingOn.remove(id) }
        default:
            return
        }
        if let data = try? JSONEncoder().encode(session) {
            try? data.write(to: file, options: .atomic)
        }
    }
}
