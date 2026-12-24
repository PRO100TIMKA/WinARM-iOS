import Foundation
import Combine
import CryptoKit

struct DownloadPreset: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let fileName: String
    let url: URL
}

struct ActiveDownload: Identifiable {
    let id: String
    let fileName: String
    var bytesWritten: Int64
    var totalBytes: Int64
    var speedBytesPerSec: Double
    var isPaused: Bool
    var errorMessage: String?

    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1.0, Double(bytesWritten) / Double(totalBytes))
    }

    var formattedProgress: String {
        let done = ByteCountFormatter.string(fromByteCount: bytesWritten, countStyle: .file)
        if totalBytes > 0 {
            let total = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)
            return "\(done) / \(total)"
        }
        return done
    }
}

final class ImageManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var localImages: [ISOEntry] = []
    @Published var activeDownloads: [ActiveDownload] = []
    @Published var statusMessage: String? = nil

    static let microsoftWin11PortalURL = URL(string: "https://www.microsoft.com/en-us/software-download/windows11arm64")!

    static let presets: [DownloadPreset] = [
        DownloadPreset(
            id: "ios-gpu-3d",
            title: "WinARM 3D GPU Drivers ARM64X",
            subtitle: "viogpu3d WDDM + Neptune (D3D11) + Venus (Vulkan) + автоустановщик",
            fileName: "ios_gpu_drivers_arm64.iso",
            url: URL(string: "https://github.com/PRO100TIMKA/WinARM-iOS/releases/download/latest/ios_gpu_drivers_arm64.iso")!
        ),
        DownloadPreset(
            id: "virtio-win",
            title: "virtio-win 0.1.302 ARM64",
            subtitle: "Официальные драйверы VirtIO (8.3 MB): Blk, Net, GPU-2D, Input, Sound",
            fileName: "virtio-win-0.1.302.iso",
            url: URL(string: "https://github.com/qemus/virtiso-arm/releases/download/v0.1.302-1/virtio-win-0.1.302.iso")!
        ),
        DownloadPreset(
            id: "utm-guest-tools",
            title: "Guest Tools 0.1.276 ARM64 (viogpu3d v0.6)",
            subtitle: "Подписанный пакет UTM (146 MB): VirtIO + viogpu3d + буфер обмена",
            fileName: "utm-guest-tools-0.1.276.iso",
            url: URL(string: "https://github.com/utmapp/viogpu-wddm/releases/download/v0.6/utm-guest-tools-0.1.276.iso")!
        ),
    ]

    private var session: URLSession!
    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var resumeDataMap: [String: Data] = [:]
    private var lastSample: [String: (time: Date, bytes: Int64)] = [:]
    private var fileNamesByTaskId: [Int: String] = [:]

    override init() {
        super.init()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 6
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        cleanupOrphanTempFiles()
        scanLocalImages()
    }

    private func cleanupOrphanTempFiles() {
        let dir = imagesDir()
        guard let items = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) else { return }
        for u in items {
            if u.pathExtension == "importing" || u.lastPathComponent.hasSuffix(".tmp") {
                try? FileManager.default.removeItem(at: u)
            }
        }
    }

    func imagesDir() -> URL {
        let dir = VMStore.imagesRootURL
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func url(for fileName: String) -> URL? {
        let u = imagesDir().appendingPathComponent(fileName)
        return FileManager.default.fileExists(atPath: u.path) ? u : nil
    }

    private func resumeFileURL(for fileName: String) -> URL {
        imagesDir().appendingPathComponent(".\(fileName).resume")
    }

    func scanLocalImages() {
        let dir = imagesDir()
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        var found: [ISOEntry] = []
        for u in items {
            let ext = u.pathExtension.lowercased()
            guard ext == "iso" || ext == "img" || ext == "vhdx" else { continue }
            let vals = try? u.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            let size = Int64(vals?.fileSize ?? 0)
            let mod = vals?.contentModificationDate ?? Date()
            found.append(ISOEntry(fileName: u.lastPathComponent, url: u, sizeBytes: size, modifiedAt: mod))
        }
        found.sort { $0.modifiedAt > $1.modifiedAt }
        DispatchQueue.main.async {
            self.localImages = found
        }
    }

    func startDownload(url: URL, suggestedFileName: String? = nil) {
        let rawName = suggestedFileName ?? url.lastPathComponent
        let cleanName = rawName.isEmpty || !rawName.lowercased().hasSuffix(".iso")
            ? "Windows11_ARM64.iso"
            : rawName

        DispatchQueue.main.async {
            if self.tasks[cleanName] != nil {
                return
            }
            let resumeURL = self.resumeFileURL(for: cleanName)
            let savedResume = self.resumeDataMap[cleanName] ?? (try? Data(contentsOf: resumeURL))
            let task: URLSessionDownloadTask
            if let data = savedResume {
                task = self.session.downloadTask(withResumeData: data)
                self.resumeDataMap[cleanName] = nil
                try? FileManager.default.removeItem(at: resumeURL)
            } else {
                task = self.session.downloadTask(with: url)
            }
            self.tasks[cleanName] = task
            self.fileNamesByTaskId[task.taskIdentifier] = cleanName
            self.lastSample[cleanName] = (Date(), 0)
            self.activeDownloads.removeAll { $0.id == cleanName }
            self.activeDownloads.append(ActiveDownload(
                id: cleanName,
                fileName: cleanName,
                bytesWritten: 0,
                totalBytes: 0,
                speedBytesPerSec: 0,
                isPaused: false,
                errorMessage: nil
            ))
            task.resume()
            self.statusMessage = "Загрузка начата: \(cleanName)"
        }
    }

    func pauseDownload(fileName: String) {
        guard let task = tasks[fileName] else { return }
        task.cancel { [weak self] data in
            guard let self = self else { return }
            if let data = data {
                self.resumeDataMap[fileName] = data
                try? data.write(to: self.resumeFileURL(for: fileName), options: .atomic)
            }
            DispatchQueue.main.async {
                self.tasks.removeValue(forKey: fileName)
                if let idx = self.activeDownloads.firstIndex(where: { $0.id == fileName }) {
                    self.activeDownloads[idx].isPaused = true
                    self.activeDownloads[idx].speedBytesPerSec = 0
                }
            }
        }
    }

    func resumeDownload(fileName: String, originalURL: URL? = nil) {
        if let data = resumeDataMap[fileName] ?? (try? Data(contentsOf: resumeFileURL(for: fileName))) {
            let task = session.downloadTask(withResumeData: data)
            tasks[fileName] = task
            fileNamesByTaskId[task.taskIdentifier] = fileName
            resumeDataMap[fileName] = nil
            try? FileManager.default.removeItem(at: resumeFileURL(for: fileName))
            if let idx = activeDownloads.firstIndex(where: { $0.id == fileName }) {
                activeDownloads[idx].isPaused = false
                activeDownloads[idx].errorMessage = nil
            }
            task.resume()
        } else if let url = originalURL {
            startDownload(url: url, suggestedFileName: fileName)
        }
    }

    func cancelDownload(fileName: String) {
        tasks[fileName]?.cancel()
        tasks.removeValue(forKey: fileName)
        resumeDataMap.removeValue(forKey: fileName)
        try? FileManager.default.removeItem(at: resumeFileURL(for: fileName))
        DispatchQueue.main.async {
            self.activeDownloads.removeAll { $0.id == fileName }
        }
    }

    func importLocalISO(from sourceURL: URL) throws {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }
        let srcSize = Int64((try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let freeBytes = VMStore.availableDiskBytes()
        if srcSize > 0 && freeBytes > 0 && freeBytes < srcSize + 256 * 1024 * 1024 {
            throw NSError(domain: "WinARM", code: 31, userInfo: [
                NSLocalizedDescriptionKey: "Недостаточно места для импорта (\(ByteCountFormatter.string(fromByteCount: srcSize, countStyle: .file))). Освободите память на iPhone."
            ])
        }
        let dst = imagesDir().appendingPathComponent(sourceURL.lastPathComponent)
        let tmp = imagesDir().appendingPathComponent("\(sourceURL.lastPathComponent).importing")
        let fm = FileManager.default
        try? fm.removeItem(at: tmp)
        do {
            try fm.copyItem(at: sourceURL, to: tmp)
            if fm.fileExists(atPath: dst.path) {
                try fm.removeItem(at: dst)
            }
            try fm.moveItem(at: tmp, to: dst)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        scanLocalImages()
        DispatchQueue.main.async {
            self.statusMessage = "Импортирован: \(dst.lastPathComponent)"
        }
    }

    func generateUnattendISO() throws -> URL {
        let dst = imagesDir().appendingPathComponent("win11-unattend.iso")
        try UnattendISOBuilder.buildWin11UnattendISO(to: dst)
        scanLocalImages()
        DispatchQueue.main.async {
            self.statusMessage = "Создан образ обхода TPM/SecureBoot + VirtIO postinstall: win11-unattend.iso"
        }
        return dst
    }

    func deleteImage(_ entry: ISOEntry) {
        try? FileManager.default.removeItem(at: entry.url)
        scanLocalImages()
    }

    func computeSHA256(for entry: ISOEntry) async -> String? {
        await Task.detached(priority: .utility) {
            guard let fh = try? FileHandle(forReadingFrom: entry.url) else { return nil }
            defer { try? fh.close() }
            var hasher = SHA256()
            while true {
                let chunk = fh.readData(ofLength: 1024 * 1024)
                if chunk.isEmpty { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }.value
    }

    func freeDiskSpaceString() -> String {
        let vals = try? imagesDir().resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        let bytes = vals?.volumeAvailableCapacityForImportantUsage ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    // MARK: URLSessionDownloadDelegate

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard let name = fileNamesByTaskId[downloadTask.taskIdentifier] else { return }
        let now = Date()
        var speed: Double = 0
        if let prev = lastSample[name] {
            let dt = now.timeIntervalSince(prev.time)
            if dt >= 0.4 {
                speed = Double(totalBytesWritten - prev.bytes) / dt
                lastSample[name] = (now, totalBytesWritten)
            } else {
                speed = -1
            }
        } else {
            lastSample[name] = (now, totalBytesWritten)
        }
        DispatchQueue.main.async {
            if let idx = self.activeDownloads.firstIndex(where: { $0.id == name }) {
                self.activeDownloads[idx].bytesWritten = totalBytesWritten
                self.activeDownloads[idx].totalBytes = totalBytesExpectedToWrite
                if speed >= 0 {
                    self.activeDownloads[idx].speedBytesPerSec = speed
                }
            }
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let name = fileNamesByTaskId[downloadTask.taskIdentifier] else { return }
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            DispatchQueue.main.async {
                self.tasks.removeValue(forKey: name)
                if let idx = self.activeDownloads.firstIndex(where: { $0.id == name }) {
                    self.activeDownloads[idx].errorMessage = "Ошибка сервера HTTP \(http.statusCode)"
                    self.activeDownloads[idx].speedBytesPerSec = 0
                }
            }
            return
        }
        let dst = imagesDir().appendingPathComponent(name)
        do {
            if FileManager.default.fileExists(atPath: dst.path) {
                try FileManager.default.removeItem(at: dst)
            }
            try FileManager.default.moveItem(at: location, to: dst)
            DispatchQueue.main.async {
                self.tasks.removeValue(forKey: name)
                self.activeDownloads.removeAll { $0.id == name }
                self.statusMessage = "Готово: \(name)"
                self.scanLocalImages()
            }
        } catch {
            DispatchQueue.main.async {
                self.tasks.removeValue(forKey: name)
                if let idx = self.activeDownloads.firstIndex(where: { $0.id == name }) {
                    self.activeDownloads[idx].errorMessage = error.localizedDescription
                }
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error = error as NSError?,
              let name = fileNamesByTaskId[task.taskIdentifier] else { return }
        if error.code == NSURLErrorCancelled { return }
        if let data = error.userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            resumeDataMap[name] = data
            try? data.write(to: resumeFileURL(for: name), options: .atomic)
        }
        DispatchQueue.main.async {
            self.tasks.removeValue(forKey: name)
            if let idx = self.activeDownloads.firstIndex(where: { $0.id == name }) {
                self.activeDownloads[idx].errorMessage = error.localizedDescription
                self.activeDownloads[idx].isPaused = true
                self.activeDownloads[idx].speedBytesPerSec = 0
            }
        }
    }
}
