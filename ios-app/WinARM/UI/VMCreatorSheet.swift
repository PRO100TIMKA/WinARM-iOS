import SwiftUI

struct VMCreatorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var images: ImageManager
    @EnvironmentObject var jit: JITManager

    @State private var config: VMConfig = VMConfig()
    @State private var isCreating = false
    @State private var errorMsg: String? = nil

    var body: some View {
        NavigationView {
            Form {
                Section("Профиль iPhone 17 Pro Max") {
                    TextField("Название ВМ", text: $config.name)
                    Stepper("Ядер CPU: \(config.cpuCores)", value: $config.cpuCores, in: 1...6)
                    VStack(alignment: .leading) {
                        HStack {
                            Text("Оперативная память (RAM)")
                            Spacer()
                            Text("\(config.ramMB) MB")
                                .font(.body.monospaced())
                                .foregroundColor(config.ramMB > jit.recommendedMaxVMRAMMB ? WinARMTheme.warn : WinARMTheme.accent)
                        }
                        Slider(value: Binding(
                            get: { Double(config.ramMB) },
                            set: { config.ramMB = Int($0 / 256) * 256 }
                        ), in: 1024...8192, step: 256)
                        Text("Безопасно сейчас (Jetsam): до \(jit.recommendedMaxVMRAMMB) MB из \(jit.physicalRAMMB) MB")
                            .font(.caption2)
                            .foregroundColor(WinARMTheme.textSecondary)
                    }
                    Stepper("Виртуальный диск: \(config.diskSizeGB) GB", value: $config.diskSizeGB, in: 16...256, step: 8)
                    let freeGB = Double(VMStore.availableDiskBytes()) / 1_073_741_824.0
                    Text(String(format: "Свободно на iPhone: %.1f ГБ (для установки Win11 нужно ~12–15 ГБ)", freeGB))
                        .font(.caption2)
                        .foregroundColor(freeGB > 0 && freeGB < 12 ? WinARMTheme.danger : WinARMTheme.textSecondary)
                    Picker("Формат диска", selection: $config.diskFormat) {
                        ForEach(DiskFormat.allCases) { f in
                            Text(f.displayName).tag(f)
                        }
                    }
                    Picker("Шина диска", selection: $config.storageBus) {
                        ForEach(StorageBus.allCases) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                }

                Section("Графика и частота ProMotion") {
                    Picker("Адаптер", selection: $config.displayMode) {
                        ForEach(DisplayDeviceMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    if config.displayMode.is3D {
                        Picker("Hostmem (Shared VRAM)", selection: $config.gpuHostmemMB) {
                            Text("128 MB (минимум ОЗУ)").tag(128)
                            Text("256 MB (баланс iPhone 17)").tag(256)
                            Text("512 MB (риск Jetsam)").tag(512)
                        }
                        Toggle("Venus (Vulkan → MoltenVK)", isOn: $config.enableVenus)
                        Toggle("Neptune (D3D11 → DXMT Metal)", isOn: $config.enableNeptune)
                    }
                    Picker("Разрешение", selection: Binding(
                        get: { ResolutionPreset.presets.first { $0.width == config.displayWidth && $0.height == config.displayHeight } ?? ResolutionPreset.presets[0] },
                        set: { p in config.displayWidth = p.width; config.displayHeight = p.height }
                    )) {
                        ForEach(ResolutionPreset.presets) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    Picker("Частота экрана", selection: $config.targetFPS) {
                        Text("60 Hz (экономия батареи)").tag(60)
                        Text("120 Hz (ProMotion)").tag(120)
                    }
                }

                Section("Образы установки (необязательно сейчас)") {
                    Picker("Windows 11 ISO", selection: $config.installISOFileName) {
                        Text("Не выбран").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                    if let iso = config.installISOFileName?.lowercased(),
                       iso.contains("gpu_drivers") || iso.contains("virtio") || iso.contains("unattend") {
                        Text("⚠️ Выбран диск драйверов/unattend вместо Windows 11! Выберите tiny11_25H2_Oct25_arm64.iso.")
                            .font(.caption2)
                            .foregroundColor(WinARMTheme.danger)
                    }
                    Picker("Драйверы VirtIO ISO", selection: $config.driversISOFileName) {
                        Text("Не выбран").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                    if let iso = config.installISOFileName, iso == config.driversISOFileName {
                        Text("⚠️ Windows 11 ISO и Драйверы VirtIO ISO указывают на один и тот же файл.")
                            .font(.caption2)
                            .foregroundColor(WinARMTheme.warn)
                    }
                    Picker("Unattend / обход TPM ISO", selection: $config.unattendISOFileName) {
                        Text("Автосоздать win11-unattend.iso").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                }

                if let err = errorMsg {
                    Section {
                        Text(err).foregroundColor(WinARMTheme.danger).font(.caption)
                    }
                }
            }
            .navigationTitle("Новая ВМ Win11 ARM64")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        createVM()
                    } label: {
                        if isCreating { ProgressView() } else { Text("Создать").bold() }
                    }
                    .disabled(isCreating)
                }
            }
            .onAppear {
                jit.refresh()
                config = VMConfig.iPhone17ProMaxPreset(ramBudgetMB: jit.recommendedMaxVMRAMMB)
                if jit.isTCIBuild && config.ramMB > 4096 {
                    config.ramMB = 4096
                }
                if jit.isTCIBuild {
                    config.targetFPS = 60
                    config.tbSizeMB = jit.tcgMode == "tcti" ? 384 : 256
                }
                if let winISO = images.localImages.first(where: {
                    let n = $0.fileName.lowercased()
                    return (n.contains("win11") || n.contains("windows") || n.contains("tiny11")) && !n.contains("unattend") && !n.contains("gpu_drivers") && !n.contains("virtio") && !n.contains("guest-tools")
                }) {
                    config.installISOFileName = winISO.fileName
                }
                if let drvISO = images.localImages.first(where: {
                    $0.fileName.lowercased().contains("ios_gpu_drivers")
                }) ?? images.localImages.first(where: {
                    let n = $0.fileName.lowercased()
                    return n.contains("virtio") || n.contains("guest-tools")
                }) {
                    config.driversISOFileName = drvISO.fileName
                }
                if let unISO = images.localImages.first(where: { $0.fileName.lowercased().contains("unattend") }) {
                    config.unattendISOFileName = unISO.fileName
                }
            }
        }
    }

    private func createVM() {
        isCreating = true
        errorMsg = nil
        Task {
            do {
                var finalConfig = config
                if finalConfig.unattendISOFileName == nil {
                    let url = try images.generateUnattendISO()
                    finalConfig.unattendISOFileName = url.lastPathComponent
                }
                _ = try await store.createVMWithDisk(finalConfig)
                await MainActor.run {
                    isCreating = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isCreating = false
                    errorMsg = error.localizedDescription
                }
            }
        }
    }
}
