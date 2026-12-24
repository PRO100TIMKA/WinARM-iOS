import Foundation
import Combine

@MainActor
final class VMStore: ObservableObject {
    @Published var vms: [VMConfig] = []

    nonisolated static var documentsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    nonisolated static var vmsRootURL: URL { documentsURL.appendingPathComponent("VMs", isDirectory: true) }
    nonisolated static var imagesRootURL: URL { documentsURL.appendingPathComponent("Images", isDirectory: true) }
    nonisolated static var sharedRootURL: URL { documentsURL.appendingPathComponent("Shared", isDirectory: true) }
    nonisolated static var firmwareCacheURL: URL { documentsURL.appendingPathComponent("Firmware", isDirectory: true) }

    init() {
        ensureDirectories()
        loadAll()
    }

    func ensureDirectories() {
        let fm = FileManager.default
        for dir in [Self.vmsRootURL, Self.imagesRootURL, Self.sharedRootURL] {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    func vmDirectory(for vm: VMConfig) -> URL {
        Self.vmsRootURL.appendingPathComponent(vm.id.uuidString, isDirectory: true)
    }

    func diskURL(for vm: VMConfig) -> URL {
        vmDirectory(for: vm).appendingPathComponent(vm.diskFileName)
    }

    func efiVarsURL(for vm: VMConfig) -> URL {
        vmDirectory(for: vm).appendingPathComponent(vm.efiVarsFileName)
    }

    func loadAll() {
        ensureDirectories()
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(at: Self.vmsRootURL, includingPropertiesForKeys: nil) else {
            return
        }
        var loaded: [VMConfig] = []
        let decoder = JSONDecoder()
        for entry in entries {
            let cfgURL = entry.appendingPathComponent("config.json")
            if let data = try? Data(contentsOf: cfgURL),
               let cfg = try? decoder.decode(VMConfig.self, from: data) {
                loaded.append(cfg)
            }
        }
        vms = loaded.sorted { $0.createdAt > $1.createdAt }
    }

    func save(_ vm: VMConfig) throws {
        let dir = vmDirectory(for: vm)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(vm)
        try data.write(to: dir.appendingPathComponent("config.json"), options: .atomic)
        if let idx = vms.firstIndex(where: { $0.id == vm.id }) {
            vms[idx] = vm
        } else {
            vms.insert(vm, at: 0)
        }
    }

    func createVMWithDisk(_ config: VMConfig) async throws -> VMConfig {
        let freeBytes = Self.availableDiskBytes()
        if freeBytes > 0 && freeBytes < 512 * 1024 * 1024 {
            throw NSError(domain: "WinARM", code: 30, userInfo: [
                NSLocalizedDescriptionKey: "Недостаточно свободного места на iPhone (< 512 МБ). Освободите место в «Файлах» или настройках iOS."
            ])
        }

        var vm = config
        vm.diskFileName = vm.diskFormat == .qcow2 ? "disk.qcow2" : "disk.raw"
        let dir = vmDirectory(for: vm)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        do {
            let diskPath = diskURL(for: vm)
            let sizeBytes = UInt64(max(8, vm.diskSizeGB)) * 1024 * 1024 * 1024
            let fmt = vm.diskFormat
            try await Task.detached(priority: .userInitiated) {
                if fmt == .qcow2 {
                    try QCOW2Builder.createEmptyQCOW2(at: diskPath, virtualSizeBytes: sizeBytes)
                } else {
                    try QCOW2Builder.createSparseRAW(at: diskPath, sizeBytes: sizeBytes)
                }
            }.value

            try ensureEFIVars(for: vm)
            try save(vm)
            return vm
        } catch {
            // Roll back partial/corrupted container directory on failure
            try? fm.removeItem(at: dir)
            throw error
        }
    }

    nonisolated static func availableDiskBytes() -> Int64 {
        let vals = try? documentsURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return vals?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    func ensureUEFICodeFD() throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.firmwareCacheURL, withIntermediateDirectories: true)
        let cached = Self.firmwareCacheURL.appendingPathComponent("edk2-aarch64-code.fd")
        if fm.fileExists(atPath: cached.path),
           let attrs = try? fm.attributesOfItem(atPath: cached.path),
           let sz = attrs[.size] as? Int64, sz >= 64 * 1024 * 1024 {
            return cached
        }
        if let gzURL = Self.bundledFirmwareURL(named: "edk2-aarch64-code.fd.gz") {
            var nsErr: NSError? = nil
            if winarm_gunzip_file(gzURL.path, cached.path, &nsErr) {
                return cached
            }
            throw nsErr ?? NSError(domain: "WinARM", code: 22, userInfo: [
                NSLocalizedDescriptionKey: "Ошибка распаковки edk2-aarch64-code.fd.gz"
            ])
        }
        if let rawURL = Self.bundledFirmwareURL(named: "edk2-aarch64-code.fd") {
            return rawURL
        }
        throw NSError(domain: "WinARM", code: 10, userInfo: [
            NSLocalizedDescriptionKey: "Отсутствует прошивка edk2-aarch64-code.fd внутри бандла приложения."
        ])
    }

    func ensureEFIVars(for vm: VMConfig) throws {
        let dst = efiVarsURL(for: vm)
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            return
        }
        var data: Data? = nil
        if let gzURL = Self.bundledFirmwareURL(named: "edk2-arm-vars.fd.gz") {
            let tmp = dst.appendingPathExtension("seed")
            var nsErr: NSError? = nil
            if winarm_gunzip_file(gzURL.path, tmp.path, &nsErr) {
                data = try? Data(contentsOf: tmp)
                try? fm.removeItem(at: tmp)
            }
        } else if let bundled = Self.bundledFirmwareURL(named: "edk2-arm-vars.fd") {
            data = try Data(contentsOf: bundled)
        }

        if var padded = data {
            // QEMU virt pflash expects exactly 64 MiB (67,108,864 bytes) for AAVMF vars.
            let targetSize = 64 * 1024 * 1024
            if padded.count < targetSize {
                padded.append(contentsOf: repeatElement(0, count: targetSize - padded.count))
            }
            try padded.write(to: dst, options: .atomic)
        } else {
            try QCOW2Builder.createSparseRAW(at: dst, sizeBytes: 64 * 1024 * 1024)
        }
    }

    static func bundledFirmwareURL(named fileName: String) -> URL? {
        if let url = Bundle.main.resourceURL?.appendingPathComponent("Firmware").appendingPathComponent(fileName),
           FileManager.default.fileExists(atPath: url.path) {
            return url
        }
        return nil
    }

    func delete(_ vm: VMConfig) {
        try? FileManager.default.removeItem(at: vmDirectory(for: vm))
        vms.removeAll { $0.id == vm.id }
    }

    func diskActualSizeString(for vm: VMConfig) -> String {
        let url = diskURL(for: vm)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let sz = attrs[.size] as? Int64 else {
            return "—"
        }
        return ByteCountFormatter.string(fromByteCount: sz, countStyle: .file)
    }
}
