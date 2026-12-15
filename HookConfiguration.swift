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
            && files.fileExists(atPath: HookStore.directory(agent).path)
            && (agent != .doubao || (
                files.isExecutableFile(atPath: HookStore.doubaoHelper.path)
                && files.fileExists(atPath: HookStore.doubaoPlugin.appendingPathComponent("plugin.json").path)
                && files.fileExists(atPath: HookStore.doubaoArchive.path)
            )) ? .installed : .partial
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
            let command = agent == .doubao
                ? "\(HookStore.marker) \"$PLUGIN_ROOT/com.doubao/hooks/scripts/agent-lamp-hook\" doubao || :"
                : "\(HookStore.marker) '\(path)' \(agent.rawValue) || :"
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
        if agent == .doubao {
            if install {
                try packageDoubao()
            } else if files.fileExists(atPath: HookStore.doubaoArchive.path) {
                try files.removeItem(at: HookStore.doubaoArchive)
            }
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
        if agent == .doubao {
            try files.createDirectory(at: HookStore.doubaoHelper.deletingLastPathComponent(),
                                      withIntermediateDirectories: true, attributes: attributes)
            // Doubao marks imported plugin files as quarantined. macOS Gatekeeper blocks
            // quarantined, ad-hoc-signed Mach-O binaries with an "unverified app" dialog,
            // but still runs quarantined shell scripts. Ship a launcher that execs the
            // helper cat-light installs outside the plugin folder instead.
            let helper = HookStore.executable.path.replacingOccurrences(of: "'", with: "'\\''")
            let launcher = """
            #!/bin/sh
            exec '\(helper)' "$@"
            """
            try Data(launcher.utf8).write(to: HookStore.doubaoHelper, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: HookStore.doubaoHelper.path)
            let manifest = HookStore.doubaoPlugin.appendingPathComponent("plugin.json")
            if !files.fileExists(atPath: manifest.path) {
                let content: Object = ["name": "cat-light", "version": "1.0.0",
                                       "description": "将豆包 Agent 运行状态同步到本机 cat-light 状态灯。"]
                try JSONSerialization.data(withJSONObject: content, options: [.prettyPrinted, .sortedKeys])
                    .write(to: manifest, options: .atomic)
            }
        }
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

    private func packageDoubao() throws {
        // Archive the contents, not an extra parent directory: plugin.json must be at the ZIP root.
        let temporary = HookStore.root.appendingPathComponent(UUID().uuidString + ".zip")
        defer { try? files.removeItem(at: temporary) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsrc", HookStore.doubaoPlugin.path, temporary.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        if rename(temporary.path, HookStore.doubaoArchive.path) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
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
