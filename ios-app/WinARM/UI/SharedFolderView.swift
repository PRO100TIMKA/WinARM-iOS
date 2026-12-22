import SwiftUI
import UniformTypeIdentifiers

struct SharedFolderView: View {
    @EnvironmentObject var server: SharedFolderServer
    @State private var showPicker = false

    var body: some View {
        List {
            Section {
                HStack {
                    Circle()
                        .fill(server.isRunning ? WinARMTheme.ok : WinARMTheme.warn)
                        .frame(width: 10, height: 10)
                    VStack(alignment: .leading) {
                        Text(server.isRunning ? "Сервер запущен" : "Сервер остановлен")
                            .font(.subheadline.bold())
                        Text("Из Windows 11: http://10.0.2.2:\(server.port)/")
                            .font(.caption.monospaced())
                            .foregroundColor(WinARMTheme.textSecondary)
                    }
                    Spacer()
                    Button(server.isRunning ? "Стоп" : "Старт") {
                        if server.isRunning { server.stop() } else { server.start() }
                    }
                    .buttonStyle(.borderedProminent)
                }
                if let err = server.lastError {
                    Text(err).font(.caption).foregroundColor(WinARMTheme.danger)
                }
            } header: {
                Text("WebDAV / HTTP мост (SLIRP NAT)")
            } footer: {
                Text("Работает поверх SLIRP без установки дополнительных драйверов в Windows. Также файлы видны в приложении «Файлы» → WinARM → Shared.")
            }

            Section("Файлы в Documents/Shared/") {
                if server.sharedFiles.isEmpty {
                    Text("Папка пуста").foregroundColor(WinARMTheme.textSecondary)
                } else {
                    ForEach(server.sharedFiles, id: \.path) { u in
                        HStack {
                            Image(systemName: "doc.fill").foregroundColor(WinARMTheme.accent)
                            Text(u.lastPathComponent).lineLimit(1)
                            Spacer()
                            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                            Text(ByteCountFormatter.string(fromByteCount: Int64(sz), countStyle: .file))
                                .font(.caption)
                                .foregroundColor(WinARMTheme.textSecondary)
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets {
                            server.deleteFile(server.sharedFiles[i])
                        }
                    }
                }
            }
        }
        .navigationTitle("Общая папка")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button {
                    showPicker = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showPicker) {
            DocumentPicker(allowedTypes: [.item]) { url in
                try? server.importFile(from: url)
            }
        }
        .onAppear { server.refreshFiles() }
    }
}
