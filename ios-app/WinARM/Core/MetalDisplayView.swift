import Foundation
import Metal
import MetalKit
import IOSurface
import SwiftUI

enum DisplayBackendKind: String {
    case software2D = "2D"
    case metalZeroCopy = "Metal 3D"
    case iosurfaceZeroCopy = "IOSurface GL"
}

struct FramebufferStats {
    let width: Int
    let height: Int
    let fps: Int
    let updates: Int
    let backend: DisplayBackendKind
}

final class MetalFramebuffer {
    private let lock = NSLock()

    // 2D software framebuffer fallback (ramfb / virtio-ramfb)
    private var stagingBGRA = Data()
    private var width: Int = 0
    private var height: Int = 0
    private var dirtyRect: (x: Int, y: Int, w: Int, h: Int)? = nil
    private var fullDirty: Bool = false

    // 3D zero-copy scanout (MoltenVK / DXMT MTLTexture OR ANGLE IOSurface)
    private var nativeMetalTexture: MTLTexture? = nil
    private var nativeIOSurface: IOSurfaceRef? = nil
    private var nativeIOSurfaceDirty: Bool = false
    private var nativeBackingW: Int = 0
    private var nativeBackingH: Int = 0
    private var nativeCropX: Int = 0
    private var nativeCropY: Int = 0
    private var nativeCropW: Int = 0
    private var nativeCropH: Int = 0
    private var nativeY0Top: Bool = true
    private var pendingGLComplete: Bool = false
    private var activeBackend: DisplayBackendKind = .software2D

    // Hardware cursor overlay
    private var cursorPixels = Data()
    private var cursorW: Int = 0
    private var cursorH: Int = 0
    private var cursorHotX: Int = 0
    private var cursorHotY: Int = 0
    private var cursorX: Int = 0
    private var cursorY: Int = 0
    private var cursorVisible: Bool = false
    private var cursorImageDirty: Bool = false

    // Telemetry & dirty-frame gate (skips redundant Metal passes when screen is static, saving heat/battery)
    private var updatesThisSec: Int = 0
    private var presentedThisSec: Int = 0
    private var totalUpdates: Int = 0
    private var needsPresent: Bool = true
    private var forcePresentCount: Int = 2

    // Callback to release QEMU's graphic_hw_gl_block once Metal finishes presenting
    var onGLFramePresented: (() -> Void)?

    func requestRedraw(frames: Int = 2) {
        lock.lock()
        forcePresentCount = max(forcePresentCount, frames)
        needsPresent = true
        lock.unlock()
    }

    func resize(width newW: Int, height newH: Int) {
        guard newW > 0, newH > 0 else { return }
        lock.lock()
        width = newW
        height = newH
        stagingBGRA = Data(count: newW * newH * 4)
        fullDirty = true
        dirtyRect = (0, 0, newW, newH)
        needsPresent = true
        forcePresentCount = max(forcePresentCount, 2)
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
            if nativeMetalTexture == nil && nativeIOSurface == nil {
                activeBackend = .software2D
            }
            needsPresent = true
            updatesThisSec += 1
            totalUpdates += 1
        }
        lock.unlock()
    }

    func setNativeMetalTexture(_ texture: MTLTexture?,
                               backingWidth: Int, backingHeight: Int,
                               x: Int, y: Int, w: Int, h: Int,
                               y0Top: Bool) {
        lock.lock()
        nativeIOSurface = nil
        nativeIOSurfaceDirty = false
        nativeMetalTexture = texture
        if texture != nil {
            nativeBackingW = max(1, backingWidth)
            nativeBackingH = max(1, backingHeight)
            nativeCropX = max(0, x)
            nativeCropY = max(0, y)
            nativeCropW = max(1, w)
            nativeCropH = max(1, h)
            nativeY0Top = y0Top
            width = nativeCropW
            height = nativeCropH
            activeBackend = .metalZeroCopy
            needsPresent = true
            forcePresentCount = max(forcePresentCount, 2)
            updatesThisSec += 1
            totalUpdates += 1
        } else {
            activeBackend = .software2D
            needsPresent = true
        }
        lock.unlock()
    }

    func setIOSurface(_ surface: IOSurfaceRef?,
                      backingWidth: Int, backingHeight: Int,
                      x: Int, y: Int, w: Int, h: Int,
                      y0Top: Bool) {
        lock.lock()
        nativeMetalTexture = nil
        nativeIOSurface = surface
        nativeIOSurfaceDirty = (surface != nil)
        if surface != nil {
            nativeBackingW = max(1, backingWidth)
            nativeBackingH = max(1, backingHeight)
            nativeCropX = max(0, x)
            nativeCropY = max(0, y)
            nativeCropW = max(1, w)
            nativeCropH = max(1, h)
            nativeY0Top = y0Top
            width = nativeCropW
            height = nativeCropH
            activeBackend = .iosurfaceZeroCopy
            needsPresent = true
            forcePresentCount = max(forcePresentCount, 2)
            updatesThisSec += 1
            totalUpdates += 1
        } else {
            activeBackend = .software2D
            needsPresent = true
        }
        lock.unlock()
    }

    func markGLUpdate() {
        lock.lock()
        pendingGLComplete = true
        needsPresent = true
        updatesThisSec += 1
        totalUpdates += 1
        lock.unlock()
    }

    func clearTransientGPUResources() {
        lock.lock()
        nativeIOSurfaceDirty = (nativeIOSurface != nil)
        fullDirty = (width > 0 && height > 0)
        if width > 0 && height > 0 {
            dirtyRect = (0, 0, width, height)
        }
        needsPresent = true
        forcePresentCount = max(forcePresentCount, 2)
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
        needsPresent = true
        lock.unlock()
    }

    func moveCursor(x: Int, y: Int, visible: Bool) {
        lock.lock()
        if cursorX != x || cursorY != y || cursorVisible != visible {
            cursorX = x
            cursorY = y
            cursorVisible = visible
            needsPresent = true
        }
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
        let snap = FramebufferStats(
            width: width,
            height: height,
            fps: presentedThisSec,
            updates: totalUpdates,
            backend: activeBackend
        )
        presentedThisSec = 0
        updatesThisSec = 0
        lock.unlock()
        return snap
    }

    struct PreparedFrame {
        let texture: MTLTexture?
        let is3D: Bool
        let fbSize: (Int, Int)
        let uvRect: SIMD4<Float>
        let cursorRect: (x: Int, y: Int, w: Int, h: Int, visible: Bool)
        let shouldSignalGLDone: Bool
        let shouldDraw: Bool
    }

    func shouldRenderNow() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return needsPresent || forcePresentCount > 0 || pendingGLComplete
    }

    func prepareFrame(device: MTLDevice,
                      swTexture: inout MTLTexture?,
                      ioSurfaceTexture: inout MTLTexture?,
                      cursorTexture: inout MTLTexture?) -> PreparedFrame {
        lock.lock()
        defer { lock.unlock() }

        let signalGL = pendingGLComplete
        pendingGLComplete = false
        let doDraw = needsPresent || forcePresentCount > 0 || signalGL
        needsPresent = false
        if forcePresentCount > 0 {
            forcePresentCount -= 1
        }

        // Update hardware cursor texture if dirty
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
        let curInfo = (cursorX - cursorHotX, cursorY - cursorHotY, cursorW, cursorH, cursorVisible)

        // Path 1: Zero-copy native Metal texture (MoltenVK / DXMT)
        if let tex = nativeMetalTexture {
            let bw = Float(max(1, nativeBackingW))
            let bh = Float(max(1, nativeBackingH))
            let u0 = Float(nativeCropX) / bw
            let uW = Float(nativeCropW) / bw
            let v0: Float
            let vH: Float
            if nativeY0Top {
                v0 = Float(nativeCropY) / bh
                vH = Float(nativeCropH) / bh
            } else {
                v0 = Float(nativeCropY + nativeCropH) / bh
                vH = -Float(nativeCropH) / bh
            }
            return PreparedFrame(
                texture: tex,
                is3D: true,
                fbSize: (nativeCropW, nativeCropH),
                uvRect: SIMD4<Float>(u0, v0, uW, vH),
                cursorRect: curInfo,
                shouldSignalGLDone: signalGL,
                shouldDraw: doDraw
            )
        }

        // Path 2: Zero-copy ANGLE IOSurface -> MTLTexture
        if let surf = nativeIOSurface {
            let sw = IOSurfaceGetWidth(surf)
            let sh = IOSurfaceGetHeight(surf)
            if nativeIOSurfaceDirty || ioSurfaceTexture == nil ||
               ioSurfaceTexture!.width != sw || ioSurfaceTexture!.height != sh {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: max(1, sw),
                    height: max(1, sh),
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                desc.storageMode = .shared
                ioSurfaceTexture = device.makeTexture(descriptor: desc, iosurface: surf, plane: 0)
                nativeIOSurfaceDirty = false
            }
            if let tex = ioSurfaceTexture {
                let bw = Float(max(1, nativeBackingW))
                let bh = Float(max(1, nativeBackingH))
                let u0 = Float(nativeCropX) / bw
                let uW = Float(nativeCropW) / bw
                let v0 = nativeY0Top ? Float(nativeCropY) / bh : Float(nativeCropY + nativeCropH) / bh
                let vH = nativeY0Top ? Float(nativeCropH) / bh : -Float(nativeCropH) / bh
                return PreparedFrame(
                    texture: tex,
                    is3D: true,
                    fbSize: (nativeCropW, nativeCropH),
                    uvRect: SIMD4<Float>(u0, v0, uW, vH),
                    cursorRect: curInfo,
                    shouldSignalGLDone: signalGL,
                    shouldDraw: doDraw
                )
            }
        }

        // Path 3: 2D software BGRA framebuffer (ramfb / virtio-ramfb)
        if width > 0 && height > 0 {
            let needAlloc = (swTexture == nil || swTexture!.width != width || swTexture!.height != height)
            if needAlloc {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: width,
                    height: height,
                    mipmapped: false
                )
                desc.usage = [.shaderRead]
                swTexture = device.makeTexture(descriptor: desc)
                fullDirty = true
            }
            if let tex = swTexture, let dirty = dirtyRect {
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

        return PreparedFrame(
            texture: swTexture,
            is3D: false,
            fbSize: (width, height),
            uvRect: SIMD4<Float>(0, 0, 1, 1),
            cursorRect: curInfo,
            shouldSignalGLDone: signalGL,
            shouldDraw: doDraw
        )
    }
}

struct QuadUniforms {
    var rect: SIMD4<Float>
    var uvRect: SIMD4<Float>
}

final class MetalDisplayCoordinator: NSObject, MTKViewDelegate {
    private let framebuffer: MetalFramebuffer
    private var device: MTLDevice?
    private var commandQueue: MTLCommandQueue?
    private var fb2DPipeline: MTLRenderPipelineState?
    private var fb3DPipeline: MTLRenderPipelineState?
    private var cursorPipeline: MTLRenderPipelineState?
    private var swTexture: MTLTexture?
    private var ioSurfaceTexture: MTLTexture?
    private var cursorTexture: MTLTexture?
    private var lastViewport: CGRect = .zero
    private weak var attachedView: MTKView?
    private var isPausedForBackground = false
    var onViewportUpdate: ((CGRect) -> Void)?

    init(framebuffer: MetalFramebuffer) {
        self.framebuffer = framebuffer
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleEnterBackground),
            name: UIApplication.didEnterBackgroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleEnterForeground),
            name: UIApplication.willEnterForegroundNotification, object: nil
        )
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func handleEnterBackground() {
        isPausedForBackground = true
        attachedView?.isPaused = true
        releaseTransientCaches()
    }

    @objc private func handleEnterForeground() {
        isPausedForBackground = false
        attachedView?.isPaused = false
        framebuffer.requestRedraw(frames: 3)
    }

    @objc private func handleMemoryWarning() {
        releaseTransientCaches()
    }

    private func releaseTransientCaches() {
        swTexture = nil
        ioSurfaceTexture = nil
        cursorTexture = nil
        attachedView?.releaseDrawables()
        framebuffer.clearTransientGPUResources()
    }

    func attach(to view: MTKView) {
        attachedView = view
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
              let fs2D = lib.makeFunction(name: "winarm_fragment_bgra"),
              let fs3D = lib.makeFunction(name: "winarm_fragment_scanout_3d"),
              let cfs = lib.makeFunction(name: "winarm_fragment_cursor") else {
            return
        }

        let pd2D = MTLRenderPipelineDescriptor()
        pd2D.vertexFunction = vs
        pd2D.fragmentFunction = fs2D
        pd2D.colorAttachments[0].pixelFormat = view.colorPixelFormat
        fb2DPipeline = try? dev.makeRenderPipelineState(descriptor: pd2D)

        let pd3D = MTLRenderPipelineDescriptor()
        pd3D.vertexFunction = vs
        pd3D.fragmentFunction = fs3D
        pd3D.colorAttachments[0].pixelFormat = view.colorPixelFormat
        fb3DPipeline = try? dev.makeRenderPipelineState(descriptor: pd3D)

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

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        framebuffer.requestRedraw(frames: 3)
    }

    func draw(in view: MTKView) {
        if isPausedForBackground { return }
        // Fast exit when neither guest framebuffer nor cursor changed: saves massive thermal/GPU budget on A19 Pro.
        if !framebuffer.shouldRenderNow() { return }
        guard let dev = device,
              let queue = commandQueue,
              let fb2D = fb2DPipeline,
              let fb3D = fb3DPipeline else {
            return
        }

        let frame = framebuffer.prepareFrame(
            device: dev,
            swTexture: &swTexture,
            ioSurfaceTexture: &ioSurfaceTexture,
            cursorTexture: &cursorTexture
        )
        if frame.texture == nil && !frame.cursorRect.visible {
            if frame.shouldSignalGLDone {
                framebuffer.onGLFramePresented?()
            }
            return
        }
        guard let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = queue.makeCommandBuffer(),
              let enc = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            if frame.shouldSignalGLDone {
                framebuffer.onGLFramePresented?()
            }
            return
        }

        let vw = max(1.0, Float(view.drawableSize.width))
        let vh = max(1.0, Float(view.drawableSize.height))
        let gw = Float(max(1, frame.fbSize.0))
        let gh = Float(max(1, frame.fbSize.1))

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

        if let tex = frame.texture {
            var u = QuadUniforms(
                rect: SIMD4<Float>(ndcX, ndcY, ndcW, ndcH),
                uvRect: frame.uvRect
            )
            enc.setRenderPipelineState(frame.is3D ? fb3D : fb2D)
            enc.setVertexBytes(&u, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            enc.setFragmentTexture(tex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        let cur = frame.cursorRect
        if cur.visible, let cPipe = cursorPipeline, let cTex = cursorTexture, cur.w > 0, cur.h > 0 {
            let cxNorm = Float(cur.x) / gw
            let cyNorm = Float(cur.y) / gh
            let cwNorm = Float(cur.w) / gw
            let chNorm = Float(cur.h) / gh
            var cu = QuadUniforms(
                rect: SIMD4<Float>(
                    ndcX + cxNorm * ndcW,
                    ndcY + (1.0 - cyNorm - chNorm) * ndcH,
                    cwNorm * ndcW,
                    chNorm * ndcH
                ),
                uvRect: SIMD4<Float>(0, 0, 1, 1)
            )
            enc.setRenderPipelineState(cPipe)
            enc.setVertexBytes(&cu, length: MemoryLayout<QuadUniforms>.stride, index: 0)
            enc.setFragmentTexture(cTex, index: 0)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        enc.endEncoding()

        if frame.shouldSignalGLDone {
            let cb = framebuffer.onGLFramePresented
            cmdBuf.addCompletedHandler { _ in
                cb?()
            }
        }

        // Never block main thread with waitUntilCompleted()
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
