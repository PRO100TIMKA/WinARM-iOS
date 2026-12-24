import SwiftUI

struct VMSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var images: ImageManager
    @EnvironmentObject var jit: JITManager

    @State var vm: VMConfig
    @State private var newHostPort = ""
    @State private var newGuestPort = ""
    @State private var saveError: String? = nil

    var body: some View {
        NavigationView {
            Form {
                Section("Процессор и память") {
                    TextField("Название", text: $vm.name)
                    Stepper("Ядра CPU: \(vm.cpuCores)", value: $vm.cpuCores, in: 1...6)
                    Picker("Профиль CPU", selection: $vm.cpuProfile) {
                        ForEach(CPUProfile.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    VStack(alignment: .leading) {
                        HStack {
                            Text("RAM")
                            Spacer()
                            Text("\(vm.ramMB) MB").font(.body.monospaced())
                        }
                        Slider(value: Binding(
                            get: { Double(vm.ramMB) },
                            set: { vm.ramMB = Int($0 / 256) * 256 }
                        ), in: 1024...8192, step: 256)
                    }
                    Stepper("TCG TB-кэш: \(vm.tbSizeMB) MB", value: $vm.tbSizeMB, in: 128...1024, step: 128)
                    let freeGB = Double(VMStore.availableDiskBytes()) / 1_073_741_824.0
                    Text(String(format: "Свободно на iPhone: %.1f ГБ", freeGB))
                        .font(.caption2)
                        .foregroundColor(freeGB > 0 && freeGB < 12 ? WinARMTheme.danger : WinARMTheme.textSecondary)
                }

                Section("Экран и Metal 3D") {
                    Picker("Видеоадаптер", selection: $vm.displayMode) {
                        ForEach(DisplayDeviceMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    if vm.displayMode.is3D {
                        Picker("Hostmem (Shared VRAM)", selection: $vm.gpuHostmemMB) {
                            Text("128 MB (минимум ОЗУ)").tag(128)
                            Text("256 MB (баланс iPhone 17)").tag(256)
                            Text("512 MB (риск Jetsam)").tag(512)
                        }
                        Toggle("Venus (Vulkan → MoltenVK)", isOn: $vm.enableVenus)
                        Toggle("Neptune (D3D11 → DXMT Metal)", isOn: $vm.enableNeptune)
                    }
                    Picker("Разрешение", selection: Binding(
                        get: { ResolutionPreset.presets.first { $0.width == vm.displayWidth && $0.height == vm.displayHeight } ?? ResolutionPreset.presets[0] },
                        set: { p in vm.displayWidth = p.width; vm.displayHeight = p.height }
                    )) {
                        ForEach(ResolutionPreset.presets) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    Picker("Частота ProMotion", selection: $vm.targetFPS) {
                        Text("60 Hz").tag(60)
                        Text("120 Hz").tag(120)
                    }
                    Stepper("Масштаб DPI (реком.): \(vm.dpiScalePercent)%", value: $vm.dpiScalePercent, in: 100...250, step: 25)
                }

                Section("Диск и приводы ISO") {
                    Picker("Контроллер диска", selection: $vm.storageBus) {
                        ForEach(StorageBus.allCases) { b in
                            Text(b.displayName).tag(b)
                        }
                    }
                    Picker("Windows 11 ISO", selection: $vm.installISOFileName) {
                        Text("Нет").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                    if let iso = vm.installISOFileName?.lowercased(),
                       iso.contains("gpu_drivers") || iso.contains("virtio") || iso.contains("unattend") {
                        Text("⚠️ Выбран диск драйверов/unattend вместо Windows 11! Выберите tiny11_25H2_Oct25_arm64.iso.")
                            .font(.caption2)
                            .foregroundColor(WinARMTheme.danger)
                    }
                    Picker("Драйверы VirtIO ISO", selection: $vm.driversISOFileName) {
                        Text("Нет").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                    if let iso = vm.installISOFileName, iso == vm.driversISOFileName {
                        Text("⚠️ Windows 11 ISO и Драйверы VirtIO ISO указывают на один и тот же файл.")
                            .font(.caption2)
                            .foregroundColor(WinARMTheme.warn)
                    }
                    Picker("Unattend ISO", selection: $vm.unattendISOFileName) {
                        Text("Нет").tag(String?.none)
                        ForEach(images.localImages) { img in
                            Text(img.fileName).tag(String?.some(img.fileName))
                        }
                    }
                    Toggle("Загружаться с ISO первым", isOn: $vm.bootFromISOFirst)
                }

                Section("Сеть, звук и общие папки") {
                    Picker("Сеть", selection: $vm.networkMode) {
                        ForEach(NetworkMode.allCases) { n in
                            Text(n.displayName).tag(n)
                        }
                    }
                    Toggle("Звук VirtIO-Sound → AVAudioEngine", isOn: $vm.enableAudio)
                    Toggle("Общая папка WebDAV (10.0.2.2:8088)", isOn: $vm.enableSharedFolderWebDAV)
                    Toggle("VirtIO-9p (для Linux/совмест. гостей)", isOn: $vm.enable9pShare)

                    ForEach(vm.portForwards) { rule in
                        Text("\(rule.isUDP ? "UDP" : "TCP") host:\(rule.hostPort) → guest:\(rule.guestPort)")
                            .font(.caption.monospaced())
                    }
                    .onDelete { offsets in
                        vm.portForwards.remove(atOffsets: offsets)
                    }

                    HStack {
                        TextField("Host port", text: $newHostPort).keyboardType(.numberPad)
                        TextField("Guest port", text: $newGuestPort).keyboardType(.numberPad)
                        Button("Добавить") {
                            if let hp = Int(newHostPort), let gp = Int(newGuestPort), hp > 0, gp > 0 {
                                vm.portForwards.append(PortForwardRule(hostPort: hp, guestPort: gp))
                                newHostPort = ""
                                newGuestPort = ""
                            }
                        }
                    }
                }

                Section("Ввод и периферия") {
                    Picker("Режим экрана", selection: $vm.touchMode) {
                        ForEach(TouchInputMode.allCases) { m in
                            Text(m.displayName).tag(m)
                        }
                    }
                    Toggle("VirtIO-Input (дополнительно к USB HID)", isOn: $vm.useVirtIOInput)
                    Toggle("Маппинг Bluetooth геймпада", isOn: $vm.enableGamepadMapping)
                }

                Section("Доп. аргументы QEMU") {
                    TextField("Например: -serial stdio", text: $vm.extraQEMUArgs)
                        .font(.caption.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
            }
            .navigationTitle("Настройки ВМ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Сохранить") {
                        do {
                            try store.save(vm)
                            dismiss()
                        } catch {
                            saveError = error.localizedDescription
                        }
                    }
                    .bold()
                }
            }
            .alert("Ошибка сохранения", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .onAppear { images.scanLocalImages() }
        }
    }
}
