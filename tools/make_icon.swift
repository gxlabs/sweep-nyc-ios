// Draws the app icon: the street-cleaning symbol (ring, P, broom) on sign red.
// Usage: swift tools/make_icon.swift <output.png>
import AppKit

let size: CGFloat = 1024
// Opaque bitmap: app icons can't have transparency.
let ctx = CGContext(data: nil, width: Int(size), height: Int(size), bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)

// Background: sign red.
let red = CGColor(red: 0.82, green: 0.13, blue: 0.17, alpha: 1)
let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1)
ctx.setFillColor(red)
ctx.fill(CGRect(x: 0, y: 0, width: size, height: size))
let c = CGPoint(x: size / 2, y: size / 2)
let radius: CGFloat = 330

// Ring.
ctx.setStrokeColor(white)
ctx.setLineWidth(62)
ctx.strokeEllipse(in: CGRect(x: c.x - radius, y: c.y - radius, width: radius * 2, height: radius * 2))

// P.
let font = NSFont.systemFont(ofSize: 470, weight: .bold)
let p = NSAttributedString(string: "P", attributes: [.font: font, .foregroundColor: NSColor.white])
let ps = p.size()
p.draw(at: CGPoint(x: c.x - ps.width / 2 + 14, y: c.y - ps.height / 2 + 6))

// Broom: handle from upper left to lower right, head at the lower right. (Y is up here.)
ctx.saveGState()
ctx.translateBy(x: c.x, y: c.y)
ctx.rotate(by: -40 * .pi / 180)
ctx.setLineCap(.butt)
ctx.setStrokeColor(red); ctx.setLineWidth(104)
ctx.move(to: CGPoint(x: -radius * 0.98, y: 0)); ctx.addLine(to: CGPoint(x: radius * 0.52, y: 0)); ctx.strokePath()
ctx.setLineCap(.round)
ctx.setStrokeColor(white); ctx.setLineWidth(46)
ctx.move(to: CGPoint(x: -radius * 0.98, y: 0)); ctx.addLine(to: CGPoint(x: radius * 0.52, y: 0)); ctx.strokePath()
let head = CGRect(x: radius * 0.46, y: -116, width: 92, height: 232)
ctx.setStrokeColor(red); ctx.setLineWidth(36)
ctx.addPath(CGPath(roundedRect: head, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.strokePath()
ctx.setFillColor(white)
ctx.addPath(CGPath(roundedRect: head, cornerWidth: 12, cornerHeight: 12, transform: nil)); ctx.fillPath()
ctx.setStrokeColor(white); ctx.setLineWidth(24); ctx.setLineCap(.butt)
for i in 0..<5 {
    let y = head.minY + 12 + (head.height - 24) * (CGFloat(i) + 0.5) / 5
    ctx.move(to: CGPoint(x: head.maxX, y: y)); ctx.addLine(to: CGPoint(x: head.maxX + 62, y: y))
}
ctx.strokePath()
ctx.restoreGState()

let png = NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
try! png.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
