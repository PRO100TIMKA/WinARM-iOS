import SwiftUI

struct JITGuideSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var jit: JITManager
    @State private var copied = false

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Live diagnostics
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Image(systemName: jit.status == .unavailable ? "bolt.slash.fill" : "bolt.fill")
                                .foregroundColor(statusColor)
                            Text(jit.status.title)
                                .font(.headline)
                            Spacer()
                            Button("Обновить") { jit.refresh() }
                                .font(.caption.bold())
                        }
                        Divider().background(Color.white.opacity(0.1))
                        diagRow("CS_DEBUGGED", jit.csDebugged ? "YES" : "NO")
                        diagRow("P_TRACED (отладчик)", jit.pTraced ? "YES" : "NO")
                        diagRow("cs_flags", jit.csFlagsHex)
                        diagRow("Режим iOS", jit.isIOS26Plus ? "iOS 26+ (TXM brk #0x69)" : "iOS 16–25 (Classic CS_DEBUGGED)")
                        diagRow("ОЗУ устройства", "\(jit.physicalRAMMB) MB")
                        diagRow("Доступно процессу (Jetsam)", "\(jit.availableRAMMB) MB")
                        diagRow("increased-memory-limit", jit.hasIncreasedMemoryLimitLikely ? "Активен" : "Ограничено системой")
                        diagRow("Макс. безопасная RAM ВМ", "\(jit.recommendedMaxVMRAMMB) MB")
                    }
                    .glassCard()

                    // Activation steps
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Как включить JIT на iPhone 17 Pro Max (iOS 26+)")
                            .font(.subheadline.bold())
                        Text("""
                        1. Включите «Режим разработчика» в Настройках iOS → Конфиденциальность.
                        2. Установите **StikDebug** и **LocalDevVPN** (один раз создайте файл сопряжения `.mobiledevicepairing` через `idevice_pair` / `iLoader`).
                        3. Включите **LocalDevVPN**.
                        4. Скопируйте скрипт `winarm-stikdebug.js` ниже и привяжите его к WinARM в StikDebug (перехватывает `brk #0x69` из QEMU `tcg/region.c` для TXM).
                        5. Запустите WinARM через **StikDebug → Enable JIT** (на iOS 17–25 также работает AltJIT / SideStore).
                        """)
                        .font(.footnote)
                        .foregroundColor(WinARMTheme.textSecondary)

                        HStack(spacing: 10) {
                            Button {
                                UIPasteboard.general.string = jit.loadStikDebugScript()
                                copied = true
                                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { copied = false }
                            } label: {
                                Label(copied ? "Скопировано!" : "Копировать JS-скрипт", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .font(.footnote.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(WinARMTheme.accent)
                                    .foregroundColor(.white)
                                    .cornerRadius(10)
                            }
                        }
                    }
                    .glassCard()

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Честно о производительности и 3D")
                            .font(.subheadline.bold())
                        Text("Без JIT QEMU не сможет выполнять динамическую трансляцию TCG. После активации JIT через StikDebug используется многопоточный TCG (`-accel tcg,thread=multi`). В текущей сборке вывод идёт через Metal (`virtio-ramfb` / `virtio-gpu-pci` 2D); официальный драйвер `virtio-win` ARM64 пока не включает стабильный Direct3D/VirGL 3D-ускоритель для Windows 11 ARM64.")
                            .font(.caption)
                            .foregroundColor(WinARMTheme.textSecondary)
                    }
                    .glassCard()
                }
                .padding(16)
            }
            .background(WinARMTheme.bg.ignoresSafeArea())
            .navigationTitle("JIT и память")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .onAppear { jit.refresh() }
        }
    }

    private var statusColor: Color {
        switch jit.status {
        case .active: return WinARMTheme.ok
        case .txmReady: return WinARMTheme.accent
        case .unavailable: return WinARMTheme.warn
        }
    }

    private func diagRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key).font(.caption).foregroundColor(WinARMTheme.textSecondary)
            Spacer()
            Text(value).font(.caption.monospaced()).foregroundColor(.white)
        }
    }
}
