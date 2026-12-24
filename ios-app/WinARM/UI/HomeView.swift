import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var images: ImageManager
    @EnvironmentObject var jit: JITManager
    @EnvironmentObject var sharedServer: SharedFolderServer

    @State private var showCreator = false
    @State private var showJITGuide = false
    @State private var showLastLog = false
    @State private var editingVM: VMConfig? = nil
    @State private var runningVM: VMConfig? = nil
    @State private var deletingVM: VMConfig? = nil
    @State private var showRestartHint = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 14) {
                    jitBanner
                    if showRestartHint {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .foregroundColor(WinARMTheme.warn)
                            Text("QEMU уже запускалась в этой сессии. Перед повторным запуском ВМ полностью закройте и заново откройте WinARM.")
                                .font(.caption)
                                .foregroundColor(.white)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glassCard()
                    }
                    quickActions
                    vmListSection
                    Button {
                        showLastLog = true
                    } label: {
                        Label("Последний лог запуска (last_boot.log)", systemImage: "doc.text.magnifyingglass")
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.08))
                            .foregroundColor(WinARMTheme.textSecondary)
                            .cornerRadius(10)
                    }
                }
                .padding(16)
            }
            .background(WinARMTheme.bg.ignoresSafeArea())
            .navigationTitle("WinARM")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button {
                        showCreator = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundColor(WinARMTheme.accent)
                    }
                }
            }
            .sheet(isPresented: $showCreator) {
                VMCreatorSheet()
            }
            .sheet(isPresented: $showJITGuide) {
                JITGuideSheet()
            }
            .sheet(isPresented: $showLastLog) {
                LastBootLogSheet()
            }
            .sheet(item: $editingVM) { vm in
                VMSettingsView(vm: vm)
            }
            .fullScreenCover(item: $runningVM) { vm in
                VMRunView(vm: vm)
            }
            .onAppear {
                jit.refresh()
                images.scanLocalImages()
                showRestartHint = WinARMQEMUBridgeHost.hasRunQEMUInCurrentProcess()
            }
            .confirmationDialog(
                "Удалить виртуальную машину?",
                isPresented: Binding(get: { deletingVM != nil }, set: { if !$0 { deletingVM = nil } }),
                titleVisibility: .visible
            ) {
                Button("Удалить безвозвратно", role: .destructive) {
                    if let target = deletingVM {
                        store.delete(target)
                    }
                    deletingVM = nil
                }
                Button("Отмена", role: .cancel) { deletingVM = nil }
            } message: {
                Text("Виртуальный диск \(deletingVM?.name ?? "") будет удалён из Documents/VMs/.")
            }
        }
    }

    private var jitBanner: some View {
        Button {
            showJITGuide = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: jit.status == .unavailable ? "bolt.slash.fill" : "bolt.fill")
                    .font(.title2)
                    .foregroundColor(jitColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(jit.status.title)
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                    Text("ОЗУ доступно: \(jit.availableRAMMB) / \(jit.physicalRAMMB) MB · Реком. ВМ: до \(jit.recommendedMaxVMRAMMB) MB")
                        .font(.caption)
                        .foregroundColor(WinARMTheme.textSecondary)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundColor(WinARMTheme.textSecondary)
            }
            .glassCard()
        }
        .buttonStyle(.plain)
    }

    private var quickActions: some View {
        HStack(spacing: 10) {
            NavigationLink(destination: ImageManagerView()) {
                VStack(spacing: 6) {
                    Image(systemName: "opticaldisc.fill")
                        .font(.title3)
                        .foregroundColor(WinARMTheme.accent)
                    Text("Образы и VirtIO")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Text("\(images.localImages.count) файлов")
                        .font(.caption2)
                        .foregroundColor(WinARMTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .glassCard()
            }

            NavigationLink(destination: SharedFolderView()) {
                VStack(spacing: 6) {
                    Image(systemName: "folder.fill.badge.gearshape")
                        .font(.title3)
                        .foregroundColor(sharedServer.isRunning ? WinARMTheme.ok : WinARMTheme.accent)
                    Text("Общая папка")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                    Text(sharedServer.isRunning ? "10.0.2.2:8088" : "Остановлена")
                        .font(.caption2)
                        .foregroundColor(WinARMTheme.textSecondary)
                }
                .frame(maxWidth: .infinity)
                .glassCard()
            }
        }
    }

    private var vmListSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("ВИРТУАЛЬНЫЕ МАШИНЫ")
                .font(.caption.bold())
                .foregroundColor(WinARMTheme.textSecondary)
                .padding(.horizontal, 4)

            if store.vms.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 42))
                        .foregroundColor(WinARMTheme.accent.opacity(0.8))
                    Text("Создайте Windows 11 ARM64")
                        .font(.headline)
                    Text("Пресет для iPhone 17 Pro Max: 4 ядра, до 5.5 GB RAM, 64 GB QCOW2, ProMotion 120 Hz Metal и автообход TPM/SecureBoot.")
                        .font(.caption)
                        .foregroundColor(WinARMTheme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        showCreator = true
                    } label: {
                        Label("Создать Windows 11 ARM64", systemImage: "plus")
                            .font(.subheadline.bold())
                            .padding(.horizontal, 18)
                            .padding(.vertical, 10)
                            .background(WinARMTheme.accent)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                    }
                }
                .frame(maxWidth: .infinity)
                .glassCard()
            } else {
                ForEach(store.vms) { vm in
                    vmCard(vm)
                }
            }
        }
    }

    private func vmCard(_ vm: VMConfig) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(vm.name).font(.headline)
                    Text("\(vm.cpuCores) CPU · \(vm.ramMB) MB RAM · \(vm.diskSizeGB) GB \(vm.diskFormat.rawValue.uppercased()) · \(vm.displayWidth)×\(vm.displayHeight) @ \(vm.targetFPS) Hz")
                        .font(.caption)
                        .foregroundColor(WinARMTheme.textSecondary)
                    Text("Адаптер: \(vm.displayMode.rawValue) · Диск: \(store.diskActualSizeString(for: vm))")
                        .font(.caption2)
                        .foregroundColor(WinARMTheme.textSecondary)
                }
                Spacer()
            }

            HStack(spacing: 8) {
                Button {
                    if WinARMQEMUBridgeHost.hasRunQEMUInCurrentProcess() {
                        showRestartHint = true
                    } else {
                        runningVM = vm
                    }
                } label: {
                    Label("Запустить", systemImage: "play.fill")
                        .font(.subheadline.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(WinARMTheme.accent)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }

                Button {
                    editingVM = vm
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .padding(10)
                        .background(Color.white.opacity(0.1))
                        .foregroundColor(.white)
                        .cornerRadius(10)
                }

                Button(role: .destructive) {
                    deletingVM = vm
                } label: {
                    Image(systemName: "trash")
                        .padding(10)
                        .background(WinARMTheme.danger.opacity(0.18))
                        .foregroundColor(WinARMTheme.danger)
                        .cornerRadius(10)
                }
            }
        }
        .glassCard()
    }

    private var jitColor: Color {
        switch jit.status {
        case .active, .tctiNoJIT, .tciNoJIT: return WinARMTheme.ok
        case .txmReady: return WinARMTheme.accent
        case .unavailable: return WinARMTheme.warn
        }
    }
}

private struct LastBootLogSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var byteCount = 0

    var body: some View {
        NavigationView {
            ScrollView {
                Text(text.isEmpty ? "Лог пуст" : text)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundColor(.green)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("last_boot.log (\(byteCount) B)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    HStack(spacing: 12) {
                        Button("Копировать") {
                            UIPasteboard.general.string = text
                        }
                        Button("Обновить") { reload() }
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .onAppear { reload() }
        }
    }

    private func reload() {
        let u = VMStore.documentsURL.appendingPathComponent("last_boot.log")
        if let data = try? Data(contentsOf: u) {
            byteCount = data.count
            text = String(decoding: data, as: UTF8.self)
        } else {
            byteCount = 0
            text = "Файл last_boot.log ещё не создан."
        }
    }
}
