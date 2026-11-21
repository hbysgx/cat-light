# BLE 控制器（mx-01p control）

macOS 蓝牙 BLE 控制应用（SwiftUI + CoreBluetooth），用于扫描、连接 BLE 设备，并向指定特征写入开关量，控制设备 IO 口。

## 功能

- **扫描设备**：搜索周围所有 BLE 设备，按信号强度（RSSI）排序显示
- **连接设备**：点击列表中的设备即可连接，支持断开重连
- **写入控制**：4 个按钮向两个特征写入 0x01 / 0x00

| 按钮 | 特征地址 | 对应 IO | 写入值 |
|------|---------|---------|--------|
| IO8 (F001) 写 0x01 | F001 | IO8 | 0x01 |
| IO8 (F001) 写 0x00 | F001 | IO8 | 0x00 |
| IO7 (F002) 写 0x01 | F002 | IO7 | 0x01 |
| IO7 (F002) 写 0x00 | F002 | IO7 | 0x00 |
| IO7 + IO8 同时写 0x01 | F001 + F002 | IO7、IO8 | 0x01 |
| IO7 + IO8 同时写 0x00 | F001 + F002 | IO7、IO8 | 0x00 |

## 构建与运行

无需 Xcode，命令行工具即可构建：

```bash
./build.sh
open build/BLEControl.app
```

首次运行需在 **系统设置 → 隐私与安全性 → 蓝牙** 中授予权限。

## 文件结构

```
BLEControlApp.swift   # 应用入口
ContentView.swift     # 界面（SwiftUI）
BLEManager.swift      # BLE 核心逻辑（CoreBluetooth）
Info.plist            # 蓝牙权限描述等
build.sh              # 编译 + 打包 + 签名脚本
```

## 实现说明

- 16 位特征短 UUID（F001/F002）由 `CBUUID` 自动展开为 128 位标准形式（`0000F001-0000-1000-8000-00805F9B34FB`）
- 写入方式自动适配：设备支持 `write` 属性时用带响应写入，仅支持 `writeWithoutResponse` 时自动降级
- 连接后自动发现全部服务与特征，F001/F002 就绪前写入按钮不可点击
