param(
    [string]$OutDir = ".\win11-media",
    [string]$Win11IsoPath = ""
)

$ErrorActionPreference = "Stop"
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

$VirtioUrl = "https://github.com/qemus/virtiso-arm/releases/download/v0.1.302-1/virtio-win-0.1.302.iso"
$GuestToolsUrl = "https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/utm-guest-tools-0.1.274.iso"

Write-Host "=== WinARM Windows 11 ARM64 Media Prep (Windows) ===" -ForegroundColor Cyan
Write-Host "Download official Windows 11 ARM64 ISO from:"
Write-Host "  https://www.microsoft.com/en-us/software-download/windows11arm64`n"

Write-Host "[1/2] Downloading virtio-win-0.1.302.iso..."
Invoke-WebRequest -Uri $VirtioUrl -OutFile (Join-Path $OutDir "virtio-win-0.1.302.iso") -UseBasicParsing
Get-FileHash -Algorithm SHA256 (Join-Path $OutDir "virtio-win-0.1.302.iso")

Write-Host "[2/2] Downloading utm-guest-tools-0.1.274.iso..."
Invoke-WebRequest -Uri $GuestToolsUrl -OutFile (Join-Path $OutDir "utm-guest-tools-0.1.274.iso") -UseBasicParsing
Get-FileHash -Algorithm SHA256 (Join-Path $OutDir "utm-guest-tools-0.1.274.iso")

if ($Win11IsoPath -and (Test-Path $Win11IsoPath)) {
    Write-Host "`n[check] Windows 11 ARM64 ISO SHA-256:" -ForegroundColor Yellow
    Get-FileHash -Algorithm SHA256 $Win11IsoPath
}

Write-Host "`nTip: Copy the ISO files to iPhone via Files app / AirDrop / iTunes File Sharing into WinARM -> Documents/Images/."
Write-Host "WinARM generates win11-unattend.iso (TPM/SecureBoot/RAM bypass + VirtIO postinstall) directly on the iPhone in one tap!" -ForegroundColor Green
