import SwiftUI

struct ContentView: View {
    @StateObject private var ble = BLEManager()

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
                    Spacer()
                    Text(ble.isScanning ? "正在搜索设备…" : "暂无设备，点击「开始扫描」")
                        .foregroundColor(.secondary)
                    Spacer()
                } else {
                    List(ble.devices) { device in
                        Button {
                            ble.connect(device)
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
                }
            }
            .frame(maxHeight: .infinity)

            Divider()

            // MARK: 下半部分：4 个写入按钮
            VStack(spacing: 12) {
                Text("写特征值")
                    .font(.headline)
                    .padding(.top, 8)

                LazyVGrid(columns: columns, spacing: 12) {
                    writeButton(title: "IO8 (F001) 写 0x01", color: .green) {
                        ble.writeF001(0x01)
                    }
                    writeButton(title: "IO8 (F001) 写 0x00", color: .red) {
                        ble.writeF001(0x00)
                    }
                    writeButton(title: "IO7 (F002) 写 0x01", color: .green) {
                        ble.writeF002(0x01)
                    }
                    writeButton(title: "IO7 (F002) 写 0x00", color: .red) {
                        ble.writeF002(0x00)
                    }
                }

                // 同时写入两个特征
                LazyVGrid(columns: columns, spacing: 12) {
                    Button {
                        ble.writeBoth(0x01)
                    } label: {
                        Text("IO7 + IO8 同时写 0x01")
                            .font(.system(.title3, design: .monospaced))
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button {
                        ble.writeBoth(0x00)
                    } label: {
                        Text("IO7 + IO8 同时写 0x00")
                            .font(.system(.title3, design: .monospaced))
                            .frame(maxWidth: .infinity, minHeight: 52)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
                .disabled(!(ble.f001Ready || ble.f002Ready))

                // 循环模式
                HStack(spacing: 12) {
                    Button {
                        ble.startLoop(.alternate)
                    } label: {
                        Label("交替循环", systemImage: "arrow.left.arrow.right")
                            .frame(maxWidth: .infinity, minHeight: 40)
                    }
                    .buttonStyle(.bordered)
                    .disabled(ble.isLooping || !(ble.f001Ready || ble.f002Ready))

                    Button {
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

                Text(ble.statusMessage)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .padding(.bottom, 8)
            }
            .padding(.horizontal)
        }
        .frame(minWidth: 420, minHeight: 560)
    }

    private func writeButton(title: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(.title3, design: .monospaced))
                .frame(maxWidth: .infinity, minHeight: 52)
        }
        .buttonStyle(.borderedProminent)
        .tint(color)
        .disabled(!(ble.f001Ready || ble.f002Ready)) // 特征发现后才可写
    }
}
