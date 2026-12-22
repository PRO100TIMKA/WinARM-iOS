import Foundation
import Combine

@MainActor
final class QEMUEngine: ObservableObject {
    let bridge = WinARMQEMUBridgeHost()
    let framebuffer = MetalFramebuffer()
    let audioEngine = VMAudioEngine()
    lazy var input = InputManager(bridge: bridge, framebuffer: framebuffer)

    @Published var isRunning: Bool = false
    @Published var logs: [String] = []
    @Published var errorMessage: String? = nil
    @Published var stats = RuntimeStats()

    private var statsTimer: Timer?
    private var nextHMPId: UInt64 = 1

    init() {
        setupCallbacks()
    }

    private func setupCallbacks() {
        bridge.onDisplaySwitch = { [weak self] w, h in
            self?.framebuffer.resize(width: Int(w), height: Int(h))
        }
        bridge.onDisplayUpdate = { [weak self] ptr, fw, fh, stride, x, y, w, h in
            self?.framebuffer.updateRegion(
                bgraData: ptr,
                fullWidth: Int(fw),
                fullHeight: Int(fh),
                stride: Int(stride),
                x: Int(x), y: Int(y), w: Int(w), h: Int(h)
            )
        }
        bridge.onCursorDefine = { [weak self] data, w, h, hx, hy in
            self?.framebuffer.updateCursor(argbData: data, width: Int(w), height: Int(h), hotX: Int(hx), hotY: Int(hy))
        }
        bridge.onCursorMove = { [weak self] x, y, visible in
            self?.framebuffer.moveCursor(x: Int(x), y: Int(y), visible: visible)
        }
        bridge.onAudioPCM = { [weak self] data, numBytes, sampleRate, channels, bits, isFloat, isSigned in
            self?.audioEngine.enqueuePCM(
                data: data,
                numBytes: Int(numBytes),
                sampleRate: Int(sampleRate),
                channels: Int(channels),
                bitsPerSample: Int(bits),
                isFloat: isFloat,
                isSigned: isSigned
            )
        }
        bridge.onLog = { [weak self] line in
            DispatchQueue.main.async {
                self?.appendLog(line)
            }
        }
        bridge.onHMPResponse = { [weak self] reqId, resp in
            DispatchQueue.main.async {
                let clean = resp.trimmingCharacters(in: .whitespacesAndNewlines)
                if !clean.isEmpty {
                    self?.appendLog("[HMP #\(reqId)] \(clean)")
                }
            }
        }
        bridge.onExit = { [weak self] code in
            DispatchQueue.main.async {
                self?.stopStatsTimer()
                self?.audioEngine.stop()
                self?.isRunning = false
                self?.stats.isRunning = false
                self?.appendLog("QEMU exited with code \(code)")
            }
        }
    }

    func appendLog(_ line: String) {
        logs.append(line)
        if logs.count > 400 {
            logs.removeFirst(logs.count - 400)
        }
    }

    func buildArguments(for vm: VMConfig, store: VMStore, images: ImageManager, jit: JITManager) throws -> [String] {
        guard let codeFD = VMStore.bundledFirmwareURL(named: "edk2-aarch64-code.fd") else {
            throw NSError(domain: "WinARM", code: 10, userInfo: [
                NSLocalizedDescriptionKey: "Отсутствует edk2-aarch64-code.fd внутри бандла приложения. Убедитесь, что сборка GitHub Actions включила Firmware/."
            ])
        }
        try store.ensureEFIVars(for: vm)
        let varsFD = store.efiVarsURL(for: vm)
        let diskURL = store.diskURL(for: vm)
        guard FileManager.default.fileExists(atPath: diskURL.path) else {
            throw NSError(domain: "WinARM", code: 11, userInfo: [
                NSLocalizedDescriptionKey: "Файл виртуального диска не найден: \(diskURL.lastPathComponent)"
            ])
        }

        let safeRAMMB = min(vm.ramMB, jit.recommendedMaxVMRAMMB)
        if safeRAMMB < vm.ramMB {
            appendLog("RAM автоматически ограничена до \(safeRAMMB) MB под текущий лимит Jetsam (доступно \(jit.availableRAMMB) MB).")
        }

        var args: [String] = [
            "qemu-system-aarch64",
            "-name", vm.name,
            "-display", "none",
            "-no-user-config",
            "-nodefaults",
            "-M", "virt,highmem=on,gic-version=3",
            "-accel", "tcg,thread=multi,tb-size=\(max(128, min(1024, vm.tbSizeMB)))",
            "-cpu", vm.cpuProfile.rawValue,
            "-smp", "cpus=\(max(1, min(6, vm.cpuCores))),sockets=1,cores=\(max(1, min(6, vm.cpuCores))),threads=1",
            "-m", "\(safeRAMMB)M",
            "-drive", "if=pflash,format=raw,readonly=on,file=\(codeFD.path)",
            "-drive", "if=pflash,format=raw,file=\(varsFD.path)",
            "-rtc", "base=localtime,clock=host",
            "-device", "qemu-xhci,id=usb",
            "-device", "usb-kbd,bus=usb.0",
            "-device", "usb-tablet,bus=usb.0",
        ]

        if vm.useVirtIOInput {
            args += ["-device", "virtio-keyboard-pci", "-device", "virtio-mouse-pci"]
        }

        // Display adapter
        switch vm.displayMode {
        case .virtioRamfb:
            args += ["-device", "virtio-ramfb,xres=\(vm.displayWidth),yres=\(vm.displayHeight)"]
        case .virtioGpuPci:
            args += ["-device", "virtio-gpu-pci,xres=\(vm.displayWidth),yres=\(vm.displayHeight)"]
        case .ramfb:
            args += ["-device", "ramfb"]
        }

        // Bootable disk
        let fmtStr = vm.diskFormat == .qcow2 ? "qcow2" : "raw"
        let bootIndexDisk = vm.bootFromISOFirst ? 2 : 1
        args += [
            "-drive", "if=none,id=hd0,file=\(diskURL.path),format=\(fmtStr),cache=writeback,aio=threads",
        ]
        if vm.storageBus == .virtioBlk {
            args += ["-device", "virtio-blk-pci,drive=hd0,bootindex=\(bootIndexDisk)"]
        } else {
            args += ["-device", "nvme,serial=WINARM0001,drive=hd0,bootindex=\(bootIndexDisk)"]
        }

        // Optional Windows 11 install ISO
        if let isoName = vm.installISOFileName, let isoURL = images.url(for: isoName) {
            let bootIndexCD = vm.bootFromISOFirst ? 1 : 3
            args += [
                "-drive", "if=none,id=cd0,media=cdrom,readonly=on,file=\(isoURL.path)",
                "-device", "usb-storage,drive=cd0,bus=usb.0,bootindex=\(bootIndexCD),removable=true",
            ]
        }

        // Optional VirtIO / UTM Guest Tools ISO
        if let drvName = vm.driversISOFileName, let drvURL = images.url(for: drvName) {
            args += [
                "-drive", "if=none,id=cd1,media=cdrom,readonly=on,file=\(drvURL.path)",
                "-device", "usb-storage,drive=cd1,bus=usb.0,removable=true",
            ]
        }

        // Optional auto-generated unattend / TPM bypass ISO
        if let unattendName = vm.unattendISOFileName, let unattendURL = images.url(for: unattendName) {
            args += [
                "-drive", "if=none,id=cd2,media=cdrom,readonly=on,file=\(unattendURL.path)",
                "-device", "usb-storage,drive=cd2,bus=usb.0,removable=true",
            ]
        }

        // Networking (SLIRP NAT)
        if vm.networkMode != .disabled {
            var netdev = "user,id=net0"
            for rule in vm.portForwards {
                let proto = rule.isUDP ? "udp" : "tcp"
                netdev += ",hostfwd=\(proto)::\(rule.hostPort)-:\(rule.guestPort)"
            }
            args += ["-netdev", netdev]
            if vm.networkMode == .slirpVirtio {
                args += ["-device", "virtio-net-pci,netdev=net0"]
            } else {
                args += ["-device", "e1000e,netdev=net0"]
            }
        }

        // Audio (VirtIO-Sound -> winarmaudio -> AVAudioEngine)
        if vm.enableAudio {
            args += [
                "-audiodev", "id=snd0,driver=winarmaudio",
                "-device", "virtio-sound-pci,audiodev=snd0",
            ]
        }

        // Optional 9p shared folder (Linux/capable guests)
        if vm.enable9pShare {
            args += [
                "-fsdev", "local,id=fs0,path=\(VMStore.sharedRootURL.path),security_model=none",
                "-device", "virtio-9p-pci,fsdev=fs0,mount_tag=winarm_shared",
            ]
        }

        // Extra user flags (whitespace-split)
        let extra = vm.extraQEMUArgs.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty {
            args += extra.split(separator: " ").map(String.init)
        }

        return args
    }

    func start(vm: VMConfig, store: VMStore, images: ImageManager, jit: JITManager, sharedServer: SharedFolderServer) {
        guard !isRunning else { return }
        errorMessage = nil
        logs.removeAll()
        jit.refresh()

        if vm.enableSharedFolderWebDAV {
            sharedServer.start()
        }

        if vm.enableAudio {
            audioEngine.start()
        }

        do {
            let args = try buildArguments(for: vm, store: store, images: images, jit: jit)
            appendLog("Starting \(vm.name) [\(jit.status.shortLabel), \(vm.cpuCores) cores, \(vm.ramMB) MB, \(vm.displayMode.rawValue)]")
            appendLog("Command: " + args.joined(separator: " "))
            input.touchMode = vm.touchMode
            input.enableGamepad = vm.enableGamepadMapping

            try bridge.start(withArguments: args, targetFPS: Int32(vm.targetFPS))
            isRunning = true
            stats.isRunning = true
            stats.jitLabel = jit.status.shortLabel
            startStatsTimer(jit: jit)

            var updated = vm
            updated.lastRunAt = Date()
            try? store.save(updated)
        } catch {
            audioEngine.stop()
            errorMessage = error.localizedDescription
            appendLog("ERROR: \(error.localizedDescription)")
        }
    }

    func powerdown() {
        bridge.requestPowerdown()
        appendLog("Sent ACPI powerdown.")
    }

    func reset() {
        bridge.requestReset()
        appendLog("Sent VM reset.")
    }

    func forceQuit() {
        bridge.requestQuit()
        appendLog("Requested QEMU shutdown.")
    }

    func swapCD(deviceId: String = "cd0", isoURL: URL?) {
        let id = nextHMPId
        nextHMPId += 1
        if let url = isoURL {
            bridge.sendHMPAsync(id, command: "change \(deviceId) \"\(url.path)\"")
        } else {
            bridge.sendHMPAsync(id, command: "eject -f \(deviceId)")
        }
    }

    private func startStatsTimer(jit: JITManager) {
        stopStatsTimer()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                jit.refresh()
                let snap = self.framebuffer.takeStatsSnapshot()
                self.stats = RuntimeStats(
                    guestWidth: snap.width,
                    guestHeight: snap.height,
                    metalFPS: snap.fps,
                    framesUpdated: snap.updates,
                    audioSamplesPlayed: self.audioEngine.samplesPlayed,
                    isRunning: self.isRunning,
                    availableRAMMB: jit.availableRAMMB,
                    jitLabel: jit.status.shortLabel
                )
            }
        }
    }

    private func stopStatsTimer() {
        statsTimer?.invalidate()
        statsTimer = nil
    }
}
