import SwiftUI
import UniformTypeIdentifiers

struct ImageManagerView: View {
    @EnvironmentObject var images: ImageManager
    @State private var customURLText = ""
    @State private var showMicrosoftPortal = false
    @State private var showPicker = false
    @State private var shaResults: [String: String] = [:]
    @State private var errorAlert: String? = nil

    var body: some View {
        List {
            if let msg = images.statusMessage {
                Section {
                    HStack {
                        Image(systemName: "info.circle.fill").foregroundColor(WinARMTheme.accent)
                        Text(msg).font(.caption)
                    }
                }
            }

            Section {
                Button {
                    showMicrosoftPortal = true
                } label: {
                    Label("Скачать Windows 11 ARM64 с Microsoft.com", systemImage: "safari.fill")
                        .font(.subheadline.bold())
                        .foregroundColor(WinARMTheme.accent)
                }

                HStack {
                    TextField("Прямая HTTPS-ссылка на .iso", text: $customURLText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .font(.caption)
                    Button("Скачать") {
                        let trimmed = customURLText.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let url = URL(string: trimmed), url.scheme?.hasPrefix("http") == true {
                            images.startDownload(url: url)
                            customURLText = ""
                        } else {
                            errorAlert = "Введите корректную ссылку http:// или https://"
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                Button {
                    showPicker = true
                } label: {
                    Label("Импортировать локальный .iso из «Файлы»", systemImage: "folder.badge.plus")
                }

                Button {
                    do {
                        _ = try images.generateUnattendISO()
                    } catch {
                        errorAlert = error.localizedDescription
                    }
                } label: {
                    Label("Сгенерировать win11-unattend.iso (обход TPM/SecureBoot)", systemImage: "wand.and.stars")
                }
            } header: {
                Text("Windows 11 ARM64 и подготовка")
            } footer: {
                Text("Свободно на iPhone: \(images.freeDiskSpaceString()). Microsoft выдаёт временную ссылку (~24 ч), поэтому встроенный браузер перехватит её в фоновый загрузчик с докачкой.")
            }

            Section("Драйверы VirtIO для Windows 11 ARM64") {
                ForEach(ImageManager.presets) { preset in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(preset.title).font(.subheadline.bold())
                            Text(preset.subtitle).font(.caption).foregroundColor(WinARMTheme.textSecondary)
                        }
                        Spacer()
                        if images.url(for: preset.fileName) != nil {
                            Image(systemName: "checkmark.circle.fill").foregroundColor(WinARMTheme.ok)
                        } else {
                            Button("Скачать") {
                                images.startDownload(url: preset.url, suggestedFileName: preset.fileName)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                    }
                }
            }

            if !images.activeDownloads.isEmpty {
                Section("Активные загрузки") {
                    ForEach(images.activeDownloads) { dl in
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(dl.fileName).font(.caption.bold()).lineLimit(1)
                                Spacer()
                                if dl.speedBytesPerSec > 0 {
                                    Text(String(format: "%.1f MB/s", dl.speedBytesPerSec / 1_048_576))
                                        .font(.caption2.monospaced())
                                        .foregroundColor(WinARMTheme.accent)
                                }
                            }
                            ProgressView(value: dl.progress)
                            HStack {
                                Text(dl.formattedProgress).font(.caption2).foregroundColor(WinARMTheme.textSecondary)
                                Spacer()
                                Button(dl.isPaused ? "Продолжить" : "Пауза") {
                                    if dl.isPaused {
                                        let match = ImageManager.presets.first { $0.fileName == dl.fileName }?.url
                                        images.resumeDownload(fileName: dl.fileName, originalURL: match)
                                    } else {
                                        images.pauseDownload(fileName: dl.fileName)
                                    }
                                }
                                .font(.caption2.bold())
                                Button("Отмена", role: .destructive) {
                                    images.cancelDownload(fileName: dl.fileName)
                                }
                                .font(.caption2.bold())
                            }
                            if let err = dl.errorMessage {
                                Text(err).font(.caption2).foregroundColor(WinARMTheme.danger)
                            }
                        }
                    }
                }
            }

            Section("Образы в Documents/Images/") {
                if images.localImages.isEmpty {
                    Text("Пока нет скачанных образов").foregroundColor(WinARMTheme.textSecondary)
                } else {
                    ForEach(images.localImages) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Image(systemName: "opticaldisc.fill").foregroundColor(WinARMTheme.accent)
                                Text(entry.fileName).font(.subheadline).lineLimit(1)
                                Spacer()
                                Text(entry.formattedSize).font(.caption).foregroundColor(WinARMTheme.textSecondary)
                            }
                            if let hash = shaResults[entry.fileName] {
                                Text("SHA-256: \(hash)")
                                    .font(.caption2.monospaced())
                                    .foregroundColor(WinARMTheme.ok)
                                    .lineLimit(2)
                            } else {
                                Button("Проверить SHA-256") {
                                    Task {
                                        if let h = await images.computeSHA256(for: entry) {
                                            shaResults[entry.fileName] = h
                                        }
                                    }
                                }
                                .font(.caption2)
                            }
                        }
                    }
                    .onDelete { offsets in
                        for i in offsets {
                            images.deleteImage(images.localImages[i])
                        }
                    }
                }
            }
        }
        .navigationTitle("Образы и драйверы")
        .sheet(isPresented: $showMicrosoftPortal) {
            MicrosoftISOWebView { url, suggestedName in
                images.startDownload(url: url, suggestedFileName: suggestedName)
            }
        }
        .sheet(isPresented: $showPicker) {
            let isoType = UTType(filenameExtension: "iso") ?? .data
            DocumentPicker(allowedTypes: [isoType, .data]) { url in
                do {
                    try images.importLocalISO(from: url)
                } catch {
                    errorAlert = error.localizedDescription
                }
            }
        }
        .alert("Ошибка", isPresented: Binding(get: { errorAlert != nil }, set: { if !$0 { errorAlert = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorAlert ?? "")
        }
        .onAppear { images.scanLocalImages() }
    }
}
