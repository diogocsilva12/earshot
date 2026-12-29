// Turns assets/logo.svg into assets/logo.png and assets/AppIcon.icns. Run: swift scripts/make-icon.swift
import AppKit

let assets = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "assets")
guard let logo = NSImage(contentsOf: assets.appending(path: "logo.svg")) else { fatalError("assets/logo.svg cannot be read") }

func png(_ size: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    logo.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
    NSGraphicsContext.current?.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])!
}

let iconset = FileManager.default.temporaryDirectory.appending(path: "Earshot-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
for size in [16, 32, 128, 256, 512] {
    try png(size).write(to: iconset.appending(path: "icon_\(size)x\(size).png"))
    try png(size * 2).write(to: iconset.appending(path: "icon_\(size)x\(size)@2x.png"))
}
try png(512).write(to: assets.appending(path: "logo.png"))
let iconutil = try Process.run(URL(filePath: "/usr/bin/iconutil"), arguments: ["-c", "icns", iconset.path(), "-o", assets.appending(path: "AppIcon.icns").path()])
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
