import SwiftUI

struct VirtualKeyboardBar: View {
    @ObservedObject var input: InputManager
    @State private var textDraft: String = ""
    @State private var showFnRow: Bool = false

    private let fnKeys: [(String, QKeyCode)] = [
        ("F1", .f1), ("F2", .f2), ("F3", .f3), ("F4", .f4),
        ("F5", .f5), ("F6", .f6), ("F7", .f7), ("F8", .f8),
        ("F9", .f9), ("F10", .f10), ("F11", .f11), ("F12", .f12),
    ]

    var body: some View {
        VStack(spacing: 6) {
            // Text input sender for quick typing into Windows dialogs/passwords
            HStack(spacing: 8) {
                TextField("Введите текст и нажмите Отправить...", text: $textDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.1))
                    .cornerRadius(8)
                    .foregroundColor(.white)
                    .font(.caption)

                Button("Ввод") {
                    if !textDraft.isEmpty {
                        input.sendText(textDraft)
                        textDraft = ""
                    } else {
                        input.tapKey(.ret)
                    }
                }
                .font(.caption.bold())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(WinARMTheme.accent)
                .foregroundColor(.white)
                .cornerRadius(8)
            }

            if showFnRow {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(fnKeys, id: \.0) { label, code in
                            keyCap(label) { input.tapKey(code) }
                        }
                    }
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    keyCap("Esc") { input.tapKey(.esc) }
                    keyCap("Tab") { input.tapKey(.tab) }
                    stickyKey("Win", isOn: $input.winSticky)
                    stickyKey("Ctrl", isOn: $input.ctrlSticky)
                    stickyKey("Alt", isOn: $input.altSticky)
                    stickyKey("Shift", isOn: $input.shiftSticky)
                    keyCap("CAD") { input.sendCombo([.ctrl, .alt, .delete]) }
                    keyCap("Alt+Tab") { input.sendCombo([.alt, .tab]) }
                    keyCap("Win+R") { input.sendCombo([.metaL, .r]) }
                    keyCap("Del") { input.tapKey(.delete) }
                    keyCap("BS") { input.tapKey(.backspace) }
                    keyCap("Enter") { input.tapKey(.ret) }
                    keyCap("↑") { input.tapKey(.up) }
                    keyCap("↓") { input.tapKey(.down) }
                    keyCap("←") { input.tapKey(.left) }
                    keyCap("→") { input.tapKey(.right) }
                    keyCap(showFnRow ? "F1-12 ▾" : "F1-12 ▸") { showFnRow.toggle() }
                    keyCap("ПКМ") { input.clickButton(2) }
                }
            }
        }
        .padding(8)
        .background(Color.black.opacity(0.82))
        .cornerRadius(12)
    }

    private func keyCap(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption2.bold())
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.14))
                .foregroundColor(.white)
                .cornerRadius(6)
        }
    }

    private func stickyKey(_ title: String, isOn: Binding<Bool>) -> some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            Text(title)
                .font(.caption2.bold())
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(isOn.wrappedValue ? WinARMTheme.accent : Color.white.opacity(0.14))
                .foregroundColor(.white)
                .cornerRadius(6)
        }
    }
}
