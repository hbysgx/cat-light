import Foundation

struct HookConfiguration {
    enum State: Equatable {
        case absent, partial, installed, unreadable
    }

    enum ConfigError: LocalizedError {
        case invalid(URL), missingHelper

        var errorDescription: String? {
            switch self {
            case let .invalid(url): "无法读取 Hook 配置：\(url.path)"
            case .missingHelper: "应用包中缺少 Hook 程序，请重新构建。"
            }
        }
    }

    private typealias Object = [String: Any]
    private let files = FileManager.default

    func state(of agent: HookAgent) -> State {
        guard let (_, hooks) = try? read(agent) else { return .unreadable }
        let installedEvents = hooks.filter { $0.value.contains { group in
            commands(in: group).contains(where: isOurs)
        }}.keys
        if installedEvents.isEmpty { return .absent }
        return agent.events.allSatisfy(installedEvents.contains)
            && files.isExecutableFile(atPath: HookStore.executable.path)
            && files.fileExists(atPath: HookStore.directory(agent).path) ? .installed : .partial
    }

    func setInstalled(_ install: Bool, for agent: HookAgent) throws {
        var (config, hooks) = try read(agent)
        let previous = try JSONSerialization.data(withJSONObject: hooks, options: .sortedKeys)
        for key in Array(hooks.keys) {
            hooks[key] = hooks[key]?.compactMap { group in
                let existing = commands(in: group)
                let remaining = existing.filter { !isOurs($0) }
                guard remaining.count != existing.count else { return group }
                guard !remaining.isEmpty else { return nil }
                var group = group
                group["hooks"] = remaining
                return group
            }
            if hooks[key]?.isEmpty == true { hooks.removeValue(forKey: key) }
        }

        if install {
            try prepareHelper(for: agent)
            let path = HookStore.executable.path.replacingOccurrences(of: "'", with: "'\\''")
            let command = "\(HookStore.marker) '\(path)' \(agent.rawValue) || :"
            for event in agent.events {
                hooks[event, default: []].append(["hooks": [["type": "command", "command": command, "timeout": 3]]])
            }
        }

        let updated = try JSONSerialization.data(withJSONObject: hooks, options: .sortedKeys)
        if previous != updated {
            config["hooks"] = hooks.isEmpty ? nil : hooks
            let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            try data.write(to: agent.config, options: .atomic)
        }
        if !install, files.fileExists(atPath: HookStore.directory(agent).path) {
            try files.removeItem(at: HookStore.directory(agent))
        }
    }

    private func prepareHelper(for agent: HookAgent) throws {
        guard let source = Bundle.main.url(forResource: "agent-lamp-hook", withExtension: nil),
              files.isExecutableFile(atPath: source.path) else { throw ConfigError.missingHelper }
        let attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try files.createDirectory(at: HookStore.directory(agent), withIntermediateDirectories: true, attributes: attributes)
        try files.createDirectory(at: agent.config.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: attributes)
        let data = try Data(contentsOf: source)
        if (try? Data(contentsOf: HookStore.executable)) != data {
            let temporary = HookStore.root.appendingPathComponent(UUID().uuidString)
            defer { try? files.removeItem(at: temporary) }
            try data.write(to: temporary)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: temporary.path)
            if rename(temporary.path, HookStore.executable.path) != 0 {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
    }

    private func read(_ agent: HookAgent) throws -> (Object, [String: [Object]]) {
        let url = agent.config
        guard files.fileExists(atPath: url.path) else { return ([:], [:]) }
        guard let config = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? Object else {
            throw ConfigError.invalid(url)
        }
        guard let raw = config["hooks"] else { return (config, [:]) }
        guard let hooks = raw as? [String: [Object]] else { throw ConfigError.invalid(url) }
        return (config, hooks)
    }

    private func commands(in group: Object) -> [Object] { group["hooks"] as? [Object] ?? [] }

    private func isOurs(_ command: Object) -> Bool {
        (command["command"] as? String)?.hasPrefix(HookStore.marker + " ") == true
    }
}
