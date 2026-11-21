import CoreBluetooth
import Foundation

/// 扫描到的设备
struct DiscoveredDevice: Identifiable {
    let id = UUID()
    let peripheral: CBPeripheral
    var name: String
    var rssi: Int
}

@MainActor
final class BLEManager: NSObject, ObservableObject {

    // MARK: - UI 状态
    @Published var isScanning = false
    @Published var statusMessage = "就绪（未连接）"
    @Published var devices: [DiscoveredDevice] = []
    @Published var connectedName: String?
    @Published var f001Ready = false
    @Published var f002Ready = false
    @Published var isLooping = false

    /// 循环模式
    enum LoopMode {
        /// 交替：F001=1/F002=0 ↔ F001=0/F002=1
        case alternate
        /// 同闪：同时 1 ↔ 同时 0
        case blink
    }

    /// 当前已连接设备的标识（供 UI 显示选中状态）
    var connectedPeripheralID: UUID? { peripheral?.identifier }

    private var loopTask: Task<Void, Never>?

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
        if isScanning {
            central.stopScan()
            isScanning = false
            statusMessage = connectedName == nil ? "扫描已停止（未连接）" : "已连接：\(connectedName!)"
        } else {
            devices.removeAll()
            central.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
            isScanning = true
            statusMessage = "正在扫描 BLE 设备…"
        }
    }

    // MARK: - 连接
    func connect(_ device: DiscoveredDevice) {
        central.stopScan()
        isScanning = false
        // 先断开旧的
        if let old = peripheral {
            central.cancelPeripheralConnection(old)
        }
        peripheral = device.peripheral
        device.peripheral.delegate = self
        statusMessage = "正在连接 \(device.name)…"
        central.connect(device.peripheral, options: nil)
    }

    func disconnect() {
        if let p = peripheral {
            central.cancelPeripheralConnection(p)
        }
    }

    // MARK: - 写特征值
    func writeF001(_ value: UInt8) { write(to: charF001, value: value, label: "F001（IO8）") }
    func writeF002(_ value: UInt8) { write(to: charF002, value: value, label: "F002（IO7）") }

    /// 同时向 F001 和 F002 写入同一个值
    func writeBoth(_ value: UInt8) {
        guard let peripheral, charF001 != nil || charF002 != nil else {
            statusMessage = "错误：特征尚未发现"
            return
        }
        let hex = String(value, radix: 16, uppercase: true)
        if let c = charF001 {
            let type: CBCharacteristicWriteType =
                c.properties.contains(.write) ? .withResponse : .withoutResponse
            peripheral.writeValue(Data([value]), for: c, type: type)
        }
        if let c = charF002 {
            let type: CBCharacteristicWriteType =
                c.properties.contains(.write) ? .withResponse : .withoutResponse
            peripheral.writeValue(Data([value]), for: c, type: type)
        }
        statusMessage = "已同时向 F001（IO8）和 F002（IO7）写入 0x\(hex)"
    }

    // MARK: - 循环写入
    func startLoop(_ mode: LoopMode) {
        guard !isLooping else { return }
        guard charF001 != nil || charF002 != nil else {
            statusMessage = "错误：特征尚未发现"
            return
        }
        isLooping = true
        loopTask = Task { @MainActor in
            var phase1 = true // true = 第一阶段
            while !Task.isCancelled {
                switch mode {
                case .alternate:
                    // 交替：F001 与 F002 相反
                    writeRaw(to: charF001, value: phase1 ? 0x01 : 0x00)
                    writeRaw(to: charF002, value: phase1 ? 0x00 : 0x01)
                    statusMessage = "循环中（交替）：F001=\(phase1 ? 1 : 0) F002=\(phase1 ? 0 : 1)"
                case .blink:
                    // 同闪：同时 1 / 同时 0
                    writeRaw(to: charF001, value: phase1 ? 0x01 : 0x00)
                    writeRaw(to: charF002, value: phase1 ? 0x01 : 0x00)
                    statusMessage = "循环中（同闪）：F001、F002 同时 = \(phase1 ? 1 : 0)"
                }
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
    private func writeRaw(to characteristic: CBCharacteristic?, value: UInt8) {
        guard let peripheral, let characteristic else { return }
        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(Data([value]), for: characteristic, type: type)
    }

    private func write(to characteristic: CBCharacteristic?, value: UInt8, label: String) {
        guard let peripheral, let characteristic else {
            statusMessage = "错误：特征 \(label) 尚未发现"
            return
        }
        let data = Data([value])
        let hex = String(value, radix: 16, uppercase: true)
        // 根据设备支持的属性选择写入方式
        let type: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: characteristic, type: type)
        statusMessage = "已向 \(label) 写入 0x\(hex)（\(type == .withResponse ? "带响应" : "无响应")）"
    }

    private func resetConnectionState() {
        stopLoop()
        peripheral = nil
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
            switch central.state {
            case .poweredOn:
                self.statusMessage = "蓝牙已开启，点击「开始扫描」"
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
            let name = peripheral.name
                ?? advertisementData[CBAdvertisementDataLocalNameKey] as? String
                ?? "未知设备"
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
            connectedName = peripheral.name ?? "已连接设备"
            statusMessage = "已连接：\(connectedName!)，正在发现服务…"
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
            statusMessage = "连接失败：\(error?.localizedDescription ?? "未知错误")"
            resetConnectionState()
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            statusMessage = error == nil ? "设备已断开" : "连接断开：\(error!.localizedDescription)"
            resetConnectionState()
        }
    }
}

// MARK: - CBPeripheralDelegate
extension BLEManager: CBPeripheralDelegate {
    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard error == nil else {
                statusMessage = "发现服务失败：\(error!.localizedDescription)"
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
            guard error == nil else { return }
            for characteristic in service.characteristics ?? [] {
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
            if f001Ready || f002Ready {
                statusMessage = "已连接：\(connectedName ?? "") — F001\(f001Ready ? "✓" : "✗") F002\(f002Ready ? "✓" : "✗")"
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didWriteValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        Task { @MainActor in
            if let error {
                statusMessage = "写入 \(characteristic.uuid.uuidString) 失败：\(error.localizedDescription)"
            }
        }
    }
}
