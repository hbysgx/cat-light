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
    @Published var followAgents = true {
        didSet {
            hasStartedFollowing = followAgents
            preview = nil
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
    @Published var selectedSettingsTab = SettingsTab.lamp
    @Published private(set) var preview: LampStatus?
    @Published private(set) var loginStatus = SMAppService.mainApp.status
    @Published private(set) var loginError = ""

    let ble = BLEManager()
    let monitor = AgentMonitor()
    let lan = LANControl()
    private var subscriptions: Set<AnyCancellable> = []
    private var lastAgentStatus: LampStatus?
    private var hasStartedFollowing = false

    init() {
        monitor.$status.sink { [weak self] status in
            guard let self else { return }
            let previous = lastAgentStatus
            if let status { lastAgentStatus = status }
            guard followAgents, lan.light == nil, ble.startupResetComplete else { return }
            if !hasStartedFollowing {
                guard let status, let previous, status != previous else { return }
                hasStartedFollowing = true
            }
            ble.setLamp(status, redOnF001: redOnF001)
        }.store(in: &subscriptions)
        lan.$light.dropFirst().sink { [weak self] light in
            guard let self else { return }
            if light == nil && followAgents {
                hasStartedFollowing = true
                if monitor.status == nil {
                    ble.turnLampOff()
                    return
                }
            }
            syncLamp(override: light)
        }.store(in: &subscriptions)
        monitor.start()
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
        if light == .off {
            ble.turnLampOff()
        } else {
            let local = followAgents && hasStartedFollowing ? monitor.status : preview
            ble.setLamp(light?.lampStatus ?? local, redOnF001: redOnF001)
        }
    }
}

@main
@MainActor
final class CatLightApp: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var model: LampModel!
    private var statusItem: NSStatusItem!
    private var panel: NSPanel?
    private var settings: NSWindow?
    private var petMenuItem: NSMenuItem!
    private var subscriptions: Set<AnyCancellable> = []

    static func main() {
        let app = NSApplication.shared
        let delegate = CatLightApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
        withExtendedLifetime(delegate) {}
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        model = LampModel()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        petMenuItem = menu.addItem(withTitle: "隐藏桌面宠物", action: #selector(togglePet), keyEquivalent: "")
        petMenuItem.target = self
        menu.addItem(withTitle: "设置…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出状态灯", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu

        Publishers.CombineLatest4(model.monitor.$status, model.lan.$light, model.$followAgents, model.$preview)
            .sink { [weak self] local, remote, automatic, preview in
                let status = remote == nil ? (automatic ? local : preview) : remote?.lampStatus
                self?.updateMenuIcon(status, title: remote?.title)
            }.store(in: &subscriptions)

        model.$showDesktopPet.sink { [weak self] show in
            self?.setPetVisible(show)
        }.store(in: &subscriptions)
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
            panel = window
        }
        panel?.orderFrontRegardless()
    }
}
