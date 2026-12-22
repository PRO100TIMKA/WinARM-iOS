#Requires -Version 5.1
<#
.SYNOPSIS
Installs the WinARM VirtIO-GPU 3D driver package (viogpu3d WDDM + Neptune D3D11 + Venus Vulkan)
on Windows 11 ARM64.
#>
[CmdletBinding()]
param(
    [switch]$DisplayOnly,
    [switch]$EnableTestSigning,
    [switch]$SkipCertTrust
)

$ErrorActionPreference = 'Stop'
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  WinARM 3D GPU Driver Installer (Windows 11 ARM64/ARM64X)" -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host ""

# 1. Check Administrator
$principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw "Please run this script as Administrator (use install_3d_driver.bat)."
}

# 2. Check architecture
$arch = $env:PROCESSOR_ARCHITECTURE
Write-Host "[1/5] Host architecture: $arch"
if ($arch -ne 'ARM64') {
    Write-Warning "This ISO is intended for Windows 11 ARM64. Current architecture: $arch."
}

# 3. Check & optionally enable Test Signing
Write-Host "[2/5] Checking Windows Test Signing status..."
$bcd = (bcdedit /enum '{current}' 2>&1 | Out-String)
$testSigningOn = ($bcd -match 'testsigning\s+Yes')
if ($testSigningOn) {
    Write-Host "  Test Signing is already ENABLED." -ForegroundColor Green
} else {
    Write-Warning "Test Signing is currently DISABLED. Test-signed viogpu3d requires it."
    if ($EnableTestSigning) {
        bcdedit /set testsigning on | Out-Host
        Write-Host "  Enabled test signing. A reboot is required after installation." -ForegroundColor Yellow
    } else {
        $ans = Read-Host "Enable Test Signing now (bcdedit /set testsigning on)? [Y/n]"
        if ($ans -eq '' -or $ans -match '^[YyДд]') {
            bcdedit /set testsigning on | Out-Host
            Write-Host "  Enabled test signing. Reboot Windows after install completes." -ForegroundColor Yellow
        } else {
            Write-Host "  Skipped. Run 'bcdedit /set testsigning on' manually before rebooting." -ForegroundColor Yellow
        }
    }
}

# 4. Trust test certificate in Root and TrustedPublisher
if (-not $SkipCertTrust) {
    Write-Host "[3/5] Trusting VirtIOTestCert.cer in LocalMachine Root & TrustedPublisher..."
    $certFile = Get-ChildItem -Path $Root -Filter '*.cer' -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($certFile) {
        certutil -addstore Root $certFile.FullName | Out-Host
        certutil -addstore TrustedPublisher $certFile.FullName | Out-Host
        Write-Host "  Trusted: $($certFile.Name)" -ForegroundColor Green
    } else {
        Write-Warning "No .cer certificate file found on ISO; skipping certutil import."
    }
} else {
    Write-Host "[3/5] Skipped certificate import (-SkipCertTrust)."
}

# 5. Select driver directory & install via pnputil
$targetFolder = if ($DisplayOnly) {
    Join-Path $Root 'viogpudo-arm64'
} else {
    Join-Path $Root 'viogpu3d-arm64x'
}

if (-not (Test-Path -LiteralPath $targetFolder)) {
    throw "Driver directory not found: $targetFolder"
}

$inf = Get-ChildItem -Path $targetFolder -Filter '*.inf' | Select-Object -First 1
if (-not $inf) {
    throw "No .inf file found in $targetFolder"
}

Write-Host "[4/5] Installing driver package: $($inf.FullName)" -ForegroundColor Cyan
pnputil /add-driver $inf.FullName /install | Out-Host

# 6. Verify device state
Write-Host "[5/5] Verifying VirtIO-GPU device status..." -ForegroundColor Cyan
$gpu = Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object {
    $_.InstanceId -like '*VEN_1AF4&DEV_1050*' -or $_.FriendlyName -like '*VirtIO GPU*' -or $_.FriendlyName -like '*viogpu*'
}
if ($gpu) {
    $gpu | Format-Table Status, Class, FriendlyName, InstanceId -AutoSize | Out-Host
} else {
    Write-Warning "No VirtIO-GPU (PCI\VEN_1AF4&DEV_1050) device found yet. Make sure VM display is set to virtio-ramfb-gl or virtio-gpu-gl-pci."
}

Write-Host ""
Write-Host "Done! If Test Signing was just enabled, reboot Windows now." -ForegroundColor Green
Write-Host "After reboot, run check_3d_driver.ps1 to verify D3D11/Vulkan/WDDM status." -ForegroundColor Green
