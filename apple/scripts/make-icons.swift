// Draws the app icons from the Relay mark. Run: swift scripts/make-icons.swift
import AppKit
func draw(_ px: Int, mac: Bool, to path: String) {
    let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: (mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast).rawValue)!
    let s = CGFloat(px)
    let r = mac ? CGRect(x: s * 0.098, y: s * 0.098, width: s * 0.804, height: s * 0.804) : CGRect(x: 0, y: 0, width: s, height: s)
    ctx.setFillColor(CGColor(srgbRed: 0.969, green: 0.965, blue: 0.949, alpha: 1))
    if mac { ctx.addPath(CGPath(roundedRect: r, cornerWidth: r.width * 0.225, cornerHeight: r.width * 0.225, transform: nil)); ctx.fillPath() } else { ctx.fill(r) }
    // The same 100-unit drawing as RelayMark, y down.
    ctx.translateBy(x: r.minX + r.width * 0.04, y: r.maxY); ctx.scaleBy(x: r.width / 100, y: -r.width / 100)
    ctx.setLineWidth(11); ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setStrokeColor(CGColor(srgbRed: 0.04, green: 0.04, blue: 0.04, alpha: 1))
    ctx.move(to: .init(x: 24, y: 79)); ctx.addLine(to: .init(x: 45, y: 21)); ctx.strokePath()
    ctx.setStrokeColor(CGColor(srgbRed: 0.165, green: 0.267, blue: 0.878, alpha: 1))
    ctx.move(to: .init(x: 53, y: 53)); ctx.addLine(to: .init(x: 68, y: 66)); ctx.addLine(to: .init(x: 53, y: 79)); ctx.strokePath()
    try! NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(filePath: path))
}
var images: [String] = []
for size in [16, 32, 128, 256, 512] { for scale in [1, 2] {
    draw(size * scale, mac: true, to: "RelayMac/Assets.xcassets/AppIcon.appiconset/\(size)@\(scale)x.png")
    images.append(#"{"idiom":"mac","size":"\#(size)x\#(size)","scale":"\#(scale)x","filename":"\#(size)@\#(scale)x.png"}"#)
} }
try! #"{"images":[\#(images.joined(separator: ","))],"info":{"author":"xcode","version":1}}"#.write(toFile: "RelayMac/Assets.xcassets/AppIcon.appiconset/Contents.json", atomically: true, encoding: .utf8)
draw(1024, mac: false, to: "RelayPhone/Assets.xcassets/AppIcon.appiconset/icon.png")
try! #"{"images":[{"idiom":"universal","platform":"ios","size":"1024x1024","filename":"icon.png"}],"info":{"author":"xcode","version":1}}"#.write(toFile: "RelayPhone/Assets.xcassets/AppIcon.appiconset/Contents.json", atomically: true, encoding: .utf8)
