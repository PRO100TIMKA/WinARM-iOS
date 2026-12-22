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
        var vm = config
        vm.diskFileName = vm.diskFormat == .qcow2 ? "disk.qcow2" : "disk.raw"
        let dir = vmDirectory(for: vm)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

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
    }

    func ensureEFIVars(for vm: VMConfig) throws {
        let dst = efiVarsURL(for: vm)
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            return
        }
        if let bundled = Self.bundledFirmwareURL(named: "edk2-arm-vars.fd") {
            let data = try Data(contentsOf: bundled)
            // QEMU virt pflash expects exactly 64 MiB (67,108,864 bytes) for AAVMF vars.
            let targetSize = 64 * 1024 * 1024
            var padded = data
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
