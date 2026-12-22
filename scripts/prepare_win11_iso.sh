#!/usr/bin/env bash
# WinARM host helper: download virtio-win ARM64 ISO + UTM Guest Tools ISO,
# verify SHA-256 of Windows 11 ARM64 ISO, and generate win11-unattend.iso.
set -euo pipefail

OUT_DIR="${1:-./win11-media}"
WIN11_ISO="${2:-}"
mkdir -p "$OUT_DIR"

VIRTIO_URL="https://github.com/qemus/virtiso-arm/releases/download/v0.1.302-1/virtio-win-0.1.302.iso"
GUEST_TOOLS_URL="https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/utm-guest-tools-0.1.274.iso"

echo "=== WinARM Windows 11 ARM64 Media Prep ==="
echo "Official Microsoft Win11 ARM64 ISO portal (manual browser download due to 24h signed URLs):"
echo "  https://www.microsoft.com/en-us/software-download/windows11arm64"
echo ""

echo "[1/3] Downloading virtio-win-0.1.302.iso (ARM64, 8.3 MB)..."
curl -fSL --continue-at - -o "$OUT_DIR/virtio-win-0.1.302.iso" "$VIRTIO_URL"
shasum -a 256 "$OUT_DIR/virtio-win-0.1.302.iso" 2>/dev/null || sha256sum "$OUT_DIR/virtio-win-0.1.302.iso"

echo "[2/3] Downloading utm-guest-tools-0.1.274.iso (ARM64 VirtIO + SPICE + WebDAV, 144 MB)..."
curl -fSL --continue-at - -o "$OUT_DIR/utm-guest-tools-0.1.274.iso" "$GUEST_TOOLS_URL"
shasum -a 256 "$OUT_DIR/utm-guest-tools-0.1.274.iso" 2>/dev/null || sha256sum "$OUT_DIR/utm-guest-tools-0.1.274.iso"

if [[ -n "$WIN11_ISO" && -f "$WIN11_ISO" ]]; then
  echo "[check] Windows 11 ARM64 ISO SHA-256:"
  shasum -a 256 "$WIN11_ISO" 2>/dev/null || sha256sum "$WIN11_ISO"
  ls -lh "$WIN11_ISO"
fi

echo "[3/3] Building win11-unattend.iso (TPM/SecureBoot/RAM/CPU/NRO bypass + VirtIO auto-install)..."
STAGE="$OUT_DIR/_unattend_stage"
rm -rf "$STAGE" && mkdir -p "$STAGE"

cat > "$STAGE/autounattend.xml" <<'EOF'
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
  <settings pass="windowsPE">
    <component name="Microsoft-Windows-Setup" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>1</Order>
          <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>2</Order>
          <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>3</Order>
          <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>4</Order>
          <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassCPUCheck /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>5</Order>
          <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassStorageCheck /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>6</Order>
          <Path>cmd /c for %d in (C D E F G H I J K) do if exist %d:\viostor\w11\ARM64\viostor.inf drvload %d:\viostor\w11\ARM64\viostor.inf</Path>
        </RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="specialize">
    <component name="Microsoft-Windows-Deployment" processorArchitecture="arm64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
          <Order>1</Order>
          <Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path>
        </RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
</unattend>
EOF

cat > "$STAGE/postinstall.ps1" <<'EOF'
# Run as Administrator after Windows 11 ARM64 finishes installing
$ErrorActionPreference = "Continue"
Write-Host "Installing VirtIO ARM64 drivers..." -ForegroundColor Cyan
foreach ($drive in (Get-PSDrive -PSProvider FileSystem).Root) {
    foreach ($sub in @("viostor\w11\ARM64", "vioscsi\w11\ARM64", "NetKVM\w11\ARM64", "viogpudo\w11\ARM64", "vioinput\w11\ARM64", "viosnd\w11\ARM64", "vioserial\w11\ARM64", "Balloon\w11\ARM64")) {
        $p = Join-Path $drive $sub
        if (Test-Path $p) {
            Write-Host "  pnputil /add-driver $p\*.inf /install"
            pnputil /add-driver "$p\*.inf" /subdirs /install | Out-Null
        }
    }
}
Write-Host "Tuning Windows 11 for TCG mobile performance..." -ForegroundColor Cyan
powercfg /setactive SCHEME_MIN | Out-Null
powercfg /hibernate off | Out-Null
Set-ItemProperty -Path "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects" -Name "VisualFXSetting" -Value 2 -ErrorAction SilentlyContinue
Write-Host "Creating WinARM Shared Folder shortcut (http://10.0.2.2:8088)..." -ForegroundColor Cyan
$ws = New-Object -ComObject WScript.Shell
$sc = $ws.CreateShortcut("$env:USERPROFILE\Desktop\WinARM Shared Folder.url")
$sc.TargetPath = "http://10.0.2.2:8088/"
$sc.Save()
Write-Host "Done! Reboot Windows 11 to activate display/audio drivers." -ForegroundColor Green
EOF

if command -v mkisofs >/dev/null 2>&1; then
  mkisofs -J -R -V "WINARM_CFG" -o "$OUT_DIR/win11-unattend.iso" "$STAGE"
elif command -v xorriso >/dev/null 2>&1; then
  xorriso -as mkisofs -J -R -V "WINARM_CFG" -o "$OUT_DIR/win11-unattend.iso" "$STAGE"
elif command -v hdiutil >/dev/null 2>&1; then
  hdiutil makehybrid -iso -joliet -default-volume-name "WINARM_CFG" -o "$OUT_DIR/win11-unattend.iso" "$STAGE"
else
  echo "Note: install xorriso or cdrtools to pack win11-unattend.iso, or generate it directly inside the WinARM iOS app."
fi

ls -lh "$OUT_DIR"
