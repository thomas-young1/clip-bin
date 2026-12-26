import AppKit
let out = CommandLine.arguments[1]
for (n, px) in [("16x16",16),("16x16@2x",32),("32x32",32),("32x32@2x",64),("128x128",128),("128x128@2x",256),("256x256",256),("256x256@2x",512),("512x512",512),("512x512@2x",1024)] {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let k = CGFloat(px) / 1024
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rad: CGFloat) -> NSBezierPath {
        NSBezierPath(roundedRect: NSRect(x: x*k, y: y*k, width: w*k, height: h*k), xRadius: rad*k, yRadius: rad*k)
    }
    NSGradient(starting: NSColor(white: 0.24, alpha: 1), ending: NSColor(white: 0.10, alpha: 1))!.draw(in: box(100,100,824,824,186), angle: -90)
    // Three clips on a timeline with a playhead.
    NSColor(red: 0.36, green: 0.62, blue: 0.86, alpha: 1).setFill(); box(220,590,360,116,26).fill()
    NSColor(red: 0.93, green: 0.69, blue: 0.36, alpha: 1).setFill(); box(390,454,414,116,26).fill()
    NSColor(red: 0.45, green: 0.75, blue: 0.56, alpha: 1).setFill(); box(220,318,300,116,26).fill()
    NSColor.white.setFill(); box(604,250,16,524,8).fill(); box(576,742,72,56,16).fill()
    NSGraphicsContext.restoreGraphicsState()
    try! r.representation(using: .png, properties: [:])!.write(to: URL(filePath: "\(out)/icon_\(n).png"))
}
