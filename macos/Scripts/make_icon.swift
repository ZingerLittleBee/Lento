import AppKit

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write(Data("usage: make_icon.swift <output.iconset>\n".utf8))
    exit(2)
}

let output = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

func render(_ pixels: Int) -> Data? {
    guard let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pixels,
        pixelsHigh: pixels,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ), let graphics = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }

    let context = graphics.cgContext
    let size = CGFloat(pixels)
    let unit = size / 1024
    context.clear(CGRect(x: 0, y: 0, width: size, height: size))

    let plate = CGRect(x: 100 * unit, y: 100 * unit, width: 824 * unit, height: 824 * unit)
    let platePath = CGPath(roundedRect: plate, cornerWidth: 186 * unit, cornerHeight: 186 * unit, transform: nil)
    context.saveGState()
    context.setShadow(
        offset: CGSize(width: 0, height: -10 * unit),
        blur: 24 * unit,
        color: CGColor(gray: 0, alpha: 0.28)
    )
    context.addPath(platePath)
    context.setFillColor(CGColor(srgbRed: 0.09, green: 0.098, blue: 0.11, alpha: 1))
    context.fillPath()
    context.restoreGState()

    context.saveGState()
    context.addPath(platePath)
    context.clip()
    let colors = [
        CGColor(srgbRed: 0.16, green: 0.17, blue: 0.19, alpha: 1),
        CGColor(srgbRed: 0.075, green: 0.082, blue: 0.094, alpha: 1)
    ] as CFArray
    if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors, locations: [0, 1]) {
        context.drawLinearGradient(
            gradient,
            start: CGPoint(x: plate.midX, y: plate.maxY),
            end: CGPoint(x: plate.midX, y: plate.minY),
            options: []
        )
    }
    context.restoreGState()

    let heights: [CGFloat] = [0.3, 0.62, 1, 0.5, 0.78, 0.36, 0.2]
    let barWidth = 52 * unit
    let gap = 38 * unit
    let total = CGFloat(heights.count) * barWidth + CGFloat(heights.count - 1) * gap
    var x = plate.midX - total / 2
    context.setFillColor(CGColor(srgbRed: 0.961, green: 0.529, blue: 0.122, alpha: 1))
    for height in heights {
        let barHeight = 440 * unit * height
        let bar = CGRect(x: x, y: plate.midY - barHeight / 2, width: barWidth, height: barHeight)
        context.addPath(CGPath(roundedRect: bar, cornerWidth: barWidth / 2, cornerHeight: barWidth / 2, transform: nil))
        context.fillPath()
        x += barWidth + gap
    }

    return bitmap.representation(using: .png, properties: [:])
}

let variants: [(name: String, pixels: Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32),
    ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256),
    ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024)
]

for variant in variants {
    guard let data = render(variant.pixels) else {
        FileHandle.standardError.write(Data("failed to render \(variant.name)\n".utf8))
        exit(1)
    }
    try data.write(to: output.appendingPathComponent("\(variant.name).png"))
}
