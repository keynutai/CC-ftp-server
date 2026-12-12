// kFTP 앱 아이콘 생성 스크립트
// 사용법: swift Scripts/make_icon.swift <출력 PNG 경로>
// 1024x1024 PNG를 만든다. 파란 그라데이션 둥근 사각형 + 흰 폴더 + 위/아래 화살표.

import AppKit

guard CommandLine.arguments.count > 1 else {
    print("usage: swift make_icon.swift <output.png>")
    exit(1)
}
let outputPath = CommandLine.arguments[1]
let canvas: CGFloat = 1024

guard let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(canvas), pixelsHigh: Int(canvas),
    bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
    colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
) else { exit(1) }

NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// macOS 아이콘 그리드: 1024 캔버스 안에 824 크기 둥근 사각형
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)

// 그림자
NSGraphicsContext.saveGraphicsState()
let shadow = NSShadow()
shadow.shadowColor = NSColor.black.withAlphaComponent(0.28)
shadow.shadowOffset = NSSize(width: 0, height: -10)
shadow.shadowBlurRadius = 24
shadow.set()
NSColor.white.setFill()
tilePath.fill()
NSGraphicsContext.restoreGraphicsState()

// 배경 그라데이션 (위: 밝은 파랑 → 아래: 진한 파랑)
let top = NSColor(srgbRed: 0.27, green: 0.68, blue: 1.00, alpha: 1)
let bottom = NSColor(srgbRed: 0.09, green: 0.33, blue: 0.86, alpha: 1)
NSGradient(starting: top, ending: bottom)!.draw(in: tilePath, angle: -90)

/// SF Symbol을 지정한 색과 크기로, 중심 좌표에 그린다.
func drawSymbol(_ name: String, pointSize: CGFloat, weight: NSFont.Weight, color: NSColor, center: NSPoint) {
    let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
    guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else { return }
    let size = image.size
    let rect = NSRect(x: center.x - size.width / 2, y: center.y - size.height / 2,
                      width: size.width, height: size.height)
    image.draw(in: rect)
}

// 흰 폴더
drawSymbol("folder.fill", pointSize: 430, weight: .regular, color: .white,
           center: NSPoint(x: 512, y: 512))

// 폴더 안의 위/아래 화살표 (전송)
drawSymbol("arrow.up.arrow.down", pointSize: 190, weight: .bold, color: bottom,
           center: NSPoint(x: 512, y: 478))

NSGraphicsContext.restoreGraphicsState()

guard let png = rep.representation(using: .png, properties: [:]) else { exit(1) }
try png.write(to: URL(fileURLWithPath: outputPath))
print("saved \(outputPath)")
