import AppKit
import SwiftUI

enum PetAppearance {
    case disconnected, connected, idle, working, waiting

    init(connected: Bool, status: LampStatus?) {
        guard connected else {
            self = .disconnected
            return
        }
        switch status {
        case nil: self = .connected
        case .idle: self = .idle
        case .working: self = .working
        case .waiting: self = .waiting
        }
    }

    var title: String {
        switch self {
        case .disconnected: "灯未连接"
        case .connected: "灯已连接"
        case .idle: "空闲"
        case .working: "执行中"
        case .waiting: "等待交互"
        }
    }

    var palette: (light: Color, shade: Color) {
        switch self {
        case .disconnected: (Color(red: 0.83, green: 0.85, blue: 0.89), Color(red: 0.47, green: 0.53, blue: 0.64))
        case .connected: (Color(red: 0.60, green: 0.85, blue: 1.00), Color(red: 0.22, green: 0.53, blue: 0.93))
        case .idle: (Color(red: 1.00, green: 0.66, blue: 0.68), Color(red: 0.86, green: 0.27, blue: 0.33))
        case .working: (Color(red: 0.69, green: 0.91, blue: 0.51), Color(red: 0.28, green: 0.65, blue: 0.35))
        case .waiting: (Color(red: 1.00, green: 0.83, blue: 0.48), Color(red: 0.93, green: 0.48, blue: 0.13))
        }
    }
}

struct DesktopPet: View {
    @ObservedObject var model: LampModel
    @ObservedObject var ble: BLEManager
    @ObservedObject var lan: LANControl
    let showSettings: () -> Void

    private var appearance: PetAppearance {
        let status = ble.outputStatus(redOnFirstChannel: model.redOnF001)
        return PetAppearance(connected: ble.lampReady, status: ble.resettingLamp ? nil : status)
    }

    private var statusTitle: String {
        guard !model.followAgents || lan.light != nil else { return appearance.title }
        switch appearance {
        case .idle: return "红灯"
        case .working: return "绿灯"
        case .waiting: return "橙灯"
        case .connected, .disconnected: return appearance.title
        }
    }

    var body: some View {
        CatIllustration(appearance: appearance)
            .help("\(statusTitle) · 双击打开设置")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Agent 宠物")
            .accessibilityValue(statusTitle)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { showSettings() }
    }
}

final class DesktopPetHostingView: NSHostingView<DesktopPet> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Route clicks on the illustration to this view so dragging and double-clicking share one target.
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private var press: NSEvent?

    override func mouseDown(with event: NSEvent) {
        press = nil
        if event.clickCount == 2 {
            rootView.showSettings()
        } else {
            press = event
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let press else { return }
        let dx = event.locationInWindow.x - press.locationInWindow.x
        let dy = event.locationInWindow.y - press.locationInWindow.y
        guard hypot(dx, dy) >= 3 else { return }
        self.press = nil
        window?.performDrag(with: press)
    }

    override func mouseUp(with event: NSEvent) { press = nil }
}

struct CatIllustration: View {
    let appearance: PetAppearance
    private static let drawingSize: CGFloat = 88
    private static let scale: CGFloat = 0.5
    static let width = drawingSize * scale
    static let height = drawingSize * scale

    var body: some View {
        Canvas { context, _ in
            context.scaleBy(x: Self.scale, y: Self.scale)
            let colors = appearance.palette
            let outline = Color(red: 0.17, green: 0.19, blue: 0.25)
            let light = Color(red: 1.0, green: 0.98, blue: 0.93)
            let shading = GraphicsContext.Shading.linearGradient(
                Gradient(colors: [colors.light, colors.shade]),
                startPoint: CGPoint(x: 29, y: 18), endPoint: CGPoint(x: 58, y: 75)
            )

            let shadow = Path(ellipseIn: CGRect(x: 16, y: 74, width: 60, height: 8))
            var shadowContext = context
            shadowContext.addFilter(.blur(radius: 3))
            shadowContext.fill(shadow, with: .color(.black.opacity(0.28)))

            let tail = Path { path in
                path.move(to: CGPoint(x: 59, y: 66))
                path.addQuadCurve(to: CGPoint(x: 78, y: 44), control: CGPoint(x: 80, y: 66))
            }
            context.stroke(tail, with: .color(outline), style: StrokeStyle(lineWidth: 11, lineCap: .round))
            context.stroke(tail, with: .color(colors.shade), style: StrokeStyle(lineWidth: 8, lineCap: .round))

            let body = Path(roundedRect: CGRect(x: 18, y: 42, width: 51, height: 34), cornerRadius: 15)
            context.fill(body, with: shading)
            context.stroke(body, with: .color(outline), lineWidth: 1.8)

            let head = Path { path in
                path.move(to: CGPoint(x: 33, y: 26))
                path.addQuadCurve(to: CGPoint(x: 52, y: 26), control: CGPoint(x: 43, y: 23))
                path.addQuadCurve(to: CGPoint(x: 66, y: 15), control: CGPoint(x: 62, y: 15))
                path.addQuadCurve(to: CGPoint(x: 69, y: 32), control: CGPoint(x: 70, y: 17))
                path.addQuadCurve(to: CGPoint(x: 73, y: 47), control: CGPoint(x: 74, y: 39))
                path.addCurve(to: CGPoint(x: 43, y: 65), control1: CGPoint(x: 72, y: 59), control2: CGPoint(x: 61, y: 65))
                path.addCurve(to: CGPoint(x: 12, y: 47), control1: CGPoint(x: 23, y: 65), control2: CGPoint(x: 13, y: 60))
                path.addQuadCurve(to: CGPoint(x: 16, y: 32), control: CGPoint(x: 11, y: 38))
                path.addQuadCurve(to: CGPoint(x: 19, y: 15), control: CGPoint(x: 15, y: 17))
                path.addQuadCurve(to: CGPoint(x: 33, y: 26), control: CGPoint(x: 24, y: 15))
                path.closeSubpath()
            }
            context.fill(head, with: shading)
            context.stroke(head, with: .color(outline), style: StrokeStyle(lineWidth: 2, lineJoin: .round))

            for direction in [-1.0, 1.0] {
                let ear = Path { path in
                    path.move(to: CGPoint(x: 42.5 + direction * 22, y: 21))
                    path.addLine(to: CGPoint(x: 42.5 + direction * 15, y: 28))
                    path.addLine(to: CGPoint(x: 42.5 + direction * 23, y: 31))
                    path.closeSubpath()
                }
                context.fill(ear, with: .color(light.opacity(0.75)))

                let cheek = Path(ellipseIn: CGRect(x: 38.5 + direction * 19, y: 48, width: 8, height: 4))
                context.fill(cheek, with: .color(light.opacity(0.55)))

                let eyeX = 42.5 + direction * 10
                if appearance == .idle {
                    let eye = Path { path in
                        path.move(to: CGPoint(x: eyeX - 3, y: 43))
                        path.addQuadCurve(to: CGPoint(x: eyeX + 3, y: 43), control: CGPoint(x: eyeX, y: 47))
                    }
                    context.stroke(eye, with: .color(outline), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
                } else {
                    let height: CGFloat = appearance == .waiting ? 9 : 7
                    context.fill(Path(ellipseIn: CGRect(x: eyeX - 2.5, y: 40, width: 5, height: height)), with: .color(outline))
                    context.fill(Path(ellipseIn: CGRect(x: eyeX - 0.5, y: 41, width: 1.5, height: 1.5)), with: .color(light))
                }

                let paw = Path(ellipseIn: CGRect(x: 36 + direction * 10, y: 67, width: 13, height: 9))
                context.fill(paw, with: .color(colors.light))
                context.stroke(paw, with: .color(outline), lineWidth: 1.2)
            }

            context.fill(Path(ellipseIn: CGRect(x: 40.5, y: 49, width: 4, height: 3)), with: .color(outline))
            let mouth = Path { path in
                path.move(to: CGPoint(x: 37.5, y: 53))
                path.addQuadCurve(to: CGPoint(x: 42.5, y: 52), control: CGPoint(x: 40.5, y: 56))
                path.addQuadCurve(to: CGPoint(x: 47.5, y: 53), control: CGPoint(x: 44.5, y: 56))
            }
            context.stroke(mouth, with: .color(outline), style: StrokeStyle(lineWidth: 1.25, lineCap: .round))
        }
        .frame(width: Self.width, height: Self.height)
    }
}
