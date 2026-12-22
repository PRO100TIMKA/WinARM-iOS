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
    case virtioGpuPci = "virtio-gpu-pci"
    case ramfb = "ramfb"
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .virtioRamfb: return "VirtIO-RamFB (рекомендуется для Win11)"
        case .virtioGpuPci: return "VirtIO-GPU PCI (после установки драйверов)"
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
            storageBus: .nvme, // NVMe works immediately in Win11 Setup without F6 driver load!
            displayMode: .virtioRamfb,
            displayWidth: 1280,
            displayHeight: 720,
            targetFPS: 120,
            dpiScalePercent: 125,
            networkMode: .slirpE1000e, // Switches cleanly to VirtIO-Net after drivers install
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
}
