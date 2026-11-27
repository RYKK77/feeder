// Renders the app icon (same artwork as the Android launcher icon,
// FeederAndroid/res/drawable/ic_paw.xml) into a macOS .iconset folder.
// Usage: swift make_icon.swift <output.iconset>
import AppKit

// Paths copied from ic_paw.xml; viewBox padded so the circle sits on the macOS icon grid.
let svg = ##"""
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="-4 -4 56 56">
<path fill="#C8601F" d="M24,0a24,24 0 1,0 0.001,0z"/>
<path fill="#FFFFFF" d="M24,24c-5,0 -10,5.5 -10,9.5c0,3 2.5,4.5 5,4.5c2,0 3.2,-1 5,-1s3,1 5,1c2.5,0 5,-1.5 5,-4.5c0,-4 -5,-9.5 -10,-9.5z"/>
<path fill="#FFFFFF" d="M15,21.5a3.2,4 0 1,0 0.001,0z M33,21.5a3.2,4 0 1,0 0.001,0z M20,12.5a3.4,4.3 0 1,0 0.001,0z M28,12.5a3.4,4.3 0 1,0 0.001,0z"/>
</svg>
"""##

guard CommandLine.arguments.count > 1, let image = NSImage(data: Data(svg.utf8)) else {
    FileHandle.standardError.write(Data("usage: swift make_icon.swift <output.iconset>\n".utf8))
    exit(1)
}
let out = CommandLine.arguments[1]
try FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

let sizes: [(String, Int)] = [
    ("icon_16x16", 16), ("icon_16x16@2x", 32), ("icon_32x32", 32), ("icon_32x32@2x", 64),
    ("icon_128x128", 128), ("icon_128x128@2x", 256), ("icon_256x256", 256), ("icon_256x256@2x", 512),
    ("icon_512x512", 512), ("icon_512x512@2x", 1024),
]
for (name, px) in sizes {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: px, height: px)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: px, height: px))
    NSGraphicsContext.restoreGraphicsState()
    try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
