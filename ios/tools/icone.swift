import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255, alpha: alpha)
}

func draw(dark: Bool, to path: String) {
    let size = 1024
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let ctx = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Coordenadas com origem no topo, como no desenho.
    ctx.translateBy(x: 0, y: CGFloat(size)); ctx.scaleBy(x: 1, y: -1)
    let top = dark ? color(0x10302B) : color(0x21665A)
    let bottom = dark ? color(0x050F0E) : color(0x0A302C)
    let gradient = CGGradient(colorsSpace: space, colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: size), options: [])
    let ink = dark ? color(0xE9F1EC) : color(0xFBF7EE)
    func capsule(_ rect: CGRect, _ fill: CGColor) {
        let radius = min(rect.width, rect.height) / 2
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.setFillColor(fill); ctx.fillPath()
    }
    let center: CGFloat = 512, thick: CGFloat = 58
    // Voz: três barras de onda.
    let bars: [(CGFloat, CGFloat)] = [(214, 210), (296, 392), (378, 270)]
    for (x, height) in bars {
        capsule(CGRect(x: x, y: center - height / 2, width: thick, height: height), ink)
    }
    // Texto: três linhas, a última termina num ponto laranja.
    let lines: [(CGFloat, CGFloat)] = [(398, 330), (512, 262), (626, 150)]
    for (y, width) in lines {
        capsule(CGRect(x: 484, y: y - thick / 2, width: width, height: thick), ink)
    }
    capsule(CGRect(x: 484 + 150 + 30, y: 626 - thick / 2, width: thick, height: thick), color(0xFF8A4C))
    let image = ctx.makeImage()!
    let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                      UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
}

// Uso: swift ios/tools/icone.swift ios/Nota/Assets.xcassets/AppIcon.appiconset
let folder = CommandLine.arguments[1]
draw(dark: false, to: folder + "/Nota.png")
draw(dark: true, to: folder + "/Nota-escuro.png")
