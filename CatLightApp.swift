import AppKit
import Combine
import ServiceManagement
import SwiftUI

extension LampStatus {
    var color: Color {
        switch self {
        case .idle: .red
        case .working: .green
        case .waiting: .orange
        }
    }
}

@MainActor
final class LampModel: ObservableObject {
    /// 跟随状态不持久化：启动时若任一 Agent 已配置 Hook 则自动进入跟随
    @Published var followAgents = HookAgent.allCases.contains {
        HookConfiguration().state(of: $0) == .installed
    } {
        didSet {
            hasStartedFollowing = followAgents
            preview = nil
            cancelAutomaticLamp()
            if lan.light != nil { lan.clearLight() } else { syncLamp() }
        }
    }
    @Published var redOnF001 = !UserDefaults.standard.bool(forKey: "swapChannels") {
        didSet {
            UserDefaults.standard.set(!redOnF001, forKey: "swapChannels")
            syncLamp()
        }
    }
    @Published var showDesktopPet = !UserDefaults.standard.bool(forKey: "hideDesktopWidget") {
        didSet { UserDefaults.standard.set(!showDesktopPet, forKey: "hideDesktopWidget") }
    }
    @Published var selectedSettingsTab = UserDefaults.standard.string(forKey: "settingsTab")
        .flatMap(SettingsTab.init(rawValue:)) ?? .lamp {
        didSet { UserDefaults.standard.set(selectedSettingsTab.rawValue, forKey: "settingsTab") }
    }
    @Published private(set) var preview: LampStatus?
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var loginError = ""
    @Published private(set) var lampTimings = Dictionary(uniqueKeysWithValues:
        LampStatus.allCases.map { ($0, LampTiming.load(for: $0)) }
    )

    let ble = BLEManager()
    /// 灯控模块抽象：换硬件时替换为新的 LampModule 实现
    private var lamp: any LampModule { ble }
    let monitor = AgentMonitor()
    let lan = LANControl()
    private var subscriptions: Set<AnyCancellable> = []
    private var lastAgentStatus: LampStatus?
    private var hasStartedFollowing = false
    private var isShuttingDown = false
    private let clock = ContinuousClock()
    private var automaticRun: (status: LampStatus, start: ContinuousClock.Instant)?
    private var timingTask: Task<Void, Never>?

    init() {
        monitor.$status.sink { [weak self] status in
            guard let self, !isShuttingDown else { return }
            let previous = lastAgentStatus
            if let status { lastAgentStatus = status }
            guard followAgents, lan.light == nil, let status else { return }
            if !hasStartedFollowing {
                guard let previous, status != previous else { return }
                hasStartedFollowing = true
            }
            if automaticRun?.status != status { follow(status) }
        }.store(in: &subscriptions)
        lan.$light.dropFirst().sink { [weak self] light in
            guard let self, !isShuttingDown else { return }
            cancelAutomaticLamp()
            if light == nil && followAgents {
                hasStartedFollowing = true
                if monitor.status == nil {
                    lamp.turnLampOff()
                    return
                }
            }
            syncLamp(override: light)
        }.store(in: &subscriptions)
        monitor.start()
    }

    func closeLamp() {
        followAgents = false
        ble.closeLampNow()
    }

    func shutDownLamp() async {
        isShuttingDown = true
        cancelAutomaticLamp()
        await ble.turnLampOffBeforeExit()
    }

    func test(_ status: LampStatus) {
        followAgents = false
        preview = status
        syncLamp()
    }

    func beginManualControl() {
        preview = nil
        if lan.light != nil { lan.clearLight() } else { syncLamp() }
    }

    func setTiming(_ timing: LampTiming, for status: LampStatus) {
        guard lampTimings[status] != timing else { return }
        lampTimings[status] = timing
        timing.save(for: status)
        if automaticRun?.status == status { updateAutomaticLamp() }
    }

    func toggleLogin() {
        loginError = ""
        do {
            if loginStatus == .enabled || loginStatus == .requiresApproval {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {
            loginError = error.localizedDescription
        }
        loginStatus = SMAppService.mainApp.status
    }

    func refreshLogin() { loginStatus = SMAppService.mainApp.status }

    func openBluetoothPrivacySettings() {
        if let pane = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth"),
           NSWorkspace.shared.open(pane) {
            return
        }
        if let settings = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") {
            NSWorkspace.shared.open(settings)
        }
    }

    private func syncLamp() {
        syncLamp(override: lan.light)
    }

    private func syncLamp(override light: LANLight?) {
        guard !isShuttingDown else { return }
        if let light {
            if light == .off {
                lamp.turnLampOff()
            } else {
                lamp.setLamp(light.lampStatus.map(LampCommand.init), redOnFirstChannel: redOnF001)
            }
        } else if followAgents && hasStartedFollowing {
            if let status = monitor.status {
                follow(status)
            } else if automaticRun != nil {
                updateAutomaticLamp()
            } else {
                lamp.setLamp(nil, redOnFirstChannel: redOnF001)
            }
        } else {
            lamp.setLamp(preview.map(LampCommand.init), redOnFirstChannel: redOnF001)
        }
    }

    private func follow(_ status: LampStatus) {
        if automaticRun?.status != status { automaticRun = (status, clock.now) }
        updateAutomaticLamp()
    }

    private func updateAutomaticLamp() {
        timingTask?.cancel()
        timingTask = nil
        guard let run = automaticRun else { return }
        let timing = lampTimings[run.status] ?? .defaults
        let elapsed = run.start.duration(to: clock.now)
        let step = timing.step(after: elapsed)
        var reconnectAt: Duration?
        if step.illuminated {
            lamp.setLamp(step.command ?? LampCommand(status: run.status), redOnFirstChannel: redOnF001)
        } else {
            if !step.keepConnection, let next = step.nextChange,
               timing.step(after: next).illuminated {
                reconnectAt = next - .seconds(3)
            }
            let preparingToLight = reconnectAt.map { elapsed >= $0 } ?? false
            lamp.turnLampOff(keepingConnection: step.keepConnection || preparingToLight)
        }
        if let next = step.nextChange {
            let wake = reconnectAt.flatMap { $0 > elapsed ? $0 : nil } ?? next
            let deadline = run.start.advanced(by: wake)
            timingTask = Task { [weak self, clock] in
                try? await clock.sleep(until: deadline)
                if !Task.isCancelled { self?.updateAutomaticLamp() }
            }
        }
    }

    private func cancelAutomaticLamp() {
        timingTask?.cancel()
        timingTask = nil
        automaticRun = nil
    }
}

@main
@MainActor
final class CatLightApp: NSObject, NSApplicationDelegate, NSMenuDelegate, NSToolbarDelegate {
    private static let githubItem = NSToolbarItem.Identifier("github")
    private var model: LampModel!
    private var statusItem: NSStatusItem!
    private var panel: NSPanel?
    private var settings: NSWindow?
    private var petMenuItem: NSMenuItem!
    private var followMenuItem: NSMenuItem!
    private var isTerminating = false
    private var subscriptions: Set<AnyCancellable> = []

    static func main() {
        migrateLegacyDefaults()
        let app = NSApplication.shared
        let delegate = CatLightApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }

    /// 从旧 Bundle ID（com.example.BLEControl）迁移偏好设置，仅执行一次
    private static func migrateLegacyDefaults() {
        let oldID = "com.example.BLEControl"
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: "migratedLegacyDefaults") == nil,
              let legacy = UserDefaults(suiteName: oldID)?.persistentDomain(forName: oldID) else { return }
        for (key, value) in legacy where defaults.object(forKey: key) == nil {
            defaults.set(value, forKey: key)
        }
        defaults.set(true, forKey: "migratedLegacyDefaults")
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = LampModel()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        petMenuItem = menu.addItem(withTitle: "隐藏桌面宠物", action: #selector(togglePet), keyEquivalent: "")
        petMenuItem.target = self
        menu.addItem(withTitle: "关闭灯", action: #selector(closeLamp), keyEquivalent: "").target = self
        followMenuItem = menu.addItem(withTitle: "自动跟随 Agent", action: #selector(toggleFollowing), keyEquivalent: "")
        followMenuItem.target = self
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出状态灯", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        Publishers.CombineLatest4(model.monitor.$status, model.lan.$light, model.$followAgents, model.$preview)
            .sink { [weak self] local, remote, automatic, preview in
                let status = remote == nil ? (automatic ? local : preview) : remote?.lampStatus
                self?.updateMenuIcon(status, title: remote?.title)
            }.store(in: &subscriptions)

        model.$followAgents.sink { [weak self] follows in
            self?.followMenuItem.state = follows ? .on : .off
        }.store(in: &subscriptions)

        model.$showDesktopPet.sink { [weak self] show in
            self?.setPetVisible(show)
        }.store(in: &subscriptions)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        guard !isTerminating else { return .terminateLater }
        isTerminating = true
        statusItem.menu?.items.forEach { $0.isEnabled = false }
        settings?.orderOut(nil)
        Task {
            await model.shutDownLamp()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc private func closeLamp() {
        guard !isTerminating else { return }
        model.closeLamp()
    }

    @objc private func toggleFollowing() {
        guard !isTerminating else { return }
        model.followAgents.toggle()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return true
    }

    func menuWillOpen(_ menu: NSMenu) {
        petMenuItem.title = model.showDesktopPet ? "隐藏桌面宠物" : "显示桌面宠物"
    }

    private func updateMenuIcon(_ status: LampStatus?, title: String?) {
        guard let button = statusItem.button else { return }
        button.image = NSImage(systemSymbolName: status == nil ? "lightbulb" : "lightbulb.fill", accessibilityDescription: "cat-light")
        button.contentTintColor = status.map { NSColor($0.color) }
        button.toolTip = title ?? status?.title ?? "cat-light"
    }

    @objc private func showSettings() {
        if settings == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 530, height: 570),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered, defer: false
            )
            window.title = "cat-light"
            window.isReleasedWhenClosed = false
            window.minSize = NSSize(width: 490, height: 490)
            let toolbar = NSToolbar(identifier: "cat-light-settings")
            toolbar.delegate = self
            toolbar.displayMode = .iconOnly
            window.toolbar = toolbar
            window.toolbarStyle = .unified
            window.contentView = NSHostingView(rootView: ControlView(
                model: model, ble: model.ble, monitor: model.monitor, lan: model.lan
            ))
            window.center()
            settings = window
        }
        model.monitor.refreshHooks()
        model.refreshLogin()
        NSApplication.shared.activate(ignoringOtherApps: true)
        settings?.makeKeyAndOrderFront(nil)
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.githubItem]
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, Self.githubItem]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier identifier: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
        guard identifier == Self.githubItem else { return nil }
        let item = NSToolbarItem(itemIdentifier: identifier)
        let icon = Bundle.main.url(forResource: "github-mark", withExtension: "svg")
            .flatMap { NSImage(contentsOf: $0) }
        icon?.isTemplate = true
        item.label = "GitHub"
        item.toolTip = "在浏览器中打开 cat-light 的 GitHub 仓库"
        item.image = icon ?? NSImage(systemSymbolName: "link", accessibilityDescription: "GitHub")
        item.target = self
        item.action = #selector(openGitHub)
        return item
    }

    @objc private func openGitHub() {
        guard let url = URL(string: "https://github.com/hbysgx/cat-light") else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func togglePet() {
        model.showDesktopPet.toggle()
    }

    private func setPetVisible(_ visible: Bool) {
        guard visible else {
            panel?.orderOut(nil)
            panel = nil
            return
        }
        if panel == nil {
            let window = NSPanel(
                contentRect: NSRect(x: 0, y: 0, width: CatIllustration.width, height: CatIllustration.height),
                styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
            )
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .floating
            window.collectionBehavior = [.moveToActiveSpace, .managed, .fullScreenAuxiliary, .ignoresCycle]
            window.hidesOnDeactivate = false
            window.becomesKeyOnlyIfNeeded = true
            window.isExcludedFromWindowsMenu = true
            window.contentView = DesktopPetHostingView(rootView: DesktopPet(
                model: model, ble: model.ble, lan: model.lan,
                showSettings: { [weak self] in
                    self?.model.selectedSettingsTab = .lamp
                    self?.showSettings()
                }
            ))
            let pointer = NSEvent.mouseLocation
            let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            if let frame = screen?.visibleFrame {
                window.setFrameTopLeftPoint(NSPoint(x: frame.maxX - CatIllustration.width - 20, y: frame.maxY - 20))
            }
            window.setFrameAutosaveName("Agent Lamp Desktop Pet")
            // Restore the saved position, but never the previous illustration size.
            window.setContentSize(NSSize(width: CatIllustration.width, height: CatIllustration.height))
            panel = window
        }
        panel?.orderFrontRegardless()
    }
}
