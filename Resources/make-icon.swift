import AppKit

// 生成 1024x1024 应用图标：深色圆角矩形 + 发光灯泡
// 用法：swiftc make-icon.swift -o make-icon && ./make-icon <输出.png>

let size: CGFloat = 1024
guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil,
                                 pixelsWide: Int(size), pixelsHigh: Int(size),
                                 bitsPerSample: 8, samplesPerPixel: 4,
                                 hasAlpha: true, isPlanar: false,
                                 colorSpaceName: .deviceRGB,
                                 bytesPerRow: 0, bitsPerPixel: 0) else {
    fatalError("无法创建位图")
}

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

NSColor.clear.setFill()
NSRect(x: 0, y: 0, width: size, height: size).fill()

// macOS 图标规范的圆角矩形（824/1024，含边距）
let iconRect = NSRect(x: 100, y: 100, width: 824, height: 824)
let path = NSBezierPath(roundedRect: iconRect, xRadius: 185, yRadius: 185)
NSGraphicsContext.saveGraphicsState()
path.addClip()
let gradient = NSGradient(colors: [
    NSColor(calibratedRed: 0.18, green: 0.18, blue: 0.25, alpha: 1),
    NSColor(calibratedRed: 0.07, green: 0.07, blue: 0.11, alpha: 1),
])!
gradient.draw(in: iconRect, angle: -90)
NSGraphicsContext.restoreGraphicsState()

// 灯泡符号（暖黄色 + 光晕）
let palette = NSImage.SymbolConfiguration(paletteColors: [
    NSColor(calibratedRed: 1.0, green: 0.86, blue: 0.45, alpha: 1),
])
let config = NSImage.SymbolConfiguration(pointSize: 500, weight: .medium).applying(palette)
guard let symbol = NSImage(systemSymbolName: "lightbulb.fill", accessibilityDescription: nil)?
    .withSymbolConfiguration(config) else {
    fatalError("无法加载 SF Symbol")
}
let symSize = symbol.size
let rect = NSRect(x: (size - symSize.width) / 2,
                  y: (size - symSize.height) / 2 + 10,
                  width: symSize.width, height: symSize.height)

NSGraphicsContext.saveGraphicsState()
let glow = NSShadow()
glow.shadowColor = NSColor(calibratedRed: 1.0, green: 0.8, blue: 0.3, alpha: 0.9)
glow.shadowBlurRadius = 70
glow.shadowOffset = .zero
glow.set()
symbol.draw(in: rect)
NSGraphicsContext.restoreGraphicsState()
symbol.draw(in: rect)

NSGraphicsContext.restoreGraphicsState()

guard let data = rep.representation(using: .png, properties: [:]) else {
    fatalError("PNG 编码失败")
}
let output = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon-1024.png"
try data.write(to: URL(fileURLWithPath: output))
print("已生成：\(output)")
