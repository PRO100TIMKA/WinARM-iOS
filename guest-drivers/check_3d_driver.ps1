#Requires -Version 5.1
Write-Host "=== WinARM VirtIO-GPU 3D Diagnostics ===" -ForegroundColor Cyan

Write-Host "`n[1] Test Signing:" -ForegroundColor Yellow
bcdedit /enum '{current}' 2>&1 | Select-String -Pattern 'testsigning|integrity'

Write-Host "`n[2] Video Controllers (WMI):" -ForegroundColor Yellow
Get-CimInstance Win32_VideoController | Format-Table Name, DriverVersion, Status, VideoProcessor, CurrentHorizontalResolution, CurrentVerticalResolution, CurrentRefreshRate -AutoSize

Write-Host "`n[3] PnP VirtIO-GPU (VEN_1AF4&DEV_1050):" -ForegroundColor Yellow
Get-PnpDevice -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like '*VEN_1AF4&DEV_1050*' } | Format-Table Status, Problem, FriendlyName, InstanceId -AutoSize

Write-Host "`n[4] DriverStore viogpu3d / Neptune / Venus files:" -ForegroundColor Yellow
Get-ChildItem -Path "$env:SystemRoot\System32\DriverStore\FileRepository" -Filter 'viogpu3d*' -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    Write-Host "  Folder: $($_.FullName)" -ForegroundColor Green
    Get-ChildItem -Path $_.FullName | Select-Object Name, Length | Format-Table -AutoSize
}

Write-Host "`n[5] Vulkan ICD / Runtime:" -ForegroundColor Yellow
if (Get-Command vulkaninfo.exe -ErrorAction SilentlyContinue) {
    vulkaninfo.exe --summary
} else {
    Write-Host "  vulkaninfo.exe not found on PATH (install Vulkan Runtime/SDK or check reg query)."
    reg query "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0000" /v VulkanDriverName 2>&1
    reg query "HKLM\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}\0001" /v VulkanDriverName 2>&1
}

Write-Host "`nTip: Run 'dxdiag' to verify Direct3D DDI version and WDDM status." -ForegroundColor Cyan
