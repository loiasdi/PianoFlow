import CoreGraphics
import CoreText
import Foundation
import Metal

/// Positions are in staff spaces, from the top left. No global font registration.
struct MusicSystem: Decodable {
    let at: [Double]
    let meter: [String]
    let bpm: [Int]
    let turnFrame: Int
    let width, height: Double
    let marks: [[Double]]

    private static let paths: [Int: CGPath] = {
        let url = Bundle.main.bundleURL.appendingPathComponent("Bravura.otf")
        guard let source = CGDataProvider(url: url as CFURL), let face = CGFont(source) else { return [:] }
        let font = CTFontCreateWithGraphicsFont(face, 4, nil, nil)
        var table = [Int: CGPath]()
        for range in [0xE050...0xE062, 0xE080...0xE089, 0xE0A2...0xE0A4,
                      0xE1E7...0xE1E7, 0xE240...0xE247, 0xE260...0xE262, 0xE4E3...0xE4E9] {
            for code in range {
                var character = UniChar(code), glyph = CGGlyph()
                var flip = CGAffineTransform(scaleX: 1, y: -1)
                if CTFontGetGlyphsForCharacters(font, &character, &glyph, 1) {
                    table[code] = CTFontCreatePathForGlyph(font, glyph, &flip)
                }
            }
        }
        return table
    }()

    static var available: Bool { paths[0xE050] != nil && paths[0xE0A4] != nil }

    func draw(in ctx: CGContext, rect: CGRect, pixelFloor: CGFloat = 0) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.translateBy(x: rect.minX, y: rect.minY)
        ctx.scaleBy(x: rect.width / width, y: rect.height / height)
        for mark in marks {
            if mark.count == 5 {
                let w = max(mark[3], pixelFloor * width / rect.width)
                let h = max(mark[4], pixelFloor * height / rect.height)
                ctx.fill(CGRect(x: mark[1] - (w - mark[3]) / 2, y: mark[2] - (h - mark[4]) / 2,
                                width: w, height: h))
            } else if mark.count == 3, let path = Self.paths[Int(mark[0])] {
                ctx.saveGState()
                ctx.translateBy(x: mark[1], y: mark[2])
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }
        }
    }
}

/// The shader reads two consecutive W*H grayscale planes during a page wipe.
/// Never overwrite a pair still in use by an in-flight command buffer.
final class ScoreAtlas {
    private let systems: [MusicSystem]
    private let width, height: Int
    private var current = -1
    private var cached: MTLBuffer?
    var enabled: Bool { !systems.isEmpty }

    init(systems: [MusicSystem], width: Int, height: Int) {
        self.systems = systems
        self.width = width; self.height = height
    }

    func buffer(for frame: Int, on device: MTLDevice) throws -> MTLBuffer {
        // Exactly the frame used by Python for the note highlights, even
        // when a clip starts midway through the song.
        let page = systems.lastIndex { $0.turnFrame <= frame } ?? 0
        if current == page, let cached { return cached }
        let plane = width * height
        guard let buffer = device.makeBuffer(length: enabled ? 2 * plane : 16, options: .storageModeShared)
        else { throw FlowError("无法分配乐谱纹理。") }
        if enabled {
            let w = Double(width), h = Double(width) * 0.5625
            let rect = CGRect(x: w * 0.041, y: h * 0.053, width: w * 0.918, height: h * 0.332)
            for offset in 0...1 {
                let ptr = buffer.contents().advanced(by: offset * plane)
                if offset == 0, current + 1 == page, let cached {
                    memcpy(ptr, cached.contents().advanced(by: plane), plane)
                } else if page + offset >= systems.count {
                    memcpy(ptr, buffer.contents(), plane)
                } else {
                    guard let context = CGContext(data: ptr, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                            bitmapInfo: CGImageAlphaInfo.none.rawValue)
                    else { throw FlowError("无法绘制乐谱。") }
                    // Core Graphics' default origin is bottom left; Metal samples row zero at the top.
                    context.translateBy(x: 0, y: Double(height))
                    context.scaleBy(x: 1, y: -1)
                    context.setFillColor(gray: 1, alpha: 1)
                    systems[page + offset].draw(in: context, rect: rect, pixelFloor: 0.95)
                    context.flush()
                }
            }
        }
        current = page
        cached = buffer
        return buffer
    }
}
