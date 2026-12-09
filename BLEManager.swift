import CoreBluetooth
import Foundation
import Combine

enum LampLevel: UInt8 {
    case on = 0x00
    case off = 0x01
}

/// 扫描到的设备
struct DiscoveredDevice: Identifiable {
    var id: UUID { peripheral.identifier }
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
}

@MainActor
/// MX-01P 蓝牙灯模块：BLE 传输 + LampModule 指令适配
final class BLEManager: NSObject, ObservableObject, LampModule {

    // MARK: - UI 状态
    @Published private(set) var bluetoothReady = false
    @Published private(set) var authorization = CBManager.authorization
    @Published private(set) var isScanning = false
    @Published var autoConnect = UserDefaults.standard.object(forKey: "bluetoothAutoConnect") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(autoConnect, forKey: "bluetoothAutoConnect")
            if autoConnect {
                restartAutomaticScanIfIdle()
            } else {
                if scanMode == .automatic {
                    stopScan()
                    statusMessage = "已停止自动扫描"
                }
                if automaticConnection, !lampReady {
                    cancelConnection()
                    statusMessage = "已停止自动连接"
                }
            }
        }
    }
    @Published var deviceNameKeyword = UserDefaults.standard.string(forKey: "bluetoothDeviceNameKeyword") ?? "" {
        didSet {
            UserDefaults.standard.set(deviceNameKeyword, forKey: "bluetoothDeviceNameKeyword")
            restartAutomaticScanIfIdle()
        }
    }
    @Published var statusMessage = "就绪（未连接）"
    @Published private var discoveredDevices: [DiscoveredDevice] = []
    @Published var connectedName: String?
    @Published var f001Ready = false
    @Published var f002Ready = false
    @Published var isLooping = false
    @Published private(set) var startupResetComplete = false

    /// 循环模式
    enum LoopMode {
        /// 交替点亮 F001 和 F002
        case alternate
        /// 两灯同时点亮或熄灭
        case blink
    }

    /// 当前已连接设备的标识（供 UI 显示选中状态）
    var connectedPeripheralID: UUID? { peripheral?.identifier }

    private var loopTask: Task<Void, Never>?
    private var idleDisconnectTask: Task<Void, Never>?
    private var scanTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var scanMode: ScanMode?
    private var automaticConnection = false
    private var manualDebugConnection = false
    private enum ScanMode { case manual, automatic }

    private let savedDeviceKey = "statusLampPeripheral"
    private var savedDeviceID: UUID? {
        UserDefaults.standard.string(forKey: savedDeviceKey).flatMap(UUID.init(uuidString:))
    }
    private var keyword: String { deviceNameKeyword.trimmingCharacters(in: .whitespacesAndNewlines) }
    var devices: [DiscoveredDevice] {
        let keyword = keyword
        return keyword.isEmpty ? discoveredDevices : discoveredDevices.filter { $0.name.localizedStandardContains(keyword) }
    }
    private var canScanAutomatically: Bool {
        (autoConnect || requestedOffConnection) && desiredOutput != nil && bluetoothReady && peripheral == nil &&
            (savedDeviceID != nil || !keyword.isEmpty)
    }
    private var desiredOutput: (UInt8, UInt8)?
    private var keepConnectionWhileOff = false
    private var lampMayBeOn = false
    private var requestedOffConnection = false
    private var unacknowledgedOffWriteAt: ContinuousClock.Instant?
    private var waitingWrites: Set<CBUUID> = []
    @Published private var appliedOutput: [CBUUID: UInt8] = [:]
    private var pendingWrite: (uuid: CBUUID, value: UInt8, reasserting: Bool)?
    private var manualWrites: [CBUUID: [UInt8]] = [:]
    private var bufferedManualWrites: [(CBCharacteristic, UInt8)] = []
    private var writeRetry: Task<Void, Never>?
    var lampReady: Bool { f001Ready && f002Ready }
    var resettingLamp: Bool { lampReady && !startupResetComplete }

    func outputStatus(redOnFirstChannel: Bool) -> LampStatus? {
        let f001On = appliedOutput[CBUUID(string: "F001")] == LampLevel.on.rawValue
        let f002On = appliedOutput[CBUUID(string: "F002")] == LampLevel.on.rawValue
        return switch (redOnFirstChannel ? f001On : f002On, redOnFirstChannel ? f002On : f001On) {
        case (false, false): nil
        case (true, false): .idle
        case (false, true): .working
        case (true, true): .waiting
        }
    }

    var authorizationDescription: String {
        switch authorization {
        case .allowedAlways: "已允许"
        case .denied: "未允许"
        case .restricted: "系统限制"
        case .notDetermined: "待授权"
        @unknown default: "未知"
        }
    }

    // MARK: - 私有
    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var charF001: CBCharacteristic?
    private var charF002: CBCharacteristic?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: nil)
    }

    // MARK: - 扫描与连接
    func toggleScan() {
        guard bluetoothReady else { return }
        if isScanning {
            stopScan()
            statusMessage = connectedName.map { "已连接：\($0)" } ?? "扫描已停止"
        } else {
            startScan(.manual)
        }
    }

    private func startScan(_ mode: ScanMode) {
        scanMode = mode
        discoveredDevices.removeAll()
        isScanning = true
        statusMessage = mode == .automatic ? "正在自动扫描 BLE 设备…" : "正在扫描 BLE 设备…"
        central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        guard mode == .automatic else { return }
        scanTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.finishScan() }
        }
    }

    private func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        scanMode = nil
        if isScanning {
            if central.state == .poweredOn { central.stopScan() }
            isScanning = false
        }
    }

    private func finishScan() {
        let mode = scanMode
        let matches = devices
        let keyword = keyword
        stopScan()
        if mode == .automatic, canScanAutomatically {
            if !keyword.isEmpty, matches.count == 1, let device = matches.first {
                establishConnection(to: device.peripheral, name: device.name, automatic: true)
                return
            }
        }
        statusMessage = matches.isEmpty ? "扫描结束，未找到设备" : "扫描结束，找到 \(matches.count) 台设备"
    }

    func connect(_ device: DiscoveredDevice, forDebugging: Bool = false) {
        guard bluetoothReady else { return }
        if peripheral?.identifier == device.id {
            if forDebugging { retainDebugConnection() }
            return
        }
        cancelConnection()
        establishConnection(to: device.peripheral, name: device.name, automatic: false)
        if forDebugging { retainDebugConnection() }
    }

    func disconnect() {
        requestedOffConnection = false
        desiredOutput = nil
        waitingWrites.removeAll()
        stopScan()
        cancelConnection()
        statusMessage = "设备已断开"
    }

    private func establishConnection(to device: CBPeripheral, name: String, automatic: Bool) {
        stopScan()
        peripheral = device
        automaticConnection = automatic
        device.delegate = self
        statusMessage = "正在连接 \(name)…"
        central.connect(device, options: nil)
        connectionTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard let self, !Task.isCancelled else { return }
            cancelConnection()
            statusMessage = "连接 \(name) 超时"
        }
    }

    private func cancelConnection() {
        let previous = peripheral
        resetConnectionState()
        if let previous { central.cancelPeripheralConnection(previous) }
    }

    private func restartAutomaticScanIfIdle() {
        guard canScanAutomatically, !isScanning else { return }
        startScan(.automatic)
    }

    private func retainDebugConnection() {
        automaticConnection = false
        manualDebugConnection = true
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
    }

    private func scheduleIdleDisconnect() {
        guard !manualDebugConnection, !keepConnectionWhileOff, idleDisconnectTask == nil else { return }
        desiredOutput = nil
        idleDisconnectTask = Task { [weak self] in
            // 复用短时间内的连接，也给无响应写入留出发送时间。
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            cancelConnection()
            statusMessage = "空闲，蓝牙已断开"
        }
    }

    // MARK: - MX-01P 指令适配（LampModule 实现）
    //
    // MX-01P 模块的指令知识全部集中在这里：
    //   - 通道地址：F001（IO8）、F002（IO7）
    //   - 电平语义：共阳接法，0x00 点亮、0x01 熄灭（LampLevel）
    //   - 通道映射：redOnFirstChannel 决定红色接在第一还是第二通道
    // 换模块时新写一个 LampModule 实现，本节逻辑不需要被复用。

    func setLamp(_ command: LampCommand?, redOnFirstChannel: Bool) {
        requestedOffConnection = false
        guard let command else {
            desiredOutput = nil
            keepConnectionWhileOff = false
            waitingWrites.removeAll()
            if scanMode == .automatic {
                stopScan()
                statusMessage = "空闲，蓝牙已断开"
            }
            if startupResetComplete {
                writeRetry?.cancel()
                writeRetry = nil
            }
            if automaticConnection, !lampReady {
                cancelConnection()
                statusMessage = "空闲，蓝牙已断开"
            } else {
                flushLamp()
            }
            return
        }
        if isLooping { stopLoop() }
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
        keepConnectionWhileOff = false
        // 混色时两个通道都要重发，确保同时点亮
        waitingWrites = command == .mixed ? [CBUUID(string: "F001"), CBUUID(string: "F002")] : []
        let red = (command.red ? LampLevel.on : .off).rawValue
        let green = (command.green ? LampLevel.on : .off).rawValue
        desiredOutput = redOnFirstChannel ? (red, green) : (green, red)
        restartAutomaticScanIfIdle()
        flushLamp()
    }

    func turnLampOff(keepingConnection: Bool) {
        if isLooping { stopLoop() }
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
        keepConnectionWhileOff = keepingConnection
        waitingWrites.removeAll()
        if peripheral == nil, !lampMayBeOn, !keepingConnection, !requestedOffConnection {
            desiredOutput = nil
            if scanMode == .automatic { stopScan() }
            return
        }
        let off = LampLevel.off.rawValue
        desiredOutput = (off, off)
        restartAutomaticScanIfIdle()
        flushLamp()
    }

    func closeLampNow() {
        requestedOffConnection = true
        if scanMode == .manual, peripheral == nil { stopScan() }
        turnLampOff(keepingConnection: false)
    }

    func turnLampOffBeforeExit() async {
        if lampMayBeOn { closeLampNow() }
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(12))
        while clock.now < deadline {
            if !lampMayBeOn {
                if let sentAt = unacknowledgedOffWriteAt {
                    try? await clock.sleep(until: min(deadline, sentAt.advanced(by: .seconds(2))))
                }
                break
            }
            if !bluetoothReady || (peripheral == nil && !isScanning) { break }
            try? await clock.sleep(for: .milliseconds(50))
        }
        disconnect()
    }

    private func flushLamp() {
        guard let peripheral, lampReady, pendingWrite == nil,
              manualWrites.isEmpty, bufferedManualWrites.isEmpty, writeRetry == nil,
              let charF001, let charF002 else { return }
        let off = LampLevel.off.rawValue
        let target: (UInt8, UInt8)? = startupResetComplete ? desiredOutput : (off, off)
        guard let target else {
            scheduleIdleDisconnect()
            return
        }
        let outputs = [(charF001, target.0), (charF002, target.1)]
        for (characteristic, value) in outputs.sorted(by: { $0.1 > $1.1 }) {
            let uuid = characteristic.uuid
            let reasserting = startupResetComplete && waitingWrites.contains(uuid)
            guard reasserting || appliedOutput[uuid] != value else { continue }
            if value == LampLevel.on.rawValue { lampMayBeOn = true }
            if characteristic.properties.contains(.write) {
                pendingWrite = (uuid, value, reasserting)
                peripheral.writeValue(Data([value]), for: characteristic, type: .withResponse)
                return
            }
            guard peripheral.canSendWriteWithoutResponse else { return }
            peripheral.writeValue(Data([value]), for: characteristic, type: .withoutResponse)
            appliedOutput[uuid] = value
            if value == off { unacknowledgedOffWriteAt = ContinuousClock().now }
            if reasserting { waitingWrites.remove(uuid) }
        }
        let connected = "已连接 · \(connectedName ?? "状态灯")"
        let message = startupResetComplete ? connected : "\(connected) · 启动关灯完成"
        if statusMessage != message { statusMessage = message }
        if target.0 == off && target.1 == off {
            lampMayBeOn = false
            if startupResetComplete { requestedOffConnection = false }
        }
        if !startupResetComplete {
            startupResetComplete = true
            flushLamp()
        } else if target.0 == off && target.1 == off {
            scheduleIdleDisconnect()
        }
    }

    // MARK: - 写特征值
    func writeF001(_ value: UInt8) { write(to: charF001, value: value, label: "F001（IO8）") }
    func writeF002(_ value: UInt8) { write(to: charF002, value: value, label: "F002（IO7）") }

    /// 同时向 F001 和 F002 写入同一个值
    func writeBoth(_ value: UInt8) {
        guard !resettingLamp else { return }
        guard charF001 != nil || charF002 != nil else {
            statusMessage = "错误：特征尚未发现"
            return
        }
        let hex = String(format: "%02X", value)
        writeRaw(to: charF001, value: value)
        writeRaw(to: charF002, value: value)
        statusMessage = "已同时向 F001（IO8）和 F002（IO7）写入 0x\(hex)"
    }

    // MARK: - 循环写入
    func startLoop(_ mode: LoopMode) {
        guard !isLooping, !resettingLamp else { return }
        guard charF001 != nil || charF002 != nil else {
            statusMessage = "错误：特征尚未发现"
            return
        }
        isLooping = true
        loopTask = Task { @MainActor in
            var phase1 = true // true = 第一阶段
            while !Task.isCancelled {
                let first = (phase1 ? LampLevel.on : .off).rawValue
                let second: UInt8
                switch mode {
                case .alternate:
                    second = (phase1 ? LampLevel.off : .on).rawValue
                    statusMessage = "循环中（交替）：F001=\(first) F002=\(second)"
                case .blink:
                    second = first
                    statusMessage = "循环中（同闪）：F001、F002 同时 = \(first)"
                }
                writeRaw(to: charF001, value: first)
                writeRaw(to: charF002, value: second)
                phase1.toggle()
                try? await Task.sleep(nanoseconds: 1_000_000_000) // 1 秒
            }
        }
    }

    func stopLoop() {
        loopTask?.cancel()
        loopTask = nil
        isLooping = false
        statusMessage = "循环已停止"
    }

    /// 循环内部使用的静默写入（不刷状态栏）
    @discardableResult
    private func writeRaw(to characteristic: CBCharacteristic?, value: UInt8) -> CBCharacteristicWriteType? {
        guard let peripheral, let characteristic else { return nil }
        retainDebugConnection()
        if value == LampLevel.on.rawValue { lampMayBeOn = true }
        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        if type == .withResponse {
            manualWrites[characteristic.uuid, default: []].append(value)
            peripheral.writeValue(Data([value]), for: characteristic, type: type)
        } else {
            bufferedManualWrites.removeAll { $0.0.uuid == characteristic.uuid }
            bufferedManualWrites.append((characteristic, value))
            flushManualWrites(to: peripheral)
        }
        return type
    }

    private func flushManualWrites(to peripheral: CBPeripheral) {
        while peripheral.canSendWriteWithoutResponse, !bufferedManualWrites.isEmpty {
            let (characteristic, value) = bufferedManualWrites.removeFirst()
            peripheral.writeValue(Data([value]), for: characteristic, type: .withoutResponse)
            appliedOutput[characteristic.uuid] = value
        }
    }

    private func write(to characteristic: CBCharacteristic?, value: UInt8, label: String) {
        guard !resettingLamp else { return }
        guard let type = writeRaw(to: characteristic, value: value) else {
            statusMessage = "错误：特征 \(label) 尚未发现"
            return
        }
        let hex = String(format: "%02X", value)
        statusMessage = "已向 \(label) 写入 0x\(hex)（\(type == .withResponse ? "带响应" : "无响应")）"
    }

    private func resetConnectionState() {
        connectionTask?.cancel()
        connectionTask = nil
        idleDisconnectTask?.cancel()
        idleDisconnectTask = nil
        automaticConnection = false
        manualDebugConnection = false
        startupResetComplete = false
        stopLoop()
        peripheral = nil
        writeRetry?.cancel()
        writeRetry = nil
        appliedOutput.removeAll()
        pendingWrite = nil
        manualWrites.removeAll()
        bufferedManualWrites.removeAll()
        charF001 = nil
        charF002 = nil
        connectedName = nil
        f001Ready = false
        f002Ready = false
    }
}

// MARK: - CBCentralManagerDelegate
extension BLEManager: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            authorization = CBManager.authorization
            bluetoothReady = central.state == .poweredOn
            if !bluetoothReady {
                resetConnectionState()
                stopScan()
            }
            switch central.state {
            case .poweredOn:
                statusMessage = "蓝牙已开启，点击「开始扫描」"
                restartAutomaticScanIfIdle()
            case .poweredOff:
                self.statusMessage = "蓝牙已关闭，请打开蓝牙"
            case .unauthorized:
                self.statusMessage = "没有蓝牙权限，请在系统设置中允许"
            default:
                self.statusMessage = "蓝牙不可用（状态：\(central.state.rawValue)）"
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        Task { @MainActor in
            guard isScanning else { return }
            let names = [advertisementData[CBAdvertisementDataLocalNameKey] as? String, peripheral.name]
            let name = names.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !["", "unknown", "unknown device", "未知设备"].contains($0.lowercased()) })
            let keyword = keyword
            if scanMode == .automatic, canScanAutomatically, peripheral.identifier == savedDeviceID,
               keyword.isEmpty || name?.localizedStandardContains(keyword) == true {
                establishConnection(to: peripheral, name: name ?? "上次连接的设备", automatic: true)
                return
            }
            guard let name else { return }
            if let index = discoveredDevices.firstIndex(where: { $0.peripheral.identifier == peripheral.identifier }) {
                discoveredDevices[index].rssi = RSSI.intValue
                discoveredDevices[index].name = name
            } else {
                discoveredDevices.append(DiscoveredDevice(peripheral: peripheral, name: name, rssi: RSSI.intValue))
            }
            discoveredDevices.sort { $0.rssi > $1.rssi }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard self.peripheral === peripheral, peripheral.state == .connected else { return }
            let name = peripheral.name ?? "已连接设备"
            connectedName = name
            statusMessage = "已连接：\(name)，正在发现服务…"
            f001Ready = false
            f002Ready = false
            charF001 = nil
            charF002 = nil
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral, peripheral.state == .disconnected else { return }
            resetConnectionState()
            statusMessage = "连接失败：\(error?.localizedDescription ?? "未知错误")"
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral, peripheral.state == .disconnected else { return }
            resetConnectionState()
            statusMessage = error.map { "连接断开：\($0.localizedDescription)" } ?? "设备已断开"
            restartAutomaticScanIfIdle()
        }
    }
}

// MARK: - CBPeripheralDelegate
extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral else { return }
            if let error {
                cancelConnection()
                statusMessage = "发现服务失败：\(error.localizedDescription)"
                return
            }
            for service in peripheral.services ?? [] {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral, error == nil, !lampReady else { return }
            for characteristic in service.characteristics ?? []
            where characteristic.properties.contains(.write) || characteristic.properties.contains(.writeWithoutResponse) {
                // CBUUID("F001") 会自动展开成 0000F001-0000-1000-8000-00805F9B34FB
                switch characteristic.uuid {
                case CBUUID(string: "F001"):
                    charF001 = characteristic
                    f001Ready = true
                case CBUUID(string: "F002"):
                    charF002 = characteristic
                    f002Ready = true
                default:
                    break
                }
            }
            if lampReady {
                connectionTask?.cancel()
                connectionTask = nil
                UserDefaults.standard.set(peripheral.identifier.uuidString, forKey: savedDeviceKey)
            }
            statusMessage = "已连接：\(connectedName ?? "") — F001\(f001Ready ? "✓" : "✗") F002\(f002Ready ? "✓" : "✗")"
            flushLamp()
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral else { return }
            if let error {
                statusMessage = "写入 \(characteristic.uuid.uuidString) 失败：\(error.localizedDescription)"
            }
            let characteristicID = characteristic.uuid
            guard let (uuid, value, reasserting) = pendingWrite, uuid == characteristicID else {
                if var values = manualWrites[characteristicID], let value = values.first {
                    values.removeFirst()
                    manualWrites[characteristicID] = values.isEmpty ? nil : values
                    if error == nil { appliedOutput[characteristicID] = value }
                }
                flushLamp()
                return
            }
            pendingWrite = nil
            if error == nil {
                appliedOutput[uuid] = value
                if reasserting { waitingWrites.remove(uuid) }
                flushLamp()
            } else if !startupResetComplete || desiredOutput != nil {
                writeRetry = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(1))
                    guard !Task.isCancelled else { return }
                    self?.writeRetry = nil
                    self?.flushLamp()
                }
            }
        }
    }

    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            guard self.peripheral === peripheral else { return }
            flushManualWrites(to: peripheral)
            flushLamp()
        }
    }
}
