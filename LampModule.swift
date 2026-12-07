import Foundation

// MARK: - 灯控模块抽象
//
// 应用的所有状态逻辑（Agent 跟随、亮灯策略、局域网控制、桌面宠物）只产生
// 语义指令（LampCommand），由 LampModule 的实现翻译成具体硬件命令下发。
//
// 更换硬件模块（不同蓝牙方案、串口、网络灯等）时：
//   1. 新写一个类实现 LampModule，把 LampCommand 翻译成新硬件的指令格式
//      （特征/寄存器地址、电平语义、通道顺序都封装在实现内部）
//   2. 在 LampModel 中把 lamp 换成新实现
//   状态逻辑、UI、Agent 接入全部不用动。

/// 语义指令：双色灯红、绿通道的开关组合
struct LampCommand: Equatable {
    var red: Bool
    var green: Bool

    static let off = LampCommand(red: false, green: false)
    /// 混色（红绿同亮，呈橙色）
    static let mixed = LampCommand(red: true, green: true)

    init(red: Bool, green: Bool) {
        self.red = red
        self.green = green
    }

    /// Agent 状态 → 灯色：空闲红、执行中绿、等待交互橙（红绿同亮）
    init(status: LampStatus) {
        switch status {
        case .idle: self.init(red: true, green: false)
        case .working: self.init(red: false, green: true)
        case .waiting: self.init(red: true, green: true)
        }
    }
}

/// 灯控模块：接收语义指令并下发到具体硬件
@MainActor
protocol LampModule: AnyObject, ObservableObject {
    /// 已连接、可以下发指令（如蓝牙特征已发现）
    var lampReady: Bool { get }
    /// 连接后的启动复位（先熄灯）是否完成
    var startupResetComplete: Bool { get }
    /// 当前实际输出的灯色（供桌面宠物等展示）；nil 表示未点亮
    func outputStatus(redOnFirstChannel: Bool) -> LampStatus?
    /// 下发语义指令；nil 表示停止驱动（保持当前灯态，不再主动写入）
    func setLamp(_ command: LampCommand?, redOnFirstChannel: Bool)
    /// 主动熄灯，闪烁间歇可保留当前连接。
    func turnLampOff(keepingConnection: Bool)
}

extension LampModule {
    func turnLampOff() { turnLampOff(keepingConnection: false) }

    /// 正在做启动复位
    var resettingLamp: Bool { lampReady && !startupResetComplete }
}
