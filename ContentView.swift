import SwiftUI

struct ContentView: View {
    @ObservedObject var ble: BLEManager
    let manualEnabled: Bool
    let onManualWrite: () -> Void

    let columns = [GridItem(.flexible()), GridItem(.flexible())]

    var body: some View {
        VStack(spacing: 0) {

            // MARK: 上半部分：扫描 + 设备列表
            VStack(spacing: 8) {
                HStack {
                    Button(ble.isScanning ? "停止扫描" : "开始扫描") {
                        ble.toggleScan()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!ble.bluetoothReady)

                    Spacer()

                    if let name = ble.connectedName {
                        Button("断开 \(name)") {
                            ble.disconnect()
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                }
                .padding(.horizontal)

                if ble.devices.isEmpty {
                    Text(ble.isScanning ? "正在搜索设备…" : "暂无设备，点击「开始扫描」")
                        .foregroundColor(.secondary)
                        .frame(height: 38)
                } else {
                    List(ble.devices) { device in
                        Button {
                            ble.connect(device, forDebugging: true)
                        } label: {
                            HStack {
                                Image(systemName: "dot.radiowaves.left.and.right")
                                    .foregroundColor(.blue)
                                Text(device.name)
                                Spacer()
                                Text("\(device.rssi) dBm")
                                    .foregroundColor(.secondary)
                                    .font(.caption)
                                if device.peripheral.identifier == ble.connectedPeripheralID {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundColor(.green)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .frame(height: CGFloat(min(ble.devices.count, 5)) * 34)
                }
            }

            Divider()

            // MARK: 下半部分：4 个写入按钮
            VStack(spacing: 12) {
                Text("写特征值")
                    .font(.headline)
                    .padding(.top, 8)

                LazyVGrid(columns: columns, spacing: 12) {
                    writeButton(channel: "IO8 (F001)", level: .on, action: ble.writeF001)
                    writeButton(channel: "IO8 (F001)", level: .off, action: ble.writeF001)
                    writeButton(channel: "IO7 (F002)", level: .on, action: ble.writeF002)
                    writeButton(channel: "IO7 (F002)", level: .off, action: ble.writeF002)
                }

                // 同时写入两个特征
                LazyVGrid(columns: columns, spacing: 12) {
                    writeButton(channel: "IO7 + IO8", level: .on, action: ble.writeBoth)
                    writeButton(channel: "IO7 + IO8", level: .off, action: ble.writeBoth)
                }

                // 循环模式
                HStack(spacing: 12) {
                    Button {
                        onManualWrite()
                        ble.startLoop(.alternate)
                    } label: {
                        Label("交替循环", systemImage: "arrow.left.arrow.right")
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .disabled(ble.isLooping || !(ble.f001Ready || ble.f002Ready))

                    Button {
                        onManualWrite()
                        ble.startLoop(.blink)
                    } label: {
                        Label("同闪循环", systemImage: "lightbulb")
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .disabled(ble.isLooping || !(ble.f001Ready || ble.f002Ready))

                    if ble.isLooping {
                        Button {
                            ble.stopLoop()
                        } label: {
                            Label("停止", systemImage: "stop.fill")
                                .frame(maxWidth: .infinity, minHeight: 40)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    }
                }

            }
            .padding(.horizontal)
            .disabled(!manualEnabled || ble.resettingLamp)

            Text(ble.statusMessage)
                .font(.caption)
                .foregroundColor(.secondary)
                .lineLimit(2)
                .padding(.vertical, 8)
        }
        .frame(minWidth: 420)
    }

    private func writeButton(channel: String, level: LampLevel, action: @escaping (UInt8) -> Void) -> some View {
        Button {
            onManualWrite()
            action(level.rawValue)
        } label: {
            VStack(spacing: 3) {
                Text(channel)
                    .font(.system(.body, design: .monospaced))
                Text(level == .on ? "点亮 · 0x00" : "熄灭 · 0x01")
                    .font(.caption)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.borderedProminent)
        .tint(level == .on ? .green : .red)
        .disabled(!(ble.f001Ready || ble.f002Ready)) // 特征发现后才可写
    }
}
