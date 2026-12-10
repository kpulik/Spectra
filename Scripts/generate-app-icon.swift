import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Vector source for the Spectra app icon. Regenerate from the repo root:
// xcrun swift Scripts/generate-app-icon.swift Resources/Spectra.icns [preview.png]
enum IconError: Error { case render, encode, package }

let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ opacity: CGFloat = 1) -> CGColor {
    let rgb = [16, 8, 0].map { CGFloat((hex >> $0) & 255) / 255 }
    return CGColor(colorSpace: space, components: rgb + [opacity])!
}

func gradient(_ colors: [CGColor], _ stops: [CGFloat]? = nil) -> CGGradient {
    CGGradient(colorsSpace: space, colors: colors as CFArray, locations: stops)!
}

func render(_ size: Int) throws -> CGImage {
    guard let c = CGContext(data: nil, width: size, height: size,
                            bitsPerComponent: 8, bytesPerRow: size * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
        throw IconError.render
    }
    let scale = CGFloat(size) / 1024
    c.translateBy(x: 0, y: CGFloat(size))
    c.scaleBy(x: scale, y: -scale)

    let tile = CGPath(roundedRect: CGRect(x: 96, y: 96, width: 832, height: 832),
                      cornerWidth: 190, cornerHeight: 190, transform: nil)
    c.saveGState()
    c.addPath(tile)
    c.clip()
    c.drawLinearGradient(gradient([color(0x292744), color(0x10172a), color(0x090e1c)],
                                 [0, 0.58, 1]),
                         start: CGPoint(x: 146, y: 90), end: CGPoint(x: 810, y: 930),
                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.drawRadialGradient(gradient([color(0x515e9d, 0.26), color(0x515e9d, 0)]),
                         startCenter: CGPoint(x: 265, y: 138), startRadius: 0,
                         endCenter: CGPoint(x: 265, y: 138), endRadius: 640,
                         options: [.drawsAfterEndLocation])

    // Three soft guides suggest a graph without competing with the signal.
    c.setStrokeColor(color(0xaec5ed, 0.13))
    c.setLineWidth(5)
    c.setLineCap(.round)
    for y in [CGFloat(349), 508, 667] {
        c.move(to: CGPoint(x: 247, y: y))
        c.addLine(to: CGPoint(x: 777, y: y))
        c.strokePath()
    }

    let pulse = CGMutablePath()
    pulse.move(to: CGPoint(x: 251, y: 578))
    pulse.addLine(to: CGPoint(x: 366, y: 578))
    pulse.addLine(to: CGPoint(x: 451, y: 383))
    pulse.addLine(to: CGPoint(x: 548, y: 668))
    pulse.addLine(to: CGPoint(x: 639, y: 445))
    pulse.addLine(to: CGPoint(x: 689, y: 548))
    pulse.addLine(to: CGPoint(x: 773, y: 548))

    // A wide edge makes the waveform readable at 16 px in the Dock.
    c.saveGState()
    c.setLineWidth(82)
    c.setLineCap(.round)
    c.setLineJoin(.round)
    c.setStrokeColor(color(0x0a0e20, 0.6))
    c.addPath(pulse)
    c.strokePath()
    c.addPath(pulse.copy(strokingWithWidth: 59, lineCap: .round,
                         lineJoin: .round, miterLimit: 2))
    c.clip()
    c.drawLinearGradient(gradient([color(0x74f2eb), color(0x8bc7ff), color(0xccadff)],
                                 [0, 0.56, 1]),
                         start: CGPoint(x: 224, y: 520), end: CGPoint(x: 798, y: 520),
                         options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    c.restoreGState()
    c.restoreGState()

    let rim = CGPath(roundedRect: CGRect(x: 99, y: 99, width: 826, height: 826),
                     cornerWidth: 187, cornerHeight: 187, transform: nil)
    c.setStrokeColor(color(0xb6bfef, 0.28))
    c.setLineWidth(5)
    c.addPath(rim)
    c.strokePath()

    guard let image = c.makeImage() else { throw IconError.render }
    return image
}

func writePNG(_ image: CGImage, to url: URL) throws {
    guard let output = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil) else {
        throw IconError.encode
    }
    CGImageDestinationAddImage(output, image, nil)
    guard CGImageDestinationFinalize(output) else { throw IconError.encode }
}

guard (2...3).contains(CommandLine.arguments.count) else {
    fputs("Usage: xcrun swift Scripts/generate-app-icon.swift output.icns [preview.png]\n", stderr)
    exit(2)
}
let manager = FileManager.default
let icon = URL(fileURLWithPath: CommandLine.arguments[1])
let scratch = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
let iconset = scratch.appendingPathComponent("Spectra.iconset", isDirectory: true)
try manager.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? manager.removeItem(at: scratch) }

for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let suffix = scale == 2 ? "@2x" : ""
        let file = "icon_\(points)x\(points)\(suffix).png"
        try writePNG(render(points * scale), to: iconset.appendingPathComponent(file))
    }
}
let pack = Process()
pack.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
pack.arguments = ["-c", "icns", "-o", icon.path, iconset.path]
try pack.run()
pack.waitUntilExit()
guard pack.terminationStatus == 0 else { throw IconError.package }
if CommandLine.arguments.count == 3 {
    try writePNG(render(256), to: URL(fileURLWithPath: CommandLine.arguments[2]))
}
