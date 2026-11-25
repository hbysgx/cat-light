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
final class BLEManager: NSObject, ObservableObject {

    // MARK: - UI 状态
    @Published private(set) var bluetoothReady = false
    @Published private(set) var authorization = CBManager.authorization
    @Published var isScanning = false
    @Published var statusMessage = "就绪（未连接）"
    @Published var devices: [DiscoveredDevice] = []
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
    private var reconnectTask: Task<Void, Never>?
    private var reconnectScanID: UUID?
    private let savedDeviceKey = "statusLampPeripheral"
    private var desiredOutput: (UInt8, UInt8)?
    private var waitingWrites: Set<CBUUID> = []
    @Published private var appliedOutput: [CBUUID: UInt8] = [:]
    private var pendingWrite: (uuid: CBUUID, value: UInt8, reasserting: Bool)?
    private var manualWrites: [CBUUID: [UInt8]] = [:]
    private var bufferedManualWrites: [(CBCharacteristic, UInt8)] = []
    private var writeRetry: Task<Void, Never>?
    var lampReady: Bool { f001Ready && f002Ready }
    var resettingLamp: Bool { lampReady && !startupResetComplete }

    func outputStatus(redOnF001: Bool) -> LampStatus? {
        let f001On = appliedOutput[CBUUID(string: "F001")] == LampLevel.on.rawValue
        let f002On = appliedOutput[CBUUID(string: "F002")] == LampLevel.on.rawValue
        return switch (redOnF001 ? f001On : f002On, redOnF001 ? f002On : f001On) {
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

    // MARK: - 扫描
    func toggleScan() {
        guard bluetoothReady else { return }
        if isScanning {
            isScanning = false
            if reconnectScanID != nil {
                statusMessage = "正在查找上次连接的设备…"
                return
            }
            central.stopScan()
            statusMessage = connectedName.map { "已连接：\($0)" } ?? "扫描已停止"
        } else {
            devices.removeAll()
            startDeviceScan()
            isScanning = true
            statusMessage = "正在扫描 BLE 设备…"
        }
    }

    // MARK: - 连接
    func connect(_ device: DiscoveredDevice) {
        guard bluetoothReady, peripheral?.identifier != device.id else { return }
        reconnectTask?.cancel()
        reconnectTask = nil
        if let old = peripheral { central.cancelPeripheralConnection(old) }
        resetConnectionState()
        establishConnection(to: device.peripheral, name: device.name)
    }

    func disconnect() {
        reconnectTask?.cancel()
        reconnectTask = nil
        UserDefaults.standard.removeObject(forKey: savedDeviceKey)
        if reconnectScanID != nil, !isScanning { central.stopScan() }
        reconnectScanID = nil
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        resetConnectionState()
        statusMessage = "设备已断开"
    }

    private func establishConnection(to device: CBPeripheral, name: String) {
        central.stopScan()
        isScanning = false
        reconnectScanID = nil
        peripheral = device
        device.delegate = self
        statusMessage = "正在连接 \(name)…"
        central.connect(device, options: nil)
    }

    private func reconnect() {
        guard bluetoothReady, peripheral == nil,
              let stored = UserDefaults.standard.string(forKey: savedDeviceKey),
              let id = UUID(uuidString: stored) else { return }
        if let device = central.retrievePeripherals(withIdentifiers: [id]).first {
            establishConnection(to: device, name: device.name ?? "状态灯")
        } else {
            reconnectScanID = id
            if !isScanning { statusMessage = "正在查找上次连接的设备…" }
            startDeviceScan()
        }
    }

    private func startDeviceScan() {
        if !central.isScanning {
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        }
    }

    private func scheduleReconnect() {
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if !Task.isCancelled { self?.reconnect() }
        }
    }

    func setLamp(_ status: LampStatus?, redOnF001: Bool) {
        // Send both ON commands when entering the mixed-color state.
        waitingWrites = status == .waiting ? [CBUUID(string: "F001"), CBUUID(string: "F002")] : []
        guard let status else {
            desiredOutput = nil
            guard startupResetComplete else { return }
            writeRetry?.cancel()
            writeRetry = nil
            return
        }
        if isLooping { stopLoop() }
        let red = (status == .working ? LampLevel.off : .on).rawValue
        let green = (status == .idle ? LampLevel.off : .on).rawValue
        desiredOutput = redOnF001 ? (red, green) : (green, red)
        flushLamp()
    }

    func turnLampOff() {
        if isLooping { stopLoop() }
        waitingWrites.removeAll()
        let off = LampLevel.off.rawValue
        desiredOutput = (off, off)
        flushLamp()
    }

    private func flushLamp() {
        guard let peripheral, lampReady, pendingWrite == nil,
              manualWrites.isEmpty, bufferedManualWrites.isEmpty, writeRetry == nil,
              let charF001, let charF002 else { return }
        let off = LampLevel.off.rawValue
        let target: (UInt8, UInt8)? = startupResetComplete ? desiredOutput : (off, off)
        guard let target else { return }
        let outputs = [(charF001, target.0), (charF002, target.1)]
        for (characteristic, value) in outputs.sorted(by: { $0.1 > $1.1 }) {
            let uuid = characteristic.uuid
            let reasserting = startupResetComplete && waitingWrites.contains(uuid)
            guard reasserting || appliedOutput[uuid] != value else { continue }
            if characteristic.properties.contains(.write) {
                pendingWrite = (uuid, value, reasserting)
                peripheral.writeValue(Data([value]), for: characteristic, type: .withResponse)
                return
            }
            guard peripheral.canSendWriteWithoutResponse else { return }
            peripheral.writeValue(Data([value]), for: characteristic, type: .withoutResponse)
            appliedOutput[uuid] = value
            if reasserting { waitingWrites.remove(uuid) }
        }
        let connected = "已连接 · \(connectedName ?? "状态灯")"
        let message = startupResetComplete ? connected : "\(connected) · 启动关灯完成"
        if statusMessage != message { statusMessage = message }
        if !startupResetComplete {
            startupResetComplete = true
            flushLamp()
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
                isScanning = false
                reconnectScanID = nil
            }
            switch central.state {
            case .poweredOn:
                statusMessage = "蓝牙已开启，点击「开始扫描」"
                reconnect()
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
            if peripheral.identifier == reconnectScanID {
                establishConnection(to: peripheral, name: peripheral.name ?? "状态灯")
                return
            }
            guard isScanning else { return }
            let names = [advertisementData[CBAdvertisementDataLocalNameKey] as? String, peripheral.name]
            guard let name = names.compactMap({ $0?.trimmingCharacters(in: .whitespacesAndNewlines) })
                .first(where: { !["", "unknown", "unknown device", "未知设备"].contains($0.lowercased()) })
            else { return }
            if let index = devices.firstIndex(where: { $0.peripheral.identifier == peripheral.identifier }) {
                devices[index].rssi = RSSI.intValue
                devices[index].name = name
            } else {
                devices.append(DiscoveredDevice(peripheral: peripheral, name: name, rssi: RSSI.intValue))
                devices.sort { $0.rssi > $1.rssi } // 信号强的排前面
            }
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
            guard self.peripheral === peripheral else { return }
            resetConnectionState()
            statusMessage = "连接失败：\(error?.localizedDescription ?? "未知错误")"
            scheduleReconnect()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral else { return }
            resetConnectionState()
            statusMessage = error.map { "连接断开：\($0.localizedDescription)" } ?? "设备已断开"
            scheduleReconnect()
        }
    }
}

// MARK: - CBPeripheralDelegate
extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard self.peripheral === peripheral else { return }
            if let error {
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
