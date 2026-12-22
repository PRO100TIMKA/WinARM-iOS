WinARM 3D GPU Driver Package (Windows 11 ARM64 / ARM64X)
=========================================================

Содержимое образа:
- viogpu3d-arm64x\ : WDDM 3D драйвер (viogpu3d.sys) + Neptune D3D11/D3D10 UMD
  (neptune_umd.dll, ARM64 + ARM64EC + WOW64 x86 если включён) + Venus Vulkan ICD
  (vulkan_virtio.dll + virtio_icd.json, ARM64 + ARM64EC).
- viogpudo-arm64\  : Запасной Display-Only драйвер (2D без 3D-ускорения).
- VirtIOTestCert.cer : Тестовый сертификат для подписи драйвера.
- install_3d_driver.bat / .ps1 : Автоматическая установка.
- check_3d_driver.ps1 : Диагностика драйвера и Vulkan/D3D.

Пошаговая установка в Windows 11 ARM64:
1. В настройках ВМ WinARM выберите видеоадаптер:
   - VirtIO-RamFB GL 3D (для загрузки и рабочего стола с 3D), либо
   - VirtIO-GPU GL PCI 3D (после установки драйвера).
   Подмонтируйте ios_gpu_drivers_arm64.iso в cd1 (Драйверы VirtIO ISO).
2. Загрузите Windows 11 ARM64 и откройте этот диск.
3. Запустите install_3d_driver.bat от имени Администратора.
   Скрипт включит bcdedit /set testsigning on, добавит VirtIOTestCert.cer
   в Root и TrustedPublisher и установит viogpu3d.inf через pnputil.
4. Перезагрузите Windows 11.
5. Запустите PowerShell: .\check_3d_driver.ps1 и выполните dxdiag.

Честные ограничения на iOS (iPhone 17 Pro Max):
- Direct3D 11/10 работает через Neptune -> DXMT -> Metal.
- Vulkan работает через Venus -> MoltenVK -> Metal.
- Прямой D3D12 на iOS недоступен (Apple D3DMetal существует только на macOS).
- Эмуляция CPU (QEMU TCG) и лимит Jetsam (~4.5–5.5 ГБ ОЗУ на ВМ) остаются
  главными ограничениями для тяжёлых ПК-игр.
- Античиты (Vanguard, VAC/CS2, EAC) и x64 kernel-драйверы не поддерживаются.
