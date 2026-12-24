import Foundation
import Network
import Combine

/// Loopback-only HTTP/WebDAV server serving `Documents/Shared/` at `http://127.0.0.1:8088`
/// (accessible from Windows 11 guest via QEMU SLIRP NAT at `http://10.0.2.2:8088`).
final class SharedFolderServer: ObservableObject {
    @Published private(set) var isRunning = false
    @Published private(set) var sharedFiles: [URL] = []
    @Published var lastError: String? = nil

    let port: UInt16 = 8088
    private var listener: NWListener?
    private let queue = DispatchQueue(label: "winarm.shared.http")

    func ensureDirectoryExists() {
        try? FileManager.default.createDirectory(at: VMStore.sharedRootURL, withIntermediateDirectories: true)
        refreshFiles()
    }

    func refreshFiles() {
        let dir = VMStore.sharedRootURL
        let items = (try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        DispatchQueue.main.async {
            self.sharedFiles = items.sorted { $0.lastPathComponent < $1.lastPathComponent }
        }
    }

    func start() {
        guard !isRunning else { return }
        ensureDirectoryExists()
        do {
            let params = NWParameters.tcp
            params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
            let l = try NWListener(using: params)
            l.newConnectionHandler = { [weak self] conn in
                self?.handle(conn)
            }
            l.stateUpdateHandler = { [weak self] state in
                DispatchQueue.main.async {
                    switch state {
                    case .ready:
                        self?.isRunning = true
                        self?.lastError = nil
                    case .failed(let err):
                        self?.isRunning = false
                        self?.lastError = err.localizedDescription
                    case .cancelled:
                        self?.isRunning = false
                    default:
                        break
                    }
                }
            }
            listener = l
            l.start(queue: queue)
        } catch {
            DispatchQueue.main.async {
                self.lastError = error.localizedDescription
            }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        DispatchQueue.main.async {
            self.isRunning = false
        }
    }

    func importFile(from url: URL) throws {
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let dst = VMStore.sharedRootURL.appendingPathComponent(url.lastPathComponent)
        if FileManager.default.fileExists(atPath: dst.path) {
            try FileManager.default.removeItem(at: dst)
        }
        try FileManager.default.copyItem(at: url, to: dst)
        refreshFiles()
    }

    func deleteFile(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        refreshFiles()
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self = self, let data = data,
                  let req = String(data: data, encoding: .utf8),
                  let firstLine = req.components(separatedBy: "\r\n").first else {
                conn.cancel()
                return
            }
            let parts = firstLine.split(separator: " ")
            guard parts.count >= 2 else {
                conn.cancel()
                return
            }
            let method = String(parts[0])
            let rawPath = String(parts[1]).removingPercentEncoding ?? "/"

            if method == "OPTIONS" {
                let hdr = "HTTP/1.1 200 OK\r\nAllow: GET, HEAD, OPTIONS, PROPFIND\r\nDAV: 1,2\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
                self.send(conn, Data(hdr.utf8))
                return
            }

            if method == "PROPFIND" {
                let xml = self.buildPropfindXML()
                let hdr = "HTTP/1.1 207 Multi-Status\r\nContent-Type: application/xml; charset=utf-8\r\nContent-Length: \(xml.count)\r\nConnection: close\r\n\r\n"
                self.send(conn, Data(hdr.utf8) + xml)
                return
            }

            if rawPath == "/" || rawPath.isEmpty {
                let html = self.buildIndexHTML()
                let hdr = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.count)\r\nConnection: close\r\n\r\n"
                self.send(conn, Data(hdr.utf8) + (method == "HEAD" ? Data() : html))
                return
            }

            let safeName = URL(fileURLWithPath: rawPath).lastPathComponent
            let fileURL = VMStore.sharedRootURL.appendingPathComponent(safeName)
            var isDir: ObjCBool = false
            guard !safeName.hasPrefix("."),
                  FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir),
                  !isDir.boolValue,
                  let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
                  let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
                  let fh = try? FileHandle(forReadingFrom: fileURL) else {
                let body = Data("404 Not Found".utf8)
                let hdr = "HTTP/1.1 404 Not Found\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                self.send(conn, Data(hdr.utf8) + body)
                return
            }
            let escapedName = safeName.replacingOccurrences(of: "\"", with: "_")
            let hdr = "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Disposition: attachment; filename=\"\(escapedName)\"\r\nContent-Length: \(fileSize)\r\nConnection: close\r\n\r\n"
            if method == "HEAD" {
                try? fh.close()
                self.send(conn, Data(hdr.utf8))
                return
            }
            // Stream file in 256 KiB chunks so large ISOs in Documents/Shared never trigger Jetsam OOM.
            conn.send(content: Data(hdr.utf8), completion: .contentProcessed { [weak self] err in
                if err != nil {
                    try? fh.close()
                    conn.cancel()
                    return
                }
                self?.streamFile(conn: conn, handle: fh)
            })
        }
    }

    private func streamFile(conn: NWConnection, handle: FileHandle) {
        queue.async { [weak self] in
            let chunk = (try? handle.read(upToCount: 256 * 1024)) ?? Data()
            if chunk.isEmpty {
                try? handle.close()
                conn.send(content: nil, isComplete: true, completion: .contentProcessed { _ in
                    conn.cancel()
                })
                return
            }
            conn.send(content: chunk, completion: .contentProcessed { [weak self] err in
                if err != nil {
                    try? handle.close()
                    conn.cancel()
                    return
                }
                self?.streamFile(conn: conn, handle: handle)
            })
        }
    }

    private func escapeMarkup(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
         .replacingOccurrences(of: "<", with: "&lt;")
         .replacingOccurrences(of: ">", with: "&gt;")
         .replacingOccurrences(of: "\"", with: "&quot;")
         .replacingOccurrences(of: "'", with: "&#39;")
    }

    private func send(_ conn: NWConnection, _ data: Data) {
        conn.send(content: data, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    private func buildIndexHTML() -> Data {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: VMStore.sharedRootURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var rows = ""
        for u in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = u.lastPathComponent
            let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            rows += "<li><a href=\"/\(enc)\">\(escapeMarkup(name))</a> <span>(\(ByteCountFormatter.string(fromByteCount: Int64(sz), countStyle: .file)))</span></li>"
        }
        let html = "<!doctype html><html><head><meta charset='utf-8'><title>WinARM Shared Folder</title><style>body{font-family:Segoe UI,sans-serif;background:#111827;color:#f3f4f6;padding:24px}a{color:#60a5fa}li{margin:8px 0}</style></head><body><h2>WinARM Shared Folder (Documents/Shared)</h2><ul>\(rows.isEmpty ? "<li>Folder is empty</li>" : rows)</ul></body></html>"
        return Data(html.utf8)
    }

    private func buildPropfindXML() -> Data {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: VMStore.sharedRootURL,
            includingPropertiesForKeys: [.fileSizeKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        var body = "<?xml version=\"1.0\" encoding=\"utf-8\"?><D:multistatus xmlns:D=\"DAV:\">"
        body += "<D:response><D:href>/</D:href><D:propstat><D:prop><D:resourcetype><D:collection/></D:resourcetype></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        for u in items {
            let name = escapeMarkup(u.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? u.lastPathComponent)
            let sz = (try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            body += "<D:response><D:href>/\(name)</D:href><D:propstat><D:prop><D:resourcetype/><D:getcontentlength>\(sz)</D:getcontentlength></D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>"
        }
        body += "</D:multistatus>"
        return Data(body.utf8)
    }
}
