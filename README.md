# WinARM — Windows 11 ARM64 Emulator & Launcher for iPhone 17 Pro Max

Полноценное iOS-приложение (SwiftUI + Objective-C + Metal + AVAudioEngine) со встроенным движком **QEMU 10.0.12 (`aarch64-softmmu`, MTTCG + iOS 26 TXM JIT `brk #0x69`)**, прошивкой **EDK2 ARM64 UEFI**, загрузчиком образов **Windows 11 ARM64** с докачкой, пакетом драйверов **virtio-win ARM64** и генератором **`win11-unattend.iso`** (обход TPM 2.0 / Secure Boot / RAM / CPU / NRO).

См. подробную спецификацию в [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Быстрый старт (на iPhone 17 Pro Max)

1. Установите `WinARM.ipa` через **SideStore / AltStore / Feather / TrollStore**.
2. Включите **JIT**:
   - На **iOS 26+ (iPhone 17 Pro Max, TXM)**: установите **StikDebug** + **LocalDevVPN**, создайте `.mobiledevicepairing` (разово через `idevice_pair` / `iLoader`), скопируйте `scripts/winarm-stikdebug.js` (кнопка есть прямо внутри приложения → баннер **JIT**) и запустите WinARM через **StikDebug → Enable JIT**.
   - На **iOS 16–25**: подходит AltJIT / SideStore / StikDebug.
3. Откройте **Образы и VirtIO**:
   - Нажмите **«Скачать Windows 11 ARM64 с Microsoft.com»** — встроенный браузер перехватит прямую `.iso`-ссылку в фоновый загрузчик с докачкой (или импортируйте `.iso` из «Файлы» / вставьте прямую ссылку).
   - В один клик скачайте **`virtio-win-0.1.302.iso`** (8.3 MB) и/или **`utm-guest-tools-0.1.274.iso`** (144 MB).
   - Нажмите **«Сгенерировать win11-unattend.iso»**.
4. Создайте ВМ (кнопка `+`, пресет **iPhone 17 Pro Max**: 4 ядра, до 5.5 GB RAM, 64 GB QCOW2, `virtio-ramfb`, 120 Hz ProMotion) и нажмите **Запустить**.
5. После установки Windows 11 откройте PowerShell от администратора и запустите `postinstall.ps1` с диска `WINARM_CFG` для автоматической установки драйверов `VirtIO` и создания ярлыка общей папки (`http://10.0.2.2:8088/`).

## Подготовка образов с ПК (опционально)

- macOS/Linux: `./scripts/prepare_win11_iso.sh ./win11-media /path/to/Win11_ARM64.iso`
- Windows: `.\scripts\prepare_win11_iso.ps1 -OutDir .\win11-media -Win11IsoPath C:\path\to\Win11_ARM64.iso`

## Сборка `.ipa`

Workflow `.github/workflows/build-ios-ipa.yml` запускается на **`macos-15` (Apple Silicon)**, кэширует скомпилированный sysroot (`libqemu-aarch64-softmmu.dylib` + зависимости + `EDK2`), генерирует проект через XcodeGen, подписывает ad-hoc с правами `increased-memory-limit`, `extended-virtual-addressing` и `network.client`, и публикует `WinARM.ipa` в **Artifacts** и **Releases**.

## Честные ограничения

- **Hypervisor.framework недоступен на iOS** — используется QEMU TCG JIT (требует активации JIT через отладчик/StikDebug на устройстве).
- **3D-ускорение на Windows 11 ARM64:** официальный релиз `virtio-win-0.1.302.iso` содержит стабильный 2D-драйвер `viogpudo`, но не включает продакшен-драйвер Direct3D/VirGL 3D для Windows 11 ARM64. Рендер и масштабирование на стороне iPhone ускорены через **Metal (60/120 Hz ProMotion)**.
- **TPM 2.0:** для экономии веса и стабильности в v1 используется `autounattend.xml` (`LabConfig` bypass), а не эмулируемый `swtpm`.
