import AppKit
import SwiftUI

enum SettingsTab: String {
    case lamp, hooks, lan, manual
}

struct LampDot: View {
    let status: LampStatus?
    var size: CGFloat = 10

    var body: some View {
        Circle()
            .fill(status?.color ?? .gray)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SelectablePrompt: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false

        let editor = PromptTextView(frame: scroll.contentView.bounds)
        editor.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
        editor.isEditable = false
        editor.isSelectable = true
        editor.isRichText = false
        editor.drawsBackground = false
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.autoresizingMask = [.width]
        editor.textContainer?.widthTracksTextView = true
        editor.textContainerInset = NSSize(width: 8, height: 8)
        editor.setAccessibilityLabel("发给 Agent 的提示词")
        scroll.documentView = editor
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let editor = scroll.documentView as? NSTextView, editor.string != text else { return }
        editor.string = text
    }
}

private final class PromptTextView: NSTextView {
    override func copy(_ sender: Any?) {
        _ = copySelection(to: .general)
    }

    @discardableResult
    func copySelection(to pasteboard: NSPasteboard) -> Bool {
        let selection = selectedRange()
        guard selection.length > 0 else { return false }
        let selectedText = (string as NSString).substring(with: selection)
        pasteboard.clearContents()
        return pasteboard.setString(selectedText, forType: .string)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if window?.firstResponder === self, modifiers == .command {
            switch event.charactersIgnoringModifiers {
            case "c": copy(nil); return true
            case "a": selectAll(nil); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

struct ControlView: View {
    @ObservedObject var model: LampModel
    @ObservedObject var ble: BLEManager
    @ObservedObject var monitor: AgentMonitor
    @ObservedObject var lan: LANControl
    @AppStorage("lanPreferredAddress") private var lanAddress = ""
    @State private var lanPortEntry = ""
    @State private var copiedPrompt = false

    private var promptAddress: String? {
        lan.addresses.contains(lanAddress) ? lanAddress : lan.addresses.first
    }

    var body: some View {
        TabView(selection: $model.selectedSettingsTab) {
            lamp
                .tabItem { Label("状态灯", systemImage: "lightbulb") }
                .tag(SettingsTab.lamp)
            hooks
                .tabItem { Label("Agent Hooks", systemImage: "point.3.connected.trianglepath.dotted") }
                .tag(SettingsTab.hooks)
            lanSettings
                .tabItem { Label("局域网控制", systemImage: "network") }
                .tag(SettingsTab.lan)
            manual
                .tabItem { Label("手动调试", systemImage: "slider.horizontal.3") }
                .tag(SettingsTab.manual)
        }
        .padding(12)
    }

    private var manual: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if model.followAgents {
                    HStack {
                        Text("自动跟随已开启")
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("暂停自动跟随") { model.followAgents = false }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(12)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                }
                ContentView(ble: ble, manualEnabled: !model.followAgents, onManualWrite: model.beginManualControl)
            }
            .padding(12)
        }
    }

    private var lamp: some View {
        Form {
            Section("状态") {
                let local = model.followAgents ? monitor.status : model.preview
                let currentStatus = lan.light == nil ? local : lan.light?.lampStatus
                HStack {
                    LampDot(status: currentStatus)
                    Text(lan.light?.title ?? currentStatus?.title ?? (model.followAgents ? "等待状态来源" : "手动控制"))
                    if lan.light != nil {
                        Text("局域网直控")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("自动跟随 Agent", isOn: $model.followAgents)
                }
                HStack(spacing: 18) {
                    ForEach(LampStatus.allCases, id: \.self) { status in
                        statusButton(status, isCurrent: status == currentStatus)
                    }
                    Spacer()
                    Text("试灯会暂停自动跟随")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack(spacing: 18) {
                    ForEach([PetAppearance.disconnected, .connected], id: \.self) { appearance in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(appearance.palette.shade)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(appearance == .disconnected ? "未连接" : "已连接 · 灯未亮")
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Section("亮灯策略") {
                ForEach(LampStatus.allCases, id: \.self) { status in
                    DisclosureGroup {
                        stageSettings(for: status)
                    } label: {
                        HStack {
                            LampDot(status: status, size: 8)
                            Text(status.title)
                        }
                    }
                }
                Text("闪烁先灭指定秒数，再亮 1 秒；交替闪烁每 1 秒切换绿灯和红灯，间隔 1 秒闪烁按绿、灭、红、灭循环。时长填 0 会跳过阶段，所有阶段结束后熄灯。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("蓝牙设备") {
                Toggle("按需连接蓝牙", isOn: $ble.autoConnect)
                LabeledContent("设备名称关键字") {
                    TextField("设备名称关键字", text: $ble.deviceNameKeyword, prompt: Text("例如 MX-01P"))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 180)
                }
                HStack {
                    Text("蓝牙权限")
                    Spacer()
                    Text(ble.authorizationDescription)
                        .foregroundStyle(.secondary)
                    Button("蓝牙权限设置…") { model.openBluetoothPrivacySettings() }
                        .help("在系统设置的「隐私与安全性 → 蓝牙」中允许 cat-light")
                }
                HStack {
                    Text(ble.statusMessage)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if ble.connectedPeripheralID != nil {
                        Button("断开") { ble.disconnect() }
                    }
                    Button(ble.isScanning ? "停止扫描" : "扫描设备") { ble.toggleScan() }
                        .disabled(!ble.bluetoothReady)
                }
                if !ble.devices.isEmpty {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(ble.devices) { device in
                                HStack {
                                    Text(device.name)
                                    Spacer()
                                    Text("\(device.rssi) dBm")
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                    Button(device.id == ble.connectedPeripheralID ? "已选择" : "连接") {
                                        ble.connect(device)
                                    }
                                    .disabled(device.id == ble.connectedPeripheralID || !ble.bluetoothReady)
                                }
                                .padding(.trailing, 12)
                                .frame(height: 34)
                            }
                        }
                    }
                    .frame(height: CGFloat(min(ble.devices.count, 5)) * 34)
                }
            }

            Section("常驻") {
                Toggle("显示桌面宠物", isOn: $model.showDesktopPet)
                HStack {
                    Text("登录时启动")
                    Spacer()
                    Button(model.loginStatus == .enabled || model.loginStatus == .requiresApproval ? "停用" : "启用") {
                        model.toggleLogin()
                    }
                }
                if model.loginStatus == .requiresApproval { Text("请在系统设置的「登录项」中允许 cat-light。") }
                if !model.loginError.isEmpty { Text(model.loginError).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
    }

    private func statusButton(_ status: LampStatus, isCurrent: Bool) -> some View {
        let button = Button {
            model.test(status)
        } label: {
            HStack(spacing: 6) {
                LampDot(status: status, size: 7)
                Text(status.title)
            }
        }
        .help("试灯：\(status.title)")
        .accessibilityAddTraits(isCurrent ? .isSelected : [])

        return Group {
            if isCurrent {
                button.buttonStyle(.borderedProminent)
            } else {
                button.buttonStyle(.bordered)
            }
        }
    }

    private func stageSettings(for status: LampStatus) -> some View {
        let timing = model.lampTimings[status] ?? .defaults
        return VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(timing.stages.enumerated()), id: \.element.id) { index, stage in
                HStack(spacing: 6) {
                    Picker("第 \(index + 1) 阶段灯效", selection: stageValue(\.effect, stage: stage, status: status)) {
                        ForEach(LampTiming.Effect.allCases, id: \.self) { effect in
                            Text(effect.title).tag(effect)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 125)

                    TextField("第 \(index + 1) 阶段时长", value: stageValue(\.minutes, stage: stage, status: status), format: .number.grouping(.never))
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: 48)
                    Text("分钟")

                    Spacer(minLength: 0)
                    Button {
                        editStages(for: status) { $0.swapAt(index, index - 1) }
                    } label: { Image(systemName: "chevron.up") }
                        .help("上移阶段")
                        .accessibilityLabel("上移阶段")
                        .disabled(index == 0)
                    Button {
                        editStages(for: status) { $0.swapAt(index, index + 1) }
                    } label: { Image(systemName: "chevron.down") }
                        .help("下移阶段")
                        .accessibilityLabel("下移阶段")
                        .disabled(index == timing.stages.count - 1)
                    Button {
                        editStages(for: status) { $0.removeAll { $0.id == stage.id } }
                    } label: { Image(systemName: "trash") }
                        .help("删除阶段")
                        .accessibilityLabel("删除阶段")
                }
            }
            Button {
                editStages(for: status) { $0.append(.init(effect: .blink1, minutes: 1)) }
            } label: { Label("添加阶段", systemImage: "plus") }
            Button("恢复默认阶段") {
                model.setTiming(.defaults, for: status)
            }
        }
    }

    private func stageValue<Value>(_ field: WritableKeyPath<LampTiming.Stage, Value>,
                                   stage: LampTiming.Stage, status: LampStatus) -> Binding<Value> {
        Binding {
            (model.lampTimings[status] ?? .defaults).stages.first { $0.id == stage.id }?[keyPath: field]
                ?? stage[keyPath: field]
        } set: { value in
            editStages(for: status) { stages in
                guard let index = stages.firstIndex(where: { $0.id == stage.id }) else { return }
                stages[index][keyPath: field] = value
                stages[index].minutes = max(0, stages[index].minutes)
            }
        }
    }

    private func editStages(for status: LampStatus, _ edit: (inout [LampTiming.Stage]) -> Void) {
        var timing = model.lampTimings[status] ?? .defaults
        edit(&timing.stages)
        model.setTiming(timing, for: status)
    }

    private var lanSettings: some View {
        Form {
            Section("局域网直控") {
                Toggle("允许局域网 Agent 控制", isOn: $lan.enabled)
                if lan.enabled {
                    LabeledContent("监听端口") {
                        HStack(spacing: 8) {
                            TextField("监听端口", text: $lanPortEntry, prompt: Text("1024–65535"))
                                .labelsHidden()
                                .textFieldStyle(.roundedBorder)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .frame(width: 100)
                            let port = UInt16(lanPortEntry).flatMap { $0 >= 1024 ? $0 : nil }
                            Button("应用") {
                                if let port { lan.setPort(port) }
                            }
                            .buttonStyle(.bordered)
                            .fixedSize()
                            .disabled(port == nil || port == lan.port)
                        }
                    }
                    LabeledContent("服务", value: lan.message)
                    if !lan.ready { Button("重试监听") { lan.start() } }
                    if let light = lan.light {
                        LabeledContent("当前指令") {
                            HStack {
                                Text(light.title)
                                Button("交回本机控制") { lan.clearLight() }
                                    .buttonStyle(.bordered)
                            }
                        }
                    }
                }
            }
            if lan.enabled && lan.ready {
                Section("发给 Agent 的提示词") {
                    if let address = promptAddress {
                        HStack {
                            Button {
                                let pasteboard = NSPasteboard.general
                                pasteboard.clearContents()
                                copiedPrompt = pasteboard.setString(lan.prompt(address: address), forType: .string)
                            } label: {
                                Label(copiedPrompt ? "已复制" : "一键复制提示词",
                                      systemImage: copiedPrompt ? "checkmark" : "doc.on.doc")
                            }
                            .buttonStyle(.borderedProminent)
                            Spacer()
                            Button("更换访问令牌") {
                                lan.rotateToken()
                                copiedPrompt = false
                            }
                            .buttonStyle(.bordered)
                        }
                        if lan.addresses.count > 1 {
                            Picker("本机地址", selection: Binding(
                                get: { promptAddress ?? "" },
                                set: { lanAddress = $0; copiedPrompt = false }
                            )) {
                                ForEach(lan.addresses, id: \.self) { Text($0).tag($0) }
                            }
                        } else {
                            LabeledContent("本机地址", value: "\(address):\(lan.port)")
                        }
                        SelectablePrompt(text: lan.prompt(address: address))
                            .frame(height: 244)
                        Text("提示词里的 URL 包含令牌，请只发给你信任的 Agent。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("连接 Wi-Fi 或以太网后会显示可复制的地址和提示词。")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { lanPortEntry = String(lan.port) }
        .onChange(of: lan.port) {
            lanPortEntry = String($0)
            copiedPrompt = false
        }
        .onChange(of: lan.addresses) { _ in copiedPrompt = false }
    }

    private var hooks: some View {
        Form {
            Section("独立运行的 Agent") {
                ForEach(HookAgent.allCases) { agent in
                    let state = monitor.hooks[agent] ?? .absent
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(agent.title).fontWeight(.medium)
                            Text(agent == .doubao && state == .installed ? "插件已生成，需在豆包导入启用" : stateDescription(state))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if state == .installed || state == .partial {
                            Button("删除 Hook", role: .destructive) { monitor.changeHooks(false, for: [agent]) }
                        }
                        if agent == .doubao && state == .installed {
                            Button("显示插件包") {
                                NSWorkspace.shared.activateFileViewerSelecting([HookStore.doubaoArchive])
                            }
                        }
                        if state != .installed || agent == .doubao {
                            Button(agent == .doubao ? "生成插件" : (state == .partial ? "修复 Hook" : "配置 Hook")) {
                                monitor.changeHooks(true, for: [agent])
                            }
                            .disabled(state == .unreadable)
                        }
                    }
                    .help(agent.config.path)
                }
                HStack {
                    Button("全部配置") { monitor.changeHooks(true, for: HookAgent.allCases) }
                    Button("全部移除", role: .destructive) { monitor.changeHooks(false, for: HookAgent.allCases) }
                    Spacer()
                    Button("刷新") { monitor.refreshHooks() }
                }
                if !monitor.hookMessage.isEmpty {
                    Text(monitor.hookMessage).font(.callout).textSelection(.enabled)
                }
                Text("豆包：生成插件后，在豆包个人插件中导入 cat-light-doubao.zip 并启用，再开始新一轮对话。这里只检查本地文件，不代表豆包已启用。删除 Hook 只清理本机配置；已导入的插件需在豆包中手动停用或删除。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("豆包 Hook 需允许写入 \(HookStore.root.path)。目前仅接入输入提交、工具调用前后和停止事件，审批弹窗不保证能显示等待交互。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("配置后重新打开对应的 Agent。Codex 如提示 Hook 待信任，可在 /hooks 中确认；Trae CN 需在 设置 → Hooks 打开全局 Hook，并把运行方式改为「本地自动运行」。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Orca") {
                LabeledContent("本机会话", value: monitor.orcaAvailable ? "已接入" : "未连接")
                Text("通过 Orca 自带的状态通道监控 Orca 中的 Agent。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func stateDescription(_ state: HookConfiguration.State) -> String {
        switch state {
        case .absent: "未配置"
        case .partial: "配置不完整"
        case .installed: "已配置"
        case .unreadable: "配置文件不可读"
        }
    }
}
