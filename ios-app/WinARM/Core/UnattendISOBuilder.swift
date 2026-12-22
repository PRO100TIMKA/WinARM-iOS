import Foundation

/// Pure-Swift ISO-9660 generator that builds a tiny bootable config ISO containing
/// `autounattend.xml` (Windows 11 ARM64 TPM/SecureBoot/RAM/CPU/NRO bypass) and `postinstall.ps1`.
enum UnattendISOBuilder {
    static let sectorSize = 2048

    static func buildWin11UnattendISO(to url: URL) throws {
        let autounattend = """
        <?xml version="1.0" encoding="utf-8"?>
        <unattend xmlns="urn:schemas-microsoft-com:unattend">
          <settings pass="windowsPE">
            <component name="Microsoft-Windows-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
              <RunSynchronous>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>1</Order>
                  <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>2</Order>
                  <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>3</Order>
                  <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>4</Order>
                  <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassCPUCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>5</Order>
                  <Path>reg add HKLM\\SYSTEM\\Setup\\LabConfig /v BypassStorageCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>6</Order>
                  <Path>cmd /c for %d in (C D E F G H I J K) do if exist %d:\\viostor\\w11\\ARM64\\viostor.inf drvload %d:\\viostor\\w11\\ARM64\\viostor.inf</Path>
                </RunSynchronousCommand>
              </RunSynchronous>
            </component>
          </settings>
          <settings pass="specialize">
            <component name="Microsoft-Windows-Deployment" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
              <RunSynchronous>
                <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
                  <Order>1</Order>
                  <Path>reg add HKLM\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
              </RunSynchronous>
            </component>
          </settings>
        </unattend>
        """.replacingOccurrences(of: "\n", with: "\r\n")

        let postinstall = """
        # WinARM Post-Install Script for Windows 11 ARM64 (run as Administrator)
        $ErrorActionPreference = "Continue"
        Write-Host "Installing VirtIO ARM64 drivers..." -ForegroundColor Cyan
        foreach ($drive in (Get-PSDrive -PSProvider FileSystem).Root) {
            foreach ($sub in @("viostor\\w11\\ARM64", "vioscsi\\w11\\ARM64", "NetKVM\\w11\\ARM64", "viogpudo\\w11\\ARM64", "vioinput\\w11\\ARM64", "viosnd\\w11\\ARM64", "vioserial\\w11\\ARM64", "Balloon\\w11\\ARM64")) {
                $p = Join-Path $drive $sub
                if (Test-Path $p) {
                    Write-Host "  Installing $p"
                    pnputil /add-driver "$p\\*.inf" /subdirs /install | Out-Null
                }
            }
        }
        powercfg /setactive SCHEME_MIN | Out-Null
        powercfg /hibernate off | Out-Null
        Set-ItemProperty -Path "HKCU:\\Software\\Microsoft\\Windows\\CurrentVersion\\Explorer\\VisualEffects" -Name "VisualFXSetting" -Value 2 -ErrorAction SilentlyContinue
        $ws = New-Object -ComObject WScript.Shell
        $sc = $ws.CreateShortcut("$env:USERPROFILE\\Desktop\\WinARM Shared Folder.url")
        $sc.TargetPath = "http://10.0.2.2:8088/"
        $sc.Save()
        Write-Host "Done! Restart Windows 11 to finish driver activation." -ForegroundColor Green
        """.replacingOccurrences(of: "\n", with: "\r\n")

        let files: [(isoName: String, data: Data)] = [
            ("AUTOUNATTEND.XML;1", Data(autounattend.utf8)),
            ("POSTINSTALL.PS1;1", Data(postinstall.utf8)),
        ]
        let iso = buildISO9660(volumeID: "WINARM_CFG", files: files)
        try iso.write(to: url, options: .atomic)
    }

    private static func putBothU16(_ buf: inout Data, _ off: Int, _ v: UInt16) {
        buf[off] = UInt8(v & 0xFF)
        buf[off + 1] = UInt8((v >> 8) & 0xFF)
        buf[off + 2] = UInt8((v >> 8) & 0xFF)
        buf[off + 3] = UInt8(v & 0xFF)
    }

    private static func putBothU32(_ buf: inout Data, _ off: Int, _ v: UInt32) {
        buf[off] = UInt8(v & 0xFF)
        buf[off + 1] = UInt8((v >> 8) & 0xFF)
        buf[off + 2] = UInt8((v >> 16) & 0xFF)
        buf[off + 3] = UInt8((v >> 24) & 0xFF)
        buf[off + 4] = UInt8((v >> 24) & 0xFF)
        buf[off + 5] = UInt8((v >> 16) & 0xFF)
        buf[off + 6] = UInt8((v >> 8) & 0xFF)
        buf[off + 7] = UInt8(v & 0xFF)
    }

    private static func putLEU32(_ buf: inout Data, _ off: Int, _ v: UInt32) {
        buf[off] = UInt8(v & 0xFF)
        buf[off + 1] = UInt8((v >> 8) & 0xFF)
        buf[off + 2] = UInt8((v >> 16) & 0xFF)
        buf[off + 3] = UInt8((v >> 24) & 0xFF)
    }

    private static func putBEU32(_ buf: inout Data, _ off: Int, _ v: UInt32) {
        buf[off] = UInt8((v >> 24) & 0xFF)
        buf[off + 1] = UInt8((v >> 16) & 0xFF)
        buf[off + 2] = UInt8((v >> 8) & 0xFF)
        buf[off + 3] = UInt8(v & 0xFF)
    }

    private static func dirRecord(nameBytes: [UInt8], lba: UInt32, size: UInt32, isDir: Bool) -> Data {
        var len = 33 + nameBytes.count
        if len % 2 != 0 { len += 1 }
        var r = Data(count: len)
        r[0] = UInt8(len)
        r[1] = 0
        putBothU32(&r, 2, lba)
        putBothU32(&r, 10, size)
        // Recording date/time (2026-12-22 12:00:00 UTC)
        r[18] = 126; r[19] = 12; r[20] = 22; r[21] = 12; r[22] = 0; r[23] = 0; r[24] = 0
        r[25] = isDir ? 0x02 : 0x00
        r[26] = 0; r[27] = 0
        putBothU16(&r, 28, 1)
        r[32] = UInt8(nameBytes.count)
        for i in 0..<nameBytes.count {
            r[33 + i] = nameBytes[i]
        }
        return r
    }

    private static func buildISO9660(volumeID: String, files: [(isoName: String, data: Data)]) -> Data {
        // Sectors: 0..15 system area, 16 PVD, 17 terminator, 18 L-path, 19 M-path, 20 root dir, 21+ file data
        let rootLBA: UInt32 = 20
        var nextLBA: UInt32 = 21
        var fileLBAs: [(lba: UInt32, size: UInt32, name: String, data: Data)] = []
        for f in files {
            let sz = UInt32(f.data.count)
            let sectors = max(UInt32(1), (sz + UInt32(sectorSize - 1)) / UInt32(sectorSize))
            fileLBAs.append((nextLBA, sz, f.isoName, f.data))
            nextLBA += sectors
        }
        let totalSectors = nextLBA

        var rootDir = Data(count: sectorSize)
        var pos = 0
        let dot = dirRecord(nameBytes: [0x00], lba: rootLBA, size: UInt32(sectorSize), isDir: true)
        let dotdot = dirRecord(nameBytes: [0x01], lba: rootLBA, size: UInt32(sectorSize), isDir: true)
        rootDir.replaceSubrange(pos..<(pos + dot.count), with: dot); pos += dot.count
        rootDir.replaceSubrange(pos..<(pos + dotdot.count), with: dotdot); pos += dotdot.count
        for f in fileLBAs {
            let rec = dirRecord(nameBytes: Array(f.name.utf8), lba: f.lba, size: f.size, isDir: false)
            rootDir.replaceSubrange(pos..<(pos + rec.count), with: rec)
            pos += rec.count
        }

        // Path tables (root only, 10 bytes)
        var lPath = Data(count: sectorSize)
        lPath[0] = 1; lPath[1] = 0
        putLEU32(&lPath, 2, rootLBA)
        lPath[6] = 1; lPath[7] = 0; lPath[8] = 0; lPath[9] = 0

        var mPath = Data(count: sectorSize)
        mPath[0] = 1; mPath[1] = 0
        putBEU32(&mPath, 2, rootLBA)
        mPath[6] = 0; mPath[7] = 1; mPath[8] = 0; mPath[9] = 0

        // Primary Volume Descriptor (sector 16)
        var pvd = Data(count: sectorSize)
        pvd[0] = 0x01
        pvd.replaceSubrange(1..<6, with: Array("CD001".utf8))
        pvd[6] = 0x01
        let sysID = "WINARM".padding(toLength: 32, withPad: " ", startingAt: 0)
        pvd.replaceSubrange(8..<40, with: Array(sysID.utf8))
        let volID = volumeID.uppercased().padding(toLength: 32, withPad: " ", startingAt: 0)
        pvd.replaceSubrange(40..<72, with: Array(volID.utf8))
        putBothU32(&pvd, 80, totalSectors)
        putBothU16(&pvd, 120, 1)
        putBothU16(&pvd, 124, 1)
        putBothU16(&pvd, 128, UInt16(sectorSize))
        putBothU32(&pvd, 132, 10) // path table size
        putLEU32(&pvd, 140, 18)   // L path table sector
        putBEU32(&pvd, 148, 19)   // M path table sector
        pvd.replaceSubrange(156..<(156 + dot.count), with: dot)
        let dateStr = "2026122212000000".utf8
        pvd.replaceSubrange(813..<(813 + dateStr.count), with: dateStr); pvd[829] = 0
        pvd.replaceSubrange(830..<(830 + dateStr.count), with: dateStr); pvd[846] = 0
        pvd[881] = 0x01

        // Volume Descriptor Set Terminator (sector 17)
        var term = Data(count: sectorSize)
        term[0] = 0xFF
        term.replaceSubrange(1..<6, with: Array("CD001".utf8))
        term[6] = 0x01

        var out = Data(count: Int(totalSectors) * sectorSize)
        out.replaceSubrange((16 * sectorSize)..<(17 * sectorSize), with: pvd)
        out.replaceSubrange((17 * sectorSize)..<(18 * sectorSize), with: term)
        out.replaceSubrange((18 * sectorSize)..<(19 * sectorSize), with: lPath)
        out.replaceSubrange((19 * sectorSize)..<(20 * sectorSize), with: mPath)
        out.replaceSubrange((20 * sectorSize)..<(21 * sectorSize), with: rootDir)

        for f in fileLBAs {
            let start = Int(f.lba) * sectorSize
            out.replaceSubrange(start..<(start + f.data.count), with: f.data)
        }
        return out
    }
}
