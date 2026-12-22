import Foundation
import Metal
import MetalKit
import SwiftUI

struct FramebufferStats {
    let width: Int
    let height: Int
    let fps: Int
    let updates: Int
}

final class MetalFramebuffer {
    private let lock = NSLock()
    private var stagingBGRA = Data()
    private var width: Int = 0
    private var height: Int = 0
    private var dirtyRect: (x: Int, y: Int, w: Int, h: Int)? = nil
    private var fullDirty: Bool = false

    private var cursorPixels = Data()
    private var cursorW: Int = 0
    private var cursorH: Int = 0
    private var cursorHotX: Int = 0
    private var cursorHotY: Int = 0
    private var cursorX: Int = 0
    private var cursorY: Int = 0
    private var cursorVisible: Bool = false
    private var cursorImageDirty: Bool = false

    private var updatesThisSec: Int = 0
    private var presentedThisSec: Int = 0
    private var totalUpdates: Int = 0

    func resize(width newW: Int, height newH: Int) {
        guard newW > 0, newH > 0 else { return }
        lock.lock()
        width = newW
        height = newH
        stagingBGRA = Data(count: newW * newH * 4)
        fullDirty = true
        dirtyRect = (0, 0, newW, newH)
        lock.unlock()
    }

    func updateRegion(bgraData: UnsafePointer<UInt8>, fullWidth: Int, fullHeight: Int,
                      stride: Int, x: Int, y: Int, w: Int, h: Int) {
        guard fullWidth > 0, fullHeight > 0, w > 0, h > 0 else { return }
        lock.lock()
        if width != fullWidth || height != fullHeight || stagingBGRA.count != fullWidth * fullHeight * 4 {
            width = fullWidth
            height = fullHeight
            stagingBGRA = Data(count: fullWidth * fullHeight * 4)
            fullDirty = true
        }
        let dstStride = fullWidth * 4
        let clampedX = max(0, min(x, fullWidth))
        let clampedY = max(0, min(y, fullHeight))
        let clampedW = max(0, min(w, fullWidth - clampedX))
        let clampedH = max(0, min(h, fullHeight - clampedY))
        if clampedW > 0 && clampedH > 0 {
            stagingBGRA.withUnsafeMutableBytes { dstRaw in
                guard let dstBase = dstRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                for row in clampedY..<(clampedY + clampedH) {
                    let srcRow = bgraData.advanced(by: row * stride + clampedX * 4)
                    let dstRow = dstBase.advanced(by: row * dstStride + clampedX * 4)
                    memcpy(dstRow, srcRow, clampedW * 4)
                }
            }
            if let existing = dirtyRect {
                let minX = min(existing.x, clampedX)
                let minY = min(existing.y, clampedY)
                let maxX = max(existing.x + existing.w, clampedX + clampedW)
                let maxY = max(existing.y + existing.h, clampedY + clampedH)
                dirtyRect = (minX, minY, maxX - minX, maxY - minY)
            } else {
                dirtyRect = (clampedX, clampedY, clampedW, clampedH)
            }
            updatesThisSec += 1
            totalUpdates += 1
        }
        lock.unlock()
    }

    func updateCursor(argbData: UnsafePointer<UInt32>, width w: Int, height h: Int, hotX: Int, hotY: Int) {
        guard w > 0, h > 0 else { return }
        lock.lock()
        cursorW = w
        cursorH = h
        cursorHotX = hotX
        cursorHotY = hotY
        cursorPixels = Data(bytes: argbData, count: w * h * 4)
        cursorImageDirty = true
        lock.unlock()
    }

    func moveCursor(x: Int, y: Int, visible: Bool) {
        lock.lock()
        cursorX = x
        cursorY = y
        cursorVisible = visible
        lock.unlock()
    }

    func currentSize() -> (Int, Int) {
        lock.lock()
        defer { lock.unlock() }
        return (width, height)
    }

    func recordPresent() {
        lock.lock()
        presentedThisSec += 1
        lock.unlock()
    }

    func takeStatsSnapshot() -> FramebufferStats {
        lock.lock()
        let snap = FramebufferStats(width: width, height: height, fps: presentedThisSec, updates: totalUpdates)
        presentedThisSec = 0
        updatesThisSec = 0
        lock.unlock()
        return snap
    }

    func uploadIfDirty(device: MTLDevice,
                       fbTexture: inout MTLTexture?,
                       cursorTexture: inout MTLTexture?) -> (fbSize: (Int, Int), cursorRect: (x: Int, y: Int, w: Int, h: Int, visible: Bool)) {
        lock.lock()
        defer { lock.unlock() }

        if width > 0 && height > 0 {
            let needAlloc = (fbTexture == nil || fbTexture!.width != width || fbTexture!.height != height)
            if needAlloc {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                fbTexture = device.makeTexture(descriptor: desc)
                fullDirty = true
            }
            if let tex = fbTexture, let dirty = dirtyRect {
                let region = fullDirty
                    ? MTLRegionMake2D(0, 0, width, height)
                    : MTLRegionMake2D(dirty.x, dirty.y, dirty.w, dirty.h)
                let dstStride = width * 4
                stagingBGRA.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
                    let offset = region.origin.y * dstStride + region.origin.x * 4
                    tex.replace(region: region, mipmapLevel: 0, withBytes: base.advanced(by: offset), bytesPerRow: dstStride)
                }
                dirtyRect = nil
                fullDirty = false
            }
        }

        if cursorImageDirty && cursorW > 0 && cursorH > 0 {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: cursorW,
                height: cursorH,
                mipmapped: false
            )
            desc.usage = [.shaderRead]
            if let ctex = device.makeTexture(descriptor: desc) {
                cursorPixels.withUnsafeBytes { raw in
                    guard let base = raw.baseAddress else { return }
                    ctex.replace(region: MTLRegionMake2D(0, 0, cursorW, cursorH),
                                 mipmapLevel: 0, withBytes: base, bytesPerRow: cursorW * 4)
                }
                cursorTexture = ctex
            }
            cursorImageDirty = false
        }

        return ((width, height), (cursorX - cursorHotX, cursorY - cursorHotY, cursorW, cursorH, cursorVisible))
    }
}

struct QuadUniforms {
    var rect: SIMD4<Float>
}

final class MetalDisplayCoordinator: NSObject, MTKViewDelegate {
    private let framebuffer: MetalFramebuffer
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var fbPipeline: MTLRenderPipelineState?
    private var cursorPipeline: MTLRenderPipelineState?
    private var fbTexture: MTLTexture?
    private var cursorTexture: MTLTexture?
    private var lastViewport: CGRect = .zero
    var onViewportUpdate: ((CGRect) -> Void)?

    init(framebuffer: MetalFramebuffer) {
        self.framebuffer = framebuffer
        super.init()
    }

    func attach(to view: MTKView) {
        guard let dev = view.device ?? MTLCreateSystemDefaultDevice() else { return }
        device = dev
        view.device = dev
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        if let layer = view.layer as? CAMetalLayer {
            layer.maximumDrawableCount = 2
            layer.presentsWithTransaction = false
        }
        commandQueue = dev.makeCommandQueue()

        guard let lib = dev.makeDefaultLibrary(),
              let vs = lib.makeFunction(name: "winarm_vertex"),
              let fs = lib.makeFunction(name: "winarm_fragment_bgra"),
              let cfs = lib.makeFunction(name: "winarm_fragment_cursor") else {
            return
        }
        let pd = MTLRenderPipelineDescriptor()
        pd.vertexFunction = vs
        pd.fragmentFunction = fs
        pd.colorAttachments[0].pixelFormat = view.colorPixelFormat
        fbPipeline = try? dev.makeRenderPipelineState(descriptor: pd)

        let cpd = MTLRenderPipelineDescriptor()
        cpd.vertexFunction = vs
        cpd.fragmentFunction = cfs
        cpd.colorAttachments[0].pixelFormat = view.colorPixelFormat
        cpd.colorAttachments[0].isBlendingEnabled = true
        cpd.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        cpd.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        cpd.colorAttachments[0].sourceAlphaBlendFactor = .one
        cpd.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
        cursorPipeline = try? dev.makeRenderPipelineState(descriptor: cpd)
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        guard let dev = device,
              let queue = commandQueue,
              let fbPipe = fbPipeline,
              let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = queue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        let uploaded = framebuffer.uploadIfDirty(device: dev, fbTexture: &fbTexture, cursorTexture: &cursorTexture)
        let vw = max(1.0, Float(view.drawableSize.width))
        let vh = max(1.0, Float(view.drawableSize.height))
        let gw = Float(max(1, uploaded.fbSize.0))
        let gh = Float(max(1, uploaded.fbSize.1))

        let viewAspect = vw / vh
        let guestAspect = gw / gh
        let drawW: Float
        let drawH: Float
        if guestAspect > viewAspect {
            drawW = vw
            drawH = vw / guestAspect
        } else {
            drawH = vh
            drawW = vh * guestAspect
        }
        let ndcW = (drawW / vw) * 2.0
        let ndcH = (drawH / vh) * 2.0
        let ndcX = -ndcW * 0.5
        let ndcY = -ndcH * 0.5

        let ptsScale = max(1.0, view.contentScaleFactor)
        let vpRect = CGRect(
            x: CGFloat((vw - drawW) * 0.5) / ptsScale,
            y: CGFloat((vh - drawH) * 0.5) / ptsScale,
            width: CGFloat(drawW) / ptsScale,
            height: CGFloat(drawH) / ptsScale
        )
        if abs(vpRect.minX - lastViewport.minX) > 0.5 ||
           abs(vpRect.minY - lastViewport.minY) > 0.5 ||
           abs(vpRect.width - lastViewport.width) > 0.5 ||
           abs(vpRect.height - lastViewport.height) > 0.5 {
            lastViewport = vpRect
            onViewportUpdate?(vpRect)
        }

        if let tex = fbTexture {
            var u = QuadUniforms(rect: SIMD4<Float>(ndcX, ndcY, ndcW, ndcH))
            enc.setRenderPipelineState(fbPipe)
            enc.setVertexBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        let cur = uploaded.cursorRect
        if cur.visible, let cPipe = cursorPipeline, let cTex = cursorTexture, cur.w > 0, cur.h > 0 {
            let cxNorm = Float(cur.x) / gw
            let cyNorm = Float(cur.y) / gh
            let cwNorm = Float(cur.w) / gw
            let chNorm = Float(cur.h) / gh
            var cu = QuadUniforms(rect: SIMD4<Float>(
                ndcX + cxNorm * ndcW,
                ndcY + (1.0 - cyNorm - chNorm) * ndcH,
                cwNorm * ndcW,
                chNorm * ndcH
            ))
            enc.setRenderPipelineState(cPipe)
            enc.setVertexBytes(&cu, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            enc.setFragmentTexture(cTex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        enc.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
        framebuffer.recordPresent()
    }
}

struct MetalDisplayView: UIViewRepresentable {
    let framebuffer: MetalFramebuffer
    let targetFPS: Int
    let input: InputManager

    func makeCoordinator() -> MetalDisplayCoordinator {
        MetalDisplayCoordinator(framebuffer: framebuffer)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        context.coordinator.attach(to: view)
        context.coordinator.onViewportUpdate = { rect in
            DispatchQueue.main.async {
                input.viewportRect = rect
            }
        }
        view.preferredFramesPerSecond = max(30, min(120, targetFPS))
        view.enableSetNeedsDisplay = false
        view.isPaused = false
        view.delegate = context.coordinator
        input.attachGestures(to: view)
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        uiView.preferredFramesPerSecond = max(30, min(120, targetFPS))
    }
}
