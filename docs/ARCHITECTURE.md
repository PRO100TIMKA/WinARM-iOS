# WinARM Architecture Specification

## 1. Emulation Core (QEMU 10.0.12-utm on iOS ARM64)
- **Engine:** Real `utmapp/qemu` (`v10.0.12-utm`) cross-compiled with `--target-list=aarch64-softmmu --enable-shared-lib --enable-tcg --enable-slirp --enable-zstd --enable-ucontext --with-coroutine=libucontext --disable-hvf` into `libqemu-aarch64-softmmu.dylib`.
- **Execution Model:** Loaded in-process via `dlopen()` inside a dedicated `QOS_CLASS_USER_INTERACTIVE` `pthread` (8 MB stack) to comply with jailed iOS sandboxing (no `posix_spawn` of unsigned child binaries).
- **Multi-core TCG:** `-accel tcg,thread=multi,tb-size=<128..1024>` with `-cpu max,pauth-impdef=on` to avoid slow cryptographic PAC emulation while supporting Windows 11 24H2/25H2 ARM64 instructions.
- **UEFI Firmware:** Decompressed `edk2-aarch64-code.fd` (RO, 64 MiB) + per-VM writable `edk2-arm-vars.fd` (RW, padded to 64 MiB).

## 2. iOS 26 TXM, JIT & Memory Limits (iPhone 17 Pro Max)
- **No HVF on iOS:** Apple restricts `Hypervisor.framework` (`com.apple.security.hypervisor`) to macOS.
- **JIT Activation:**
  - `iOS 16–25`: Classic `CS_DEBUGGED` (`0x10000000`) / `P_TRACED` debugger attach (StikDebug / AltJIT / SideStore).
  - `iOS 26+` (iPhone 17 Pro Max with TXM): `utmapp/qemu` `tcg/region.c` uses `mach_vm_remap` split RW/RX mapping and emits `mov x0, addr; mov x1, len; brk #0x69`. Paired with the bundled `scripts/winarm-stikdebug.js` script in StikDebug + `LocalDevVPN`, TXM prepares executable translation buffers dynamically.
- **Memory Budget:** iPhone 17 Pro Max provides 12 GB physical RAM. With `com.apple.developer.kernel.increased-memory-limit` + `com.apple.developer.kernel.extended-virtual-addressing`, Jetsam headroom expands significantly. `JITManager` queries `os_proc_available_memory()` at runtime and safely caps recommended guest RAM at ~72% of available headroom (default 5120 MB, up to 8192 MB slider).

## 3. Display, Audio, Input & Guest Drivers
- **Display (Zero-IPC In-Process Bridge → Metal):**
  - `native-patches/winarm_bridge.c` registers a native QEMU `DisplayChangeListener` (`dpy_gfx_switch`, `dpy_gfx_update`, `dpy_mouse_set`, `dpy_cursor_define`).
  - Framebuffer dirty rects are uploaded directly to a `BGRA8Unorm` `MTLTexture` inside `MTKView` (`preferredFramesPerSecond = 60` or `120` ProMotion, `maximumDrawableCount = 2`).
  - Guest adapter defaults to `virtio-ramfb` (seamless boot through UEFI/WinPE into Windows 11 desktop using `viogpudo`).
  - **Honest 3D Status:** Upstream official `virtio-win-0.1.302.iso` ARM64 ships stable 2D display (`viogpudo`) and **does not** yet ship a production VirGL/Venus Direct3D 11/12 3D driver for Windows 11 ARM64. Native Metal composition accelerates scaling, presentation, and cursor blending at 60/120 Hz.
- **Audio:** `native-patches/winarmaudio.c` registers native QEMU audio driver `winarmaudio` (`-audiodev id=snd0,driver=winarmaudio -device virtio-sound-pci,audiodev=snd0`), pacing PCM via `audio_rate_get_bytes()` into a lock-free SPSC ring buffer driving `AVAudioEngine` `AVAudioSourceNode` (48 kHz stereo, 5 ms preferred I/O buffer).
- **Input:** Thread-safe `QEMUBH` event queue dispatching exact QEMU 10.0.12 `QKeyCode` events (from `qapi/ui.json`) and absolute/relative mouse + wheel events from touch gestures, virtual keys bar (`Win/Ctrl/Alt/Shift/Esc/Tab/F1–F12/CAD`), `GCKeyboard`, `GCMouse`, and `GCController`.
- **Shared Folder & Networking:**
  - `SLIRP NAT` via `libslirp v4.9.1` (`e1000e` out-of-the-box during setup, switchable to `virtio-net-pci` after installing drivers).
  - Built-in loopback HTTP/WebDAV server (`127.0.0.1:8088` → guest `http://10.0.2.2:8088/`) serving `Documents/Shared/` without kernel drivers, plus optional `-virtfs` (9p) toggle.

## 4. Storage & Windows 11 ARM64 Media Pipeline
- **Disk Images:** Pure-Swift `QCOW2Builder` creates spec-compliant QCOW2 v3 (64 KiB clusters, refcount table/block, L1 table) and sparse RAW images in milliseconds.
- **Official Media Sources (never committed to Git):**
  - Windows 11 ARM64 ISO: `https://www.microsoft.com/en-us/software-download/windows11arm64` (time-limited signed URLs intercepted cleanly via embedded `WKWebView` into resumable `URLSession` downloader).
  - `virtio-win-0.1.302.iso` (ARM64, 8.3 MB): `https://github.com/qemus/virtiso-arm/releases/download/v0.1.302-1/virtio-win-0.1.302.iso`.
  - `utm-guest-tools-0.1.274.iso` (ARM64, 143.9 MB): `https://github.com/utmapp/qemu/releases/download/v10.0.12-utm/utm-guest-tools-0.1.274.iso`.
- **TPM / Secure Boot Bypass:** Pure-Swift `UnattendISOBuilder` generates `Documents/Images/win11-unattend.iso` (ISO-9660) containing `autounattend.xml` (`BypassTPMCheck`, `BypassSecureBootCheck`, `BypassRAMCheck`, `BypassCPUCheck`, `BypassStorageCheck`, `BypassNRO`) and `postinstall.ps1` (installs VirtIO ARM64 drivers + tunes power/visual effects + creates shared folder shortcut).

## 5. Minimal Cross-Compiled Sysroot (`scripts/build_qemu_ios.sh`)
- `libffi-3.5.0` (static)
- `libiconv-1.16` (static)
- `gettext-0.22.5` (static `libintl`, UTM patch)
- `glib-2.83.0` (shared, UTM patch)
- `pixman-0.38.0` (static, UTM patch)
- `zstd-1.5.2` (static)
- `libslirp-v4.9.1` (static, UTM patch)
- `libucontext` (static, commit `9b1d8f01`)
- `qemu-10.0.12-utm` (`libqemu-aarch64-softmmu.dylib` + `winarm_bridge.c` + `winarmaudio.c` + EDK2 firmware)
