import SwiftUI

struct VMRunView: View {
    let vm: VMConfig
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: VMStore
    @EnvironmentObject var images: ImageManager
    @EnvironmentObject var jit: JITManager
    @EnvironmentObject var sharedServer: SharedFolderServer

    @StateObject private var engine = QEMUEngine()
    @State private var showToolbar = true
    @State private var showKeyboard = false
    @State private var showLogs = false
    @State private var showISOSwap = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            MetalDisplayView(
                framebuffer: engine.framebuffer,
                targetFPS: vm.targetFPS,
                input: engine.input
            )
            .ignoresSafeArea()

            VStack(spacing: 8) {
                if showToolbar {
                    topBar
                        .transition(.move(edge: .top).combined(with: .opacity))
                } else {
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { showToolbar = true }
                        } label: {
                            Image(systemName: "chevron.down.circle.fill")
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.65))
                                .padding(8)
                        }
                    }
                }

                Spacer()

                if let err = engine.errorMessage {
                    VStack(spacing: 8) {
                        Text("Ошибка запуска ВМ").font(.headline).foregroundColor(WinARMTheme.danger)
                        Text(err).font(.caption).foregroundColor(.white).multilineTextAlignment(.center)
                        Button("Закрыть") { dismiss() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(16)
                    .background(Color.black.opacity(0.88))
                    .cornerRadius(14)
                    .padding()
                }

                if showLogs {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(engine.logs.enumerated()), id: \.offset) { idx, line in
                                    Text(line)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundColor(.green.opacity(0.9))
                                        .id(idx)
                                }
                            }
                            .padding(8)
                        }
                        .frame(height: 150)
                        .background(Color.black.opacity(0.85))
                        .cornerRadius(10)
                        .padding(.horizontal, 8)
                        .onChange(of: engine.logs.count) { count in
                            if count > 0 { proxy.scrollTo(count - 1, anchor: .bottom) }
                        }
                    }
                }

                if showKeyboard {
                    VirtualKeyboardBar(input: engine.input)
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                }
            }
        }
        .statusBarHidden(true)
        .onAppear {
            UIApplication.shared.isIdleTimerDisabled = true
            engine.start(vm: vm, store: store, images: images, jit: jit, sharedServer: sharedServer)
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            if engine.isRunning {
                engine.forceQuit()
            }
        }
        .confirmationDialog("Сменить ISO в cd0", isPresented: $showISOSwap) {
            Button("Извлечь диск", role: .destructive) {
                engine.swapCD(deviceId: "cd0", isoURL: nil)
            }
            ForEach(images.localImages) { img in
                Button(img.fileName) {
                    engine.swapCD(deviceId: "cd0", isoURL: img.url)
                }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var topBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                // Status pill
                HStack(spacing: 6) {
                    Circle()
                        .fill(engine.stats.jitLabel == "JIT OFF" ? WinARMTheme.warn : WinARMTheme.ok)
                        .frame(width: 7, height: 7)
                    Text("\(engine.stats.jitLabel) · \(engine.stats.renderBackend) · \(engine.stats.metalFPS) FPS · \(engine.stats.guestWidth)×\(engine.stats.guestHeight) · \(engine.stats.availableRAMMB)M")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.black.opacity(0.65))
                .cornerRadius(999)

                barBtn(engine.input.touchMode == .touchpad ? "Тачпад" : "Касание", icon: "hand.tap") {
                    engine.input.touchMode = engine.input.touchMode == .touchpad ? .directTouch : .touchpad
                }
                barBtn("Клавиши", icon: "keyboard", active: showKeyboard) {
                    withAnimation { showKeyboard.toggle() }
                }
                barBtn("ISO", icon: "opticaldisc") {
                    images.scanLocalImages()
                    showISOSwap = true
                }
                barBtn("CD Key", icon: "return") {
                    engine.input.sendBootCDKeys()
                }
                barBtn("Лог", icon: "terminal", active: showLogs) {
                    withAnimation { showLogs.toggle() }
                }
                barBtn("Сброс", icon: "arrow.clockwise") { engine.reset() }
                barBtn("ACPI Выкл", icon: "power") { engine.powerdown() }
                barBtn("Скрыть", icon: "chevron.up") {
                    withAnimation(.easeInOut(duration: 0.2)) { showToolbar = false }
                }
                Button {
                    engine.forceQuit()
                    dismiss()
                } label: {
                    Label("Выход", systemImage: "xmark.circle.fill")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(WinARMTheme.danger)
                        .foregroundColor(.white)
                        .cornerRadius(8)
                }
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
        }
    }

    private func barBtn(_ title: String, icon: String, active: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.caption.bold())
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(active ? WinARMTheme.accent : Color.white.opacity(0.16))
                .foregroundColor(.white)
                .cornerRadius(8)
        }
    }
}
