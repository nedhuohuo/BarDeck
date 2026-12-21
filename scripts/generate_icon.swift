import AppKit
import CoreGraphics
import Foundation

guard CommandLine.arguments.count >= 2 else {
    fputs("Usage: swift generate_icon.swift <output.icns>\n", stderr)
    exit(1)
}

let outputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("bardeck-iconset-\(UUID().uuidString)", isDirectory: true)
let iconsetURL = tempDir.appendingPathComponent("AppIcon.iconset", isDirectory: true)

defer {
    try? FileManager.default.removeItem(at: tempDir)
}

do {
    try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)
} catch {
    fputs("Failed to create iconset directory: \(error)\n", stderr)
    exit(1)
}

let sizes: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

func renderIconPNG(size: Int, to url: URL) -> Bool {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else {
        return false
    }

    guard let context = NSGraphicsContext(bitmapImageRep: rep) else {
        return false
    }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context

    let s = CGFloat(size)
    let cg = context.cgContext
    cg.setAllowsAntialiasing(true)
    cg.setShouldAntialias(true)

    // macOS 规范圆角矩形底板（留白边距约 9%）
    let inset = s * 0.09
    let boardRect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let cornerRadius = boardRect.width * 0.225
    let boardPath = NSBezierPath(roundedRect: boardRect, xRadius: cornerRadius, yRadius: cornerRadius)

    // 柔和银灰单色渐变，贴近系统原生工具气质
    if let gradient = NSGradient(
        starting: NSColor(calibratedWhite: 0.96, alpha: 1.0),
        ending: NSColor(calibratedWhite: 0.84, alpha: 1.0)
    ) {
        gradient.draw(in: boardPath, angle: -90)
    }

    // 细微外描边
    NSColor(calibratedWhite: 0.0, alpha: 0.12).setStroke()
    boardPath.lineWidth = max(1.0, s * 0.01)
    boardPath.stroke()

    // 顶部主菜单栏条
    let innerPadding = boardRect.width * 0.14
    let topBarHeight = boardRect.height * 0.18
    let topBarY = boardRect.maxY - innerPadding - topBarHeight
    let topBarRect = CGRect(
        x: boardRect.minX + innerPadding,
        y: topBarY,
        width: boardRect.width - innerPadding * 2,
        height: topBarHeight
    )
    let topBarPath = NSBezierPath(
        roundedRect: topBarRect,
        xRadius: topBarHeight * 0.38,
        yRadius: topBarHeight * 0.38
    )
    NSColor(calibratedWhite: 0.14, alpha: 0.92).setFill()
    topBarPath.fill()

    // 顶部菜单栏内右侧 3 个小状态点
    let dotDiameter = topBarHeight * 0.36
    let dotY = topBarRect.midY - dotDiameter / 2
    let dotSpacing = dotDiameter * 0.7
    for idx in 0..<3 {
        let dotX = topBarRect.maxX - dotDiameter * 1.4 - CGFloat(idx) * (dotDiameter + dotSpacing)
        let dotRect = CGRect(x: dotX, y: dotY, width: dotDiameter, height: dotDiameter)
        NSColor(calibratedWhite: idx == 2 ? 0.62 : 0.96, alpha: 1.0).setFill()
        NSBezierPath(ovalIn: dotRect).fill()
    }

    // 下方二级悬浮条卡片
    let deckGap = boardRect.height * 0.08
    let deckHeight = boardRect.height * 0.38
    let deckRect = CGRect(
        x: topBarRect.minX,
        y: topBarY - deckGap - deckHeight,
        width: topBarRect.width,
        height: deckHeight
    )
    let deckPath = NSBezierPath(
        roundedRect: deckRect,
        xRadius: deckHeight * 0.24,
        yRadius: deckHeight * 0.24
    )
    NSColor(calibratedWhite: 1.0, alpha: 0.92).setFill()
    deckPath.fill()
    NSColor(calibratedWhite: 0.12, alpha: 0.16).setStroke()
    deckPath.lineWidth = max(1.0, s * 0.012)
    deckPath.stroke()

    // 二级悬浮条内 4 个对称圆角小图标槽位
    let slotCount = 4
    let slotPaddingX = deckRect.width * 0.09
    let slotGap = deckRect.width * 0.055
    let totalSlotWidth = deckRect.width - slotPaddingX * 2 - slotGap * CGFloat(slotCount - 1)
    let slotSize = min(totalSlotWidth / CGFloat(slotCount), deckRect.height * 0.50)
    let rowWidth = slotSize * CGFloat(slotCount) + slotGap * CGFloat(slotCount - 1)
    let startX = deckRect.midX - rowWidth / 2
    let slotY = deckRect.midY - slotSize / 2

    for idx in 0..<slotCount {
        let slotRect = CGRect(
            x: startX + CGFloat(idx) * (slotSize + slotGap),
            y: slotY,
            width: slotSize,
            height: slotSize
        )
        let slotPath = NSBezierPath(
            roundedRect: slotRect,
            xRadius: slotSize * 0.28,
            yRadius: slotSize * 0.28
        )
        NSColor(calibratedWhite: idx == 0 ? 0.16 : 0.26, alpha: idx == 0 ? 0.92 : 0.72).setFill()
        slotPath.fill()
    }

    NSGraphicsContext.restoreGraphicsState()

    guard let pngData = rep.representation(using: .png, properties: [:]) else {
        return false
    }
    do {
        try pngData.write(to: url, options: .atomic)
        return true
    } catch {
        return false
    }
}

for entry in sizes {
    let target = iconsetURL.appendingPathComponent(entry.name)
    if !renderIconPNG(size: entry.px, to: target) {
        fputs("Failed to render \(entry.name)\n", stderr)
        exit(1)
    }
}

let parentDir = outputURL.deletingLastPathComponent()
do {
    try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
} catch {
    fputs("Failed to create parent dir: \(error)\n", stderr)
    exit(1)
}

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", iconsetURL.path, "-o", outputURL.path]

do {
    try proc.run()
    proc.waitUntilExit()
} catch {
    fputs("Failed to run iconutil: \(error)\n", stderr)
    exit(1)
}

if proc.terminationStatus != 0 {
    fputs("iconutil exited with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
