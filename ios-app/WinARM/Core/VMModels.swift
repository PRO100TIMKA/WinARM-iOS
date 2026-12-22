import Foundation

enum DiskFormat: String, Codable, CaseIterable, Identifiable {
    case qcow2
    case raw
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .qcow2: return "QCOW2 (динамический)"
        case .raw: return "RAW (sparse)"
        }
    }
}

enum StorageBus: String, Codable, CaseIterable, Identifiable {
    case virtioBlk = "virtio-blk"
    case nvme = "nvme"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .virtioBlk: return "VirtIO-Blk (быстрее с драйвером)"
        case .nvme: return "NVMe (работает сразу в установке)"
        }
    }
}

enum DisplayDeviceMode: String, Codable, CaseIterable, Identifiable {
    case virtioRamfb = "virtio-ramfb"
    case virtioRamfbGL = "virtio-ramfb-gl"
    case virtioGpuPci = "virtio-gpu-pci"
    case virtioGpuGLPci = "virtio-gpu-gl-pci"
    case ramfb = "ramfb"
    var id: String { rawValue }
    var is3D: Bool {
        switch self {
        case .virtioRamfbGL, .virtioGpuGLPci: return true
        default: return false
        }
    }
    var displayName: String {
        switch self {
        case .virtioRamfb: return "VirtIO-RamFB 2D (стабильный для установки Win11)"
        case .virtioRamfbGL: return "VirtIO-RamFB GL 3D (Metal: Venus + Neptune)"
        case .virtioGpuPci: return "VirtIO-GPU PCI 2D (после драйверов)"
        case .virtioGpuGLPci: return "VirtIO-GPU GL PCI 3D (после установки viogpu3d)"
        case .ramfb: return "RamFB (универсальный совместимый)"
        }
    }
}

enum CPUProfile: String, Codable, CaseIterable, Identifiable {
    case maxImpdef = "max,pauth-impdef=on"
    case neoverseN1 = "neoverse-n1"
    case cortexA72 = "cortex-a72"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .maxImpdef: return "max + fast pauth (быстрее для Win11 24H2/25H2)"
        case .neoverseN1: return "Neoverse-N1 (ARMv8.2)"
        case .cortexA72: return "Cortex-A72 (совместимый)"
        }
    }
}

enum NetworkMode: String, Codable, CaseIterable, Identifiable {
    case slirpVirtio = "slirp-virtio"
    case slirpE1000e = "slirp-e1000e"
    case disabled = "none"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .slirpVirtio: return "SLIRP NAT + VirtIO-Net (рекомендуется)"
        case .slirpE1000e: return "SLIRP NAT + e1000e (без драйвера)"
        case .disabled: return "Отключена"
        }
    }
}

enum TouchInputMode: String, Codable, CaseIterable, Identifiable {
    case touchpad
    case directTouch
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .touchpad: return "Тачпад"
        case .directTouch: return "Прямое касание"
        }
    }
}

struct ResolutionPreset: Identifiable, Hashable {
    let width: Int
    let height: Int
    let label: String
    var id: String { "\(width)x\(height)" }

    static let presets: [ResolutionPreset] = [
        ResolutionPreset(width: 1280, height: 720, label: "1280×720 (HD, максимум FPS)"),
        ResolutionPreset(width: 1440, height: 900, label: "1440×900 (Баланс)"),
        ResolutionPreset(width: 1600, height: 900, label: "1600×900 (HD+)"),
        ResolutionPreset(width: 1920, height: 1080, label: "1920×1080 (Full HD)"),
        ResolutionPreset(width: 1920, height: 886, label: "1920×886 (iPhone 17 Pro Max Scale)"),
        ResolutionPreset(width: 2868, height: 1320, label: "2868×1320 (Нативное iPhone 17 Pro Max)"),
    ]
}

struct PortForwardRule: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var hostPort: Int
    var guestPort: Int
    var isUDP: Bool = false
}

struct VMConfig: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String = "Windows 11 ARM64"
    var cpuCores: Int = 4
    var cpuProfile: CPUProfile = .maxImpdef
    var ramMB: Int = 5120
    var tbSizeMB: Int = 512
    var diskSizeGB: Int = 64
    var diskFormat: DiskFormat = .qcow2
    var storageBus: StorageBus = .nvme
    var diskFileName: String = "disk.qcow2"
    var efiVarsFileName: String = "efi_vars.fd"

    var displayMode: DisplayDeviceMode = .virtioRamfb
    var displayWidth: Int = 1280
    var displayHeight: Int = 720
    var targetFPS: Int = 60
    var dpiScalePercent: Int = 125

    // 3D acceleration options (virtio-ramfb-gl / virtio-gpu-gl-pci)
    var gpuHostmemMB: Int = 256
    var enableVenus: Bool = true
    var enableNeptune: Bool = true

    var networkMode: NetworkMode = .slirpE1000e
    var portForwards: [PortForwardRule] = []
    var enableAudio: Bool = true
    var enableSharedFolderWebDAV: Bool = true
    var enable9pShare: Bool = false
    var useVirtIOInput: Bool = false
    var enableGamepadMapping: Bool = true

    var installISOFileName: String? = nil
    var driversISOFileName: String? = nil
    var unattendISOFileName: String? = nil
    var bootFromISOFirst: Bool = true

    var touchMode: TouchInputMode = .touchpad
    var extraQEMUArgs: String = ""
    var createdAt: Date = Date()
    var lastRunAt: Date? = nil

    init(
        id: UUID = UUID(),
        name: String = "Windows 11 ARM64",
        cpuCores: Int = 4,
        cpuProfile: CPUProfile = .maxImpdef,
        ramMB: Int = 5120,
        tbSizeMB: Int = 512,
        diskSizeGB: Int = 64,
        diskFormat: DiskFormat = .qcow2,
        storageBus: StorageBus = .nvme,
        diskFileName: String = "disk.qcow2",
        efiVarsFileName: String = "efi_vars.fd",
        displayMode: DisplayDeviceMode = .virtioRamfb,
        displayWidth: Int = 1280,
        displayHeight: Int = 720,
        targetFPS: Int = 60,
        dpiScalePercent: Int = 125,
        gpuHostmemMB: Int = 256,
        enableVenus: Bool = true,
        enableNeptune: Bool = true,
        networkMode: NetworkMode = .slirpE1000e,
        portForwards: [PortForwardRule] = [],
        enableAudio: Bool = true,
        enableSharedFolderWebDAV: Bool = true,
        enable9pShare: Bool = false,
        useVirtIOInput: Bool = false,
        enableGamepadMapping: Bool = true,
        installISOFileName: String? = nil,
        driversISOFileName: String? = nil,
        unattendISOFileName: String? = nil,
        bootFromISOFirst: Bool = true,
        touchMode: TouchInputMode = .touchpad,
        extraQEMUArgs: String = "",
        createdAt: Date = Date(),
        lastRunAt: Date? = nil
    ) {
        self.id = id
        self.name = name
        self.cpuCores = cpuCores
        self.cpuProfile = cpuProfile
        self.ramMB = ramMB
        self.tbSizeMB = tbSizeMB
        self.diskSizeGB = diskSizeGB
        self.diskFormat = diskFormat
        self.storageBus = storageBus
        self.diskFileName = diskFileName
        self.efiVarsFileName = efiVarsFileName
        self.displayMode = displayMode
        self.displayWidth = displayWidth
        self.displayHeight = displayHeight
        self.targetFPS = targetFPS
        self.dpiScalePercent = dpiScalePercent
        self.gpuHostmemMB = gpuHostmemMB
        self.enableVenus = enableVenus
        self.enableNeptune = enableNeptune
        self.networkMode = networkMode
        self.portForwards = portForwards
        self.enableAudio = enableAudio
        self.enableSharedFolderWebDAV = enableSharedFolderWebDAV
        self.enable9pShare = enable9pShare
        self.useVirtIOInput = useVirtIOInput
        self.enableGamepadMapping = enableGamepadMapping
        self.installISOFileName = installISOFileName
        self.driversISOFileName = driversISOFileName
        self.unattendISOFileName = unattendISOFileName
        self.bootFromISOFirst = bootFromISOFirst
        self.touchMode = touchMode
        self.extraQEMUArgs = extraQEMUArgs
        self.createdAt = createdAt
        self.lastRunAt = lastRunAt
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Windows 11 ARM64"
        cpuCores = try c.decodeIfPresent(Int.self, forKey: .cpuCores) ?? 4
        cpuProfile = try c.decodeIfPresent(CPUProfile.self, forKey: .cpuProfile) ?? .maxImpdef
        ramMB = try c.decodeIfPresent(Int.self, forKey: .ramMB) ?? 4608
        tbSizeMB = try c.decodeIfPresent(Int.self, forKey: .tbSizeMB) ?? 512
        diskSizeGB = try c.decodeIfPresent(Int.self, forKey: .diskSizeGB) ?? 64
        diskFormat = try c.decodeIfPresent(DiskFormat.self, forKey: .diskFormat) ?? .qcow2
        storageBus = try c.decodeIfPresent(StorageBus.self, forKey: .storageBus) ?? .nvme
        diskFileName = try c.decodeIfPresent(String.self, forKey: .diskFileName) ?? "disk.qcow2"
        efiVarsFileName = try c.decodeIfPresent(String.self, forKey: .efiVarsFileName) ?? "efi_vars.fd"
        displayMode = try c.decodeIfPresent(DisplayDeviceMode.self, forKey: .displayMode) ?? .virtioRamfb
        displayWidth = try c.decodeIfPresent(Int.self, forKey: .displayWidth) ?? 1280
        displayHeight = try c.decodeIfPresent(Int.self, forKey: .displayHeight) ?? 720
        targetFPS = try c.decodeIfPresent(Int.self, forKey: .targetFPS) ?? 60
        dpiScalePercent = try c.decodeIfPresent(Int.self, forKey: .dpiScalePercent) ?? 125
        gpuHostmemMB = try c.decodeIfPresent(Int.self, forKey: .gpuHostmemMB) ?? 256
        enableVenus = try c.decodeIfPresent(Bool.self, forKey: .enableVenus) ?? true
        enableNeptune = try c.decodeIfPresent(Bool.self, forKey: .enableNeptune) ?? true
        networkMode = try c.decodeIfPresent(NetworkMode.self, forKey: .networkMode) ?? .slirpE1000e
        portForwards = try c.decodeIfPresent([PortForwardRule].self, forKey: .portForwards) ?? []
        enableAudio = try c.decodeIfPresent(Bool.self, forKey: .enableAudio) ?? true
        enableSharedFolderWebDAV = try c.decodeIfPresent(Bool.self, forKey: .enableSharedFolderWebDAV) ?? true
        enable9pShare = try c.decodeIfPresent(Bool.self, forKey: .enable9pShare) ?? false
        useVirtIOInput = try c.decodeIfPresent(Bool.self, forKey: .useVirtIOInput) ?? false
        enableGamepadMapping = try c.decodeIfPresent(Bool.self, forKey: .enableGamepadMapping) ?? true
        installISOFileName = try c.decodeIfPresent(String.self, forKey: .installISOFileName)
        driversISOFileName = try c.decodeIfPresent(String.self, forKey: .driversISOFileName)
        unattendISOFileName = try c.decodeIfPresent(String.self, forKey: .unattendISOFileName)
        bootFromISOFirst = try c.decodeIfPresent(Bool.self, forKey: .bootFromISOFirst) ?? true
        touchMode = try c.decodeIfPresent(TouchInputMode.self, forKey: .touchMode) ?? .touchpad
        extraQEMUArgs = try c.decodeIfPresent(String.self, forKey: .extraQEMUArgs) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        lastRunAt = try c.decodeIfPresent(Date.self, forKey: .lastRunAt)
    }

    static func iPhone17ProMaxPreset(ramBudgetMB: Int) -> VMConfig {
        let safeRAM = max(2048, min(6144, (min(ramBudgetMB, 5632) / 512) * 512))
        return VMConfig(
            name: "Windows 11 ARM64",
            cpuCores: 4,
            cpuProfile: .maxImpdef,
            ramMB: safeRAM,
            tbSizeMB: 512,
            diskSizeGB: 64,
            diskFormat: .qcow2,
            storageBus: .nvme,
            displayMode: .virtioRamfb,
            displayWidth: 1280,
            displayHeight: 720,
            targetFPS: 120,
            dpiScalePercent: 125,
            gpuHostmemMB: 256,
            enableVenus: true,
            enableNeptune: true,
            networkMode: .slirpE1000e,
            enableAudio: true,
            enableSharedFolderWebDAV: true,
            enable9pShare: false,
            useVirtIOInput: false,
            enableGamepadMapping: true,
            bootFromISOFirst: true
        )
    }
}

struct ISOEntry: Identifiable, Equatable {
    let fileName: String
    let url: URL
    let sizeBytes: Int64
    let modifiedAt: Date
    var sha256: String?
    var id: String { fileName }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
    }
}

struct RuntimeStats: Equatable {
    var guestWidth: Int = 0
    var guestHeight: Int = 0
    var metalFPS: Int = 0
    var framesUpdated: Int = 0
    var audioSamplesPlayed: Int64 = 0
    var isRunning: Bool = false
    var availableRAMMB: Int = 0
    var jitLabel: String = "JIT OFF"
    var renderBackend: String = "2D"
}
