import Foundation
import UIKit
import GameController

final class InputManager: NSObject, ObservableObject {
    private let bridge: WinARMQEMUBridgeHost
    private let framebuffer: MetalFramebuffer

    @Published var touchMode: TouchInputMode = .touchpad
    @Published var enableGamepad: Bool = true
    @Published var ctrlSticky: Bool = false
    @Published var altSticky: Bool = false
    @Published var shiftSticky: Bool = false
    @Published var winSticky: Bool = false

    var viewportRect: CGRect = .zero
    private var virtualCursor = CGPoint(x: 640, y: 360)
    private var lastPanPoint: CGPoint = .zero
    private var lastScrollY: CGFloat = 0
    private var gamepadTimer: Timer?
    private var sendTextTask: Task<Void, Never>?
    private var lastStickMoveX: Float = 0
    private var lastStickMoveY: Float = 0

    init(bridge: WinARMQEMUBridgeHost, framebuffer: MetalFramebuffer) {
        self.bridge = bridge
        self.framebuffer = framebuffer
        super.init()
        setupExternalPeripherals()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        gamepadTimer?.invalidate()
        sendTextTask?.cancel()
    }

    func attachGestures(to view: UIView) {
        view.isUserInteractionEnabled = true
        view.isMultipleTouchEnabled = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.numberOfTapsRequired = 1
        tap.numberOfTouchesRequired = 1
        view.addGestureRecognizer(tap)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1
        tap.require(toFail: doubleTap)
        view.addGestureRecognizer(doubleTap)

        let rightTap = UITapGestureRecognizer(target: self, action: #selector(handleRightTap(_:)))
        rightTap.numberOfTapsRequired = 1
        rightTap.numberOfTouchesRequired = 2
        view.addGestureRecognizer(rightTap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.minimumNumberOfTouches = 1
        pan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(pan)

        let scrollPan = UIPanGestureRecognizer(target: self, action: #selector(handleScrollPan(_:)))
        scrollPan.minimumNumberOfTouches = 2
        scrollPan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(scrollPan)
    }

    private func mapToGuest(_ point: CGPoint) -> (x: Int32, y: Int32, w: Int32, h: Int32)? {
        let size = framebuffer.currentSize()
        guard size.0 > 0, size.1 > 0, viewportRect.width > 1, viewportRect.height > 1 else {
            return nil
        }
        let nx = max(0, min(1, (point.x - viewportRect.minX) / viewportRect.width))
        let ny = max(0, min(1, (point.y - viewportRect.minY) / viewportRect.height))
        let gx = Int32(nx * CGFloat(size.0))
        let gy = Int32(ny * CGFloat(size.1))
        return (gx, gy, Int32(size.0), Int32(size.1))
    }

    private func clampVirtualCursor() {
        let size = framebuffer.currentSize()
        let maxW = max(1, CGFloat(size.0 > 0 ? size.0 : 1280))
        let maxH = max(1, CGFloat(size.1 > 0 ? size.1 : 720))
        virtualCursor.x = max(0, min(maxW - 1, virtualCursor.x))
        virtualCursor.y = max(0, min(maxH - 1, virtualCursor.y))
        bridge.sendMouseAbsX(Int32(virtualCursor.x), y: Int32(virtualCursor.y), width: Int32(maxW), height: Int32(maxH))
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        if touchMode == .directTouch, let p = mapToGuest(g.location(in: g.view)) {
            bridge.sendMouseAbsX(p.x, y: p.y, width: p.w, height: p.h)
            virtualCursor = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
        }
        clickButton(0)
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        if touchMode == .directTouch, let p = mapToGuest(g.location(in: g.view)) {
            bridge.sendMouseAbsX(p.x, y: p.y, width: p.w, height: p.h)
        }
        clickButton(0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            self?.clickButton(0)
        }
    }

    @objc private func handleRightTap(_ g: UITapGestureRecognizer) {
        if touchMode == .directTouch, let p = mapToGuest(g.location(in: g.view)) {
            bridge.sendMouseAbsX(p.x, y: p.y, width: p.w, height: p.h)
        }
        clickButton(2)
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        let loc = g.location(in: g.view)
        switch g.state {
        case .began:
            lastPanPoint = loc
            if touchMode == .directTouch, let p = mapToGuest(loc) {
                bridge.sendMouseAbsX(p.x, y: p.y, width: p.w, height: p.h)
                bridge.sendMouseButton(0, down: true)
            }
        case .changed:
            if touchMode == .directTouch, let p = mapToGuest(loc) {
                bridge.sendMouseAbsX(p.x, y: p.y, width: p.w, height: p.h)
                virtualCursor = CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))
            } else {
                let dx = (loc.x - lastPanPoint.x) * 1.45
                let dy = (loc.y - lastPanPoint.y) * 1.45
                virtualCursor.x += dx
                virtualCursor.y += dy
                clampVirtualCursor()
            }
            lastPanPoint = loc
        case .ended, .cancelled, .failed:
            if touchMode == .directTouch {
                bridge.sendMouseButton(0, down: false)
            }
        default:
            break
        }
    }

    @objc private func handleScrollPan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: g.view)
        if g.state == .began {
            lastScrollY = t.y
            return
        }
        let dy = t.y - lastScrollY
        if abs(dy) >= 18 {
            let delta: Int32 = dy > 0 ? 1 : -1
            bridge.sendScroll(delta)
            lastScrollY = t.y
        }
    }

    func clickButton(_ btn: Int32) {
        bridge.sendMouseButton(btn, down: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
            self?.bridge.sendMouseButton(btn, down: false)
        }
    }

    func tapKey(_ key: QKeyCode) {
        if ctrlSticky { bridge.sendKeyQCode(QKeyCode.ctrl.rawValue, down: true) }
        if altSticky { bridge.sendKeyQCode(QKeyCode.alt.rawValue, down: true) }
        if shiftSticky { bridge.sendKeyQCode(QKeyCode.shift.rawValue, down: true) }
        if winSticky { bridge.sendKeyQCode(QKeyCode.metaL.rawValue, down: true) }

        bridge.sendKeyQCode(key.rawValue, down: true)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) { [weak self] in
            guard let self = self else { return }
            self.bridge.sendKeyQCode(key.rawValue, down: false)
            if self.ctrlSticky { self.bridge.sendKeyQCode(QKeyCode.ctrl.rawValue, down: false); self.ctrlSticky = false }
            if self.altSticky { self.bridge.sendKeyQCode(QKeyCode.alt.rawValue, down: false); self.altSticky = false }
            if self.shiftSticky { self.bridge.sendKeyQCode(QKeyCode.shift.rawValue, down: false); self.shiftSticky = false }
            if self.winSticky { self.bridge.sendKeyQCode(QKeyCode.metaL.rawValue, down: false); self.winSticky = false }
        }
    }

    func sendCombo(_ keys: [QKeyCode]) {
        for k in keys {
            bridge.sendKeyQCode(k.rawValue, down: true)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
            for k in keys.reversed() {
                self?.bridge.sendKeyQCode(k.rawValue, down: false)
            }
        }
    }

    func sendText(_ text: String) {
        let chars = Array(text)
        guard !chars.isEmpty else { return }
        // Sequential async sender prevents QEMU USB HID from dropping repeated double letters (e.g. "bootaa64.efi").
        sendTextTask?.cancel()
        sendTextTask = Task { @MainActor [weak self] in
            var prevCode: QKeyCode? = nil
            for ch in chars {
                if Task.isCancelled { break }
                guard let self = self else { break }
                let seq = QKeyCode.sequence(for: ch)
                for (code, shifted) in seq {
                    if Task.isCancelled { break }
                    if prevCode == code {
                        try? await Task.sleep(nanoseconds: 140_000_000)
                    } else if prevCode != nil {
                        try? await Task.sleep(nanoseconds: 65_000_000)
                    }
                    if shifted {
                        self.bridge.sendKeyQCode(QKeyCode.shift.rawValue, down: true)
                        try? await Task.sleep(nanoseconds: 25_000_000)
                    }
                    self.bridge.sendKeyQCode(code.rawValue, down: true)
                    try? await Task.sleep(nanoseconds: 45_000_000)
                    self.bridge.sendKeyQCode(code.rawValue, down: false)
                    if shifted {
                        try? await Task.sleep(nanoseconds: 20_000_000)
                        self.bridge.sendKeyQCode(QKeyCode.shift.rawValue, down: false)
                    }
                    prevCode = code
                }
            }
        }
    }

    func sendBootCDKeys() {
        Task { @MainActor [weak self] in
            for _ in 0..<4 {
                guard let self = self else { return }
                self.bridge.sendKeyQCode(QKeyCode.ret.rawValue, down: true)
                try? await Task.sleep(nanoseconds: 60_000_000)
                self.bridge.sendKeyQCode(QKeyCode.ret.rawValue, down: false)
                try? await Task.sleep(nanoseconds: 180_000_000)
            }
        }
    }

    // MARK: External Bluetooth Keyboard, Mouse & GameController

    private func setupExternalPeripherals() {
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(keyboardConnected(_:)), name: .GCKeyboardDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(mouseConnected(_:)), name: .GCMouseDidConnect, object: nil)
        nc.addObserver(self, selector: #selector(controllerConnected(_:)), name: .GCControllerDidConnect, object: nil)

        if let kb = GCKeyboard.coalesced { bindKeyboard(kb) }
        for m in GCMouse.mice() { bindMouse(m) }
        for c in GCController.controllers() { bindController(c) }
    }

    @objc private func keyboardConnected(_ note: Notification) {
        if let kb = note.object as? GCKeyboard { bindKeyboard(kb) }
    }

    @objc private func mouseConnected(_ note: Notification) {
        if let m = note.object as? GCMouse { bindMouse(m) }
    }

    @objc private func controllerConnected(_ note: Notification) {
        if let c = note.object as? GCController { bindController(c) }
    }

    private func bindKeyboard(_ kb: GCKeyboard) {
        kb.keyboardInput?.keyChangedHandler = { [weak self] _, _, keyCode, pressed in
            guard let self = self, let qc = QKeyCode.from(hid: keyCode) else { return }
            self.bridge.sendKeyQCode(qc.rawValue, down: pressed)
        }
    }

    private func bindMouse(_ mouse: GCMouse) {
        guard let input = mouse.mouseInput else { return }
        input.mouseMovedHandler = { [weak self] _, dx, dy in
            guard let self = self else { return }
            self.virtualCursor.x += CGFloat(dx)
            self.virtualCursor.y -= CGFloat(dy)
            self.clampVirtualCursor()
        }
        input.leftButton.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.bridge.sendMouseButton(0, down: pressed)
        }
        input.rightButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.bridge.sendMouseButton(2, down: pressed)
        }
        input.middleButton?.pressedChangedHandler = { [weak self] _, _, pressed in
            self?.bridge.sendMouseButton(1, down: pressed)
        }
        input.scroll.valueChangedHandler = { [weak self] _, _, yVal in
            guard let self = self, abs(yVal) > 0.2 else { return }
            self.bridge.sendScroll(yVal > 0 ? 1 : -1)
        }
    }

    private func bindController(_ controller: GCController) {
        guard let gp = controller.extendedGamepad else { return }
        gp.buttonA.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendMouseButton(0, down: p)
        }
        gp.buttonB.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.esc.rawValue, down: p)
        }
        gp.buttonX.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendMouseButton(2, down: p)
        }
        gp.buttonY.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.ret.rawValue, down: p)
        }
        gp.dpad.up.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.up.rawValue, down: p)
        }
        gp.dpad.down.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.down.rawValue, down: p)
        }
        gp.dpad.left.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.left.rawValue, down: p)
        }
        gp.dpad.right.pressedChangedHandler = { [weak self] _, _, p in
            guard self?.enableGamepad == true else { return }
            self?.bridge.sendKeyQCode(QKeyCode.right.rawValue, down: p)
        }
        gp.rightThumbstick.valueChangedHandler = { [weak self] _, x, y in
            self?.lastStickMoveX = x
            self?.lastStickMoveY = y
        }
        if gamepadTimer == nil {
            gamepadTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
                guard let self = self, self.enableGamepad else { return }
                let dead: Float = 0.15
                if abs(self.lastStickMoveX) > dead || abs(self.lastStickMoveY) > dead {
                    self.virtualCursor.x += CGFloat(self.lastStickMoveX * 14.0)
                    self.virtualCursor.y -= CGFloat(self.lastStickMoveY * 14.0)
                    self.clampVirtualCursor()
                }
            }
        }
    }
}
