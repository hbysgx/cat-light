import Foundation
import Combine

@MainActor
final class AgentMonitor: ObservableObject {
    @Published private(set) var status: LampStatus?
    @Published private(set) var orcaAvailable = false
    @Published private(set) var hooks: [HookAgent: HookConfiguration.State] = [:]
    @Published var hookMessage = ""

    private let configuration = HookConfiguration()
    private var orcaStatus: LampStatus?
    private var orcaFailures = 0
    private var polling: Task<Void, Never>?

    func start() {
        refreshHooks()
        polling = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                updateStatus()
                let next = await Task.detached(priority: .utility) { Self.readOrca() }.value
                if let next {
                    orcaFailures = 0
                    orcaStatus = next
                    if !orcaAvailable { orcaAvailable = true }
                } else {
                    orcaFailures += 1
                    if orcaFailures >= 3 {
                        orcaStatus = nil
                        if orcaAvailable { orcaAvailable = false }
                    }
                }
                updateStatus()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func refreshHooks() {
        hooks = Dictionary(uniqueKeysWithValues: HookAgent.allCases.map { ($0, configuration.state(of: $0)) })
        updateStatus()
    }

    func changeHooks(_ install: Bool, for agents: [HookAgent]) {
        var messages: [String] = []
        for agent in agents {
            do {
                try configuration.setInstalled(install, for: agent)
                if agent == .doubao {
                    messages.append(install
                        ? "豆包插件已生成：\(HookStore.doubaoArchive.path)\n请在豆包个人插件中导入并启用。"
                        : "豆包本地 Hook 已删除；请在豆包中停用或删除已导入的插件。")
                } else {
                    messages.append("\(agent.title) \(install ? "已配置" : "已删除")")
                }
            } catch {
                messages.append("\(agent.title) · \(error.localizedDescription)")
            }
        }
        refreshHooks()
        hookMessage = messages.joined(separator: "\n")
    }

    private func updateStatus() {
        let installed = Set(hooks.keys.filter { hooks[$0] == .installed || hooks[$0] == .partial })
        let standalone = installed.isEmpty ? nil : HookStore.status(for: installed)
        let next = [orcaStatus, standalone].compactMap { $0 }.max()
        if status != next { status = next }
    }

    private struct OrcaResponse: Decodable {
        struct Result: Decodable {
            struct Agent: Decodable { let state: String }
            let agents: [Agent]
        }
        let ok: Bool
        let result: Result?
    }

    nonisolated private static func readOrca() -> LampStatus? {
        let paths = ["/Applications/Orca.app/Contents/Resources/bin/orca", "/usr/local/bin/orca", "/opt/homebrew/bin/orca"]
        guard let path = paths.first(where: FileManager.default.isExecutableFile(atPath:)) else { return nil }
        let output = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["agent", "list", "--environment", "local", "--json"]
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let timeout = DispatchWorkItem {
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 3, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        guard process.terminationStatus == 0, let response = try? JSONDecoder().decode(OrcaResponse.self, from: data),
              response.ok, let agents = response.result?.agents else { return nil }
        return agents.compactMap { agent -> LampStatus? in
            switch agent.state {
            case "waiting", "blocked": .waiting
            case "working": .working
            default: nil
            }
        }.max() ?? .idle
    }
}
