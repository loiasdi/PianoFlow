import Metal
import CoreVideo
import CoreText
import CoreGraphics
import Foundation

struct FlowError: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

final class Plan: Decodable, Identifiable, Sendable {
    struct Note: Decodable, Identifiable {
        let pitch, hand, velocity, tick: Int
        let finger: Int?
        let at, sound: Double
        var id: String { "\(tick)-\(pitch)" }
    }
    struct Track: Decodable, Identifiable {
        let index: Int
        let name: String
        var id: Int { index }
    }
    let fps, frames, posterFrame: Int
    let start, duration, clipEnd: Double
    let python, numpy, mode: String
    let warnings: [String]
    let tracks: [Track]
    let systems: [MusicSystem]
    let bpm: Int
    let meter: String
    let notes: [Note]
    var seconds: Double { Double(frames) / Double(fps) }
    static func load(_ resources: URL, file: URL, split: Int, fps: Int, start: Double, track: Int, length: Double = Settings.fullLength) throws -> Plan {
        var error: NSError?
        guard PFStart(resources.path, &error),
              let bytes = PFPlan(file.path, Int32(split), Int32(fps), start, Int32(track), length, &error)
        else { throw error ?? FlowError("无法启动指法引擎。") }
        return try JSONDecoder().decode(Plan.self, from: bytes)
    }
}

// One grayscale strip per renderer, never a text layout pass per frame.
// Tile order matches keyLegend in piano.metal: C...B, octaves 1...8, sharp.
private func makeKeyNames(on device: MTLDevice) throws -> MTLTexture {
    let side = 18, width = side * 16
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .r8Unorm, width: width, height: side, mipmapped: false)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor),
          let ctx = CGContext(data: nil, width: width, height: side, bitsPerComponent: 8,
                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                              bitmapInfo: CGImageAlphaInfo.none.rawValue), let pixels = ctx.data
    else { throw FlowError("无法创建琴键音名纹理。") }
    ctx.setFillColor(gray: 1, alpha: 1)
    let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, 24, nil)
    let size = CGFloat(side)
    for (i, code) in "CDEFGAB12345678".utf16.enumerated() {
        var character = code, glyph = CGGlyph()
        guard CTFontGetGlyphsForCharacters(font, &character, &glyph, 1),
              let path = CTFontCreatePathForGlyph(font, glyph, nil)
        else { throw FlowError("缺少琴键音名字形。") }
        let box = path.boundingBoxOfPath
        ctx.saveGState()
        ctx.translateBy(x: (CGFloat(i) + 0.5) * size, y: size / 2)
        ctx.scaleBy(x: (size - 2) / max(box.width, box.height * 0.8), y: (size - 2) / box.height)
        ctx.translateBy(x: -box.midX, y: -box.midY)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }
    // Bold ♯ at small sizes, independent of the score font.
    ctx.translateBy(x: 15 * size, y: 0)
    ctx.setStrokeColor(gray: 1, alpha: 1)
    ctx.setLineWidth(2.6)
    for x in [6.0, 12.0] {
        ctx.move(to: CGPoint(x: x, y: 1))
        ctx.addLine(to: CGPoint(x: x, y: 17))
    }
    for y in [4.0, 11.0] {
        ctx.move(to: CGPoint(x: 1, y: y))
        ctx.addLine(to: CGPoint(x: 17, y: y + 3))
    }
    ctx.strokePath()
    ctx.flush()
    texture.replace(region: MTLRegionMake2D(0, 0, width, side), mipmapLevel: 0,
                    withBytes: pixels, bytesPerRow: ctx.bytesPerRow)
    return texture
}

// A slot is reused only after its previous command has finished. Both passes
// are submitted to one command queue, so the private attachments are ordered.
final class FrameRenderer {
    let width: Int, height: Int
    private let queue: MTLCommandQueue
    private let indices: MTLBuffer
    private let atlas: ScoreAtlas
    private let keyNames: MTLTexture?
    private let params, meshes: [MTLBuffer]
    private let geometry, depth: MTLTexture
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let draw: MTLComputePipelineState
    private let cache: CVMetalTextureCache

    init(resources: URL, portrait: Bool, systems: [MusicSystem],
         showKeyNames: Bool = false) throws {
        let w = portrait ? 720 : 1280, h = portrait ? 1280 : 720
        width = w; height = h
        guard let device = MTLCreateSystemDefaultDevice(), let q = device.makeCommandQueue()
        else { throw FlowError("此设备无法使用 Metal。") }
        queue = q
        let lib = try device.makeLibrary(URL: resources.appendingPathComponent("default.metallib"))
        let rp = MTLRenderPipelineDescriptor()
        rp.vertexFunction = lib.makeFunction(name: "transform")
        rp.fragmentFunction = lib.makeFunction(name: "surface")
        rp.colorAttachments[0].pixelFormat = .rgba16Float
        rp.depthAttachmentPixelFormat = .depth32Float
        pipeline = try device.makeRenderPipelineState(descriptor: rp)
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .less; ds.isDepthWriteEnabled = true
        guard let fn = lib.makeFunction(name: "draw"), let state = device.makeDepthStencilState(descriptor: ds)
        else { throw FlowError("渲染器初始化失败。") }
        draw = try device.makeComputePipelineState(function: fn)
        depthState = state
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: w, height: h, mipmapped: false)
            d.usage = usage; d.storageMode = .private
            guard let t = device.makeTexture(descriptor: d) else { throw FlowError("纹理空间不足。") }
            return t
        }
        geometry = try texture(.rgba16Float, [.renderTarget, .shaderRead])
        depth = try texture(.depth32Float, .renderTarget)
        func buffer(_ bytes: Int) throws -> MTLBuffer {
            guard let b = device.makeBuffer(length: bytes, options: .storageModeShared)
            else { throw FlowError("缓冲区空间不足。") }
            return b
        }
        params = try [buffer(32768), buffer(32768)]
        meshes = try [buffer(40018 * 32), buffer(40018 * 32)]
        keyNames = showKeyNames ? try makeKeyNames(on: device) : nil
        atlas = ScoreAtlas(systems: MusicSystem.available ? systems : [], width: w, height: h)
        let data = try Data(contentsOf: resources.appendingPathComponent("app/hand.idx"))
        guard data.count == 958464 else { throw FlowError("手模索引不兼容。") }
        indices = try buffer(data.count)
        data.copyBytes(to: indices.contents().assumingMemoryBound(to: UInt8.self), count: data.count)
        var result: CVMetalTextureCache?
        guard CVMetalTextureCacheCreate(nil, nil, device, nil, &result) == kCVReturnSuccess, let result
        else { throw FlowError("无法初始化视频纹理。") }
        cache = result
    }

    func flushUnusedTextures() {
        CVMetalTextureCacheFlush(cache, 0)
    }

    struct Pending {
        let frame: Int
        let image: CVPixelBuffer
        let view: CVMetalTexture
        let command: MTLCommandBuffer
        func finish() throws {
            withExtendedLifetime(view) { command.waitUntilCompleted() }
            if let error = command.error { throw error }
        }
    }

    func submit(frame k: Int, style: Int, pixel: CVPixelBuffer,
                check: () throws -> Void) throws -> Pending {
        try check()
        let p = params[k % 2], v = meshes[k % 2]
        var error: NSError?
        guard PFFrame(Int32(k), Int32(width), Int32(height), Int32(style), atlas.enabled,
                    p.contents(), p.length, v.contents(), v.length, &error)
        else { throw error ?? FlowError("无法读取帧。") }
        let sheet = try atlas.buffer(for: k, on: queue.device)
        var wrapper: CVMetalTexture?
        let attrs = [kCVMetalTextureUsage: MTLTextureUsage.shaderWrite.rawValue] as CFDictionary
        guard CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixel, attrs, .bgra8Unorm,
                width, height, 0, &wrapper) == kCVReturnSuccess,
              let wrapper, let dst = CVMetalTextureGetTexture(wrapper), let cmd = queue.makeCommandBuffer()
        else { throw FlowError("无法绑定视频帧。") }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = geometry
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0, 0, 0, 0)
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.storeAction = .dontCare
        pass.depthAttachment.clearDepth = 1
        guard let re = cmd.makeRenderCommandEncoder(descriptor: pass) else { throw FlowError("几何渲染失败。") }
        re.setRenderPipelineState(pipeline)
        re.setDepthStencilState(depthState)
        re.setVertexBuffer(v, offset: 0, index: 0)
        re.setVertexBuffer(p, offset: 0, index: 1)
        re.drawIndexedPrimitives(type: .triangle, indexCount: indices.length / 4, indexType: .uint32,
                                 indexBuffer: indices, indexBufferOffset: 0)
        re.endEncoding()
        guard let en = cmd.makeComputeCommandEncoder() else { throw FlowError("光效渲染失败。") }
        en.setComputePipelineState(draw)
        en.setBuffer(p, offset: 0, index: 0)
        en.setBuffer(sheet, offset: 0, index: 2)
        en.setTexture(geometry, index: 0)
        en.setTexture(dst, index: 1)
        en.setTexture(keyNames, index: 2)
        en.dispatchThreadgroups(MTLSize(width: (width+15)/16, height: (height+7)/8, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 16, height: 8, depth: 1))
        en.endEncoding()
        try check()
        cmd.commit()
        return Pending(frame: k, image: pixel, view: wrapper, command: cmd)
    }
}
