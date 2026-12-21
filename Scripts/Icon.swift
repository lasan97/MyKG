import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let space = CGColorSpaceCreateDeviceRGB()
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let size = base * scale
        let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: CGFloat(size) / 128, y: CGFloat(size) / 128)
        let rect = CGRect(x: 6, y: 6, width: 116, height: 116)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 28, cornerHeight: 28, transform: nil))
        ctx.clip()
        let colors = [CGColor(red: 0.14, green: 0.43, blue: 0.32, alpha: 1),
                      CGColor(red: 0.08, green: 0.25, blue: 0.20, alpha: 1)]
        let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 8, y: 120), end: CGPoint(x: 118, y: 5), options: [])
        let points = [CGPoint(x: 36, y: 38), CGPoint(x: 39, y: 84), CGPoint(x: 91, y: 87), CGPoint(x: 79, y: 57)]
        ctx.setStrokeColor(CGColor(red: 0.83, green: 0.94, blue: 0.77, alpha: 1))
        ctx.setLineWidth(4.4)
        for (a, b) in [(0, 1), (1, 3), (3, 2), (0, 3)] {
            ctx.move(to: points[a]); ctx.addLine(to: points[b]); ctx.strokePath()
        }
        for (i, point) in points.enumerated() {
            let diameter: CGFloat = i == 3 ? 19 : 15
            ctx.setFillColor(i == 3 ? CGColor(red: 0.97, green: 0.80, blue: 0.43, alpha: 1) : CGColor(red: 0.91, green: 0.96, blue: 0.83, alpha: 1))
            ctx.fillEllipse(in: CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2, width: diameter, height: diameter))
        }
        let name = "icon_\(base)x\(base)" + (scale == 2 ? "@2x" : "") + ".png"
        let dest = CGImageDestinationCreateWithURL(directory.appendingPathComponent(name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        precondition(CGImageDestinationFinalize(dest))
    }
}
