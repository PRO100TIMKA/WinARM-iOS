import Foundation
import Combine

enum JITStatus: Equatable {
    case active
    case txmReady
    case tctiNoJIT
    case tciNoJIT
    case unavailable

    var title: String {
        switch self {
        case .active: return "JIT Активен"
        case .txmReady: return "TXM + Отладчик готов"
        case .tctiNoJIT: return "Без JIT (TCTI Ускоренный) — готов"
        case .tciNoJIT: return "Без JIT (TCI) — готов к запуску"
        case .unavailable: return "JIT не активирован"
        }
    }

    var shortLabel: String {
        switch self {
        case .active: return "JIT ON"
        case .txmReady: return "TXM READY"
        case .tctiNoJIT: return "NO-JIT TCTI"
        case .tciNoJIT: return "NO-JIT TCI"
        case .unavailable: return "JIT OFF"
        }
    }
}

@MainActor
final class JITManager: ObservableObject {
    @Published private(set) var status: JITStatus = .unavailable
    @Published private(set) var tcgMode: String = (Bundle.main.object(forInfoDictionaryKey: "WinARMTCGMode") as? String) ?? ((Bundle.main.object(forInfoDictionaryKey: "WinARMTCIEnabled") as? Bool) == true ? "tci" : "jit")
    @Published private(set) var isTCIBuild: Bool = (Bundle.main.object(forInfoDictionaryKey: "WinARMTCIEnabled") as? Bool) ?? false
    @Published private(set) var csDebugged: Bool = false
    @Published private(set) var pTraced: Bool = false
    @Published private(set) var isIOS26Plus: Bool = false
    @Published private(set) var csFlagsHex: String = "0x0"
    @Published private(set) var physicalRAMMB: Int = 4096
    @Published private(set) var availableRAMMB: Int = 2048

    var recommendedMaxVMRAMMB: Int {
        // Reserve headroom for Metal textures, QEMU TCG TB cache, iOS compositor & audio.
        let safeCap = Int(Double(availableRAMMB) * 0.72)
        return max(1024, min(8192, (safeCap / 256) * 256))
    }

    var hasIncreasedMemoryLimitLikely: Bool {
        // Devices with >= 8 GB RAM report > ~3500 MB available only when increased-memory-limit is active.
        if physicalRAMMB >= 7500 {
            return availableRAMMB >= 4200
        }
        return availableRAMMB >= Int(Double(physicalRAMMB) * 0.55)
    }

    func refresh() {
        isTCIBuild = (Bundle.main.object(forInfoDictionaryKey: "WinARMTCIEnabled") as? Bool) ?? false
        tcgMode = (Bundle.main.object(forInfoDictionaryKey: "WinARMTCGMode") as? String) ?? (isTCIBuild ? "tci" : "jit")
        let probe = winarm_probe_jit_and_memory()
        csDebugged = probe.cs_debugged
        pTraced = probe.p_traced
        isIOS26Plus = probe.is_ios26_plus
        csFlagsHex = String(format: "0x%08X", probe.cs_flags)
        physicalRAMMB = Int(probe.physical_memory_bytes / (1024 * 1024))
        availableRAMMB = Int(probe.available_memory_bytes / (1024 * 1024))

        if tcgMode == "tcti" {
            status = .tctiNoJIT
            return
        }
        if isTCIBuild || tcgMode == "tci" {
            status = .tciNoJIT
            return
        }

        if probe.is_ios26_plus {
            if probe.p_traced {
                status = .txmReady
            } else if probe.cs_debugged {
                status = .active
            } else {
                status = .unavailable
            }
        } else {
            status = (probe.cs_debugged || probe.p_traced || probe.map_jit_ok) ? .active : .unavailable
        }
    }

    func loadStikDebugScript() -> String {
        if let url = Bundle.main.url(forResource: "winarm-stikdebug", withExtension: "js", subdirectory: "Resources"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        if let url = Bundle.main.url(forResource: "winarm-stikdebug", withExtension: "js"),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return "// winarm-stikdebug.js missing from bundle"
    }
}
