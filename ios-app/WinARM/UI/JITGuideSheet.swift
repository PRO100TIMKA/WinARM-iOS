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
                        diagRow("Режим iOS", jit.tcgMode == "tcti" ? "Без JIT (AArch64 TCTI — движок UTM SE)" : (jit.isTCIBuild ? "Без JIT (QEMU TCI интерпретатор)" : (jit.isIOS26Plus ? "iOS 26+ (TXM brk #0x69)" : "iOS 16–25 (Classic CS_DEBUGGED)")))
                        diagRow("Лог последнего запуска", "Documents/last_boot.log")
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
                        Text("Честно о производительности и режиме без JIT")
                            .font(.subheadline.bold())
                        Text(jit.tcgMode == "tcti"
                             ? "Эта сборка использует AArch64 TCTI (--enable-tcg-threaded-interpreter, как в UTM SE): потоковые нативные ARM64-гаджеты с NEON/SIMD без PROT_EXEC и brk #0x69. Работает без StikDebug и заметно быстрее обычного TCI (примерно в 2–4×), хотя всё равно медленнее нативного JIT."
                             : (jit.isTCIBuild
                                ? "Эта сборка собрана с QEMU TCI (--enable-tcg-interpreter): работает без StikDebug и LocalDevVPN, без вылетов из-за отсутствия JIT."
                                : "Без JIT нативная сборка QEMU TCG не может выполнять динамически сгенерированный код и закрывается iOS. Для максимальной скорости активируйте JIT через StikDebug + LocalDevVPN."))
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
        case .active, .tctiNoJIT, .tciNoJIT: return WinARMTheme.ok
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
