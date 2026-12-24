#import "QEMUBridgeHost.h"
#include "winarm_bridge.h"
#include <dlfcn.h>
#include <execinfo.h>
#include <fcntl.h>
#include <pthread.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static int gBootLogFd = -1;

static void boot_log_raw(const char *s) {
    if (!s) return;
    size_t len = strlen(s);
    int fd = gBootLogFd >= 0 ? gBootLogFd : STDERR_FILENO;
    (void)write(fd, s, len);
    if (fd >= 0) {
        fsync(fd);
    }
}

static void boot_log_hex(const char *prefix, uintptr_t val) {
    char buf[96];
    size_t p = 0;
    while (prefix[p] && p < 48) { buf[p] = prefix[p]; p++; }
    buf[p++] = '0'; buf[p++] = 'x';
    const char *hex = "0123456789abcdef";
    for (int i = (int)(sizeof(uintptr_t) * 2) - 1; i >= 0; i--) {
        buf[p++] = hex[(val >> (i * 4)) & 0xF];
    }
    buf[p++] = '\n';
    int fd = gBootLogFd >= 0 ? gBootLogFd : STDERR_FILENO;
    (void)write(fd, buf, p);
}

static void boot_log_dec(int fd, int val) {
    char num[24];
    int idx = 0;
    unsigned int u;
    if (val < 0) {
        (void)write(fd, "-", 1);
        u = (unsigned int)(-(val + 1)) + 1U;
    } else {
        u = (unsigned int)val;
    }
    if (u == 0) {
        (void)write(fd, "0", 1);
        return;
    }
    while (u > 0 && idx < 24) {
        num[idx++] = (char)('0' + (u % 10));
        u /= 10;
    }
    for (int i = idx - 1; i >= 0; i--) {
        (void)write(fd, &num[i], 1);
    }
}

static void winarm_signal_handler(int sig, siginfo_t *info, void *uap) {
    (void)uap;
    int fd = gBootLogFd >= 0 ? gBootLogFd : STDERR_FILENO;
    const char *p1 = "\n!!! FATAL SIGNAL ";
    (void)write(fd, p1, strlen(p1));
    boot_log_dec(fd, sig);
    const char *p2 = " (code=";
    (void)write(fd, p2, strlen(p2));
    boot_log_dec(fd, info ? info->si_code : -1);
    const char *p3 = ") !!!\n";
    (void)write(fd, p3, strlen(p3));
    if (info) {
        boot_log_hex("  fault_addr=", (uintptr_t)info->si_addr);
    }
    void *bt[40];
    int count = backtrace(bt, 40);
    if (count > 0) {
        const char *hdr = "  backtrace:\n";
        (void)write(fd, hdr, strlen(hdr));
        backtrace_symbols_fd(bt, count, fd);
    }
    fsync(fd);
    signal(sig, SIG_DFL);
    raise(sig);
}

static void winarm_atexit_logger(void) {
    boot_log_raw("\n[atexit] Process exiting via exit()!\n");
    void *bt[32];
    int count = backtrace(bt, 32);
    if (count > 0 && gBootLogFd >= 0) {
        backtrace_symbols_fd(bt, count, gBootLogFd);
        fsync(gBootLogFd);
    }
}

static void winarm_objc_exception_logger(NSException *ex) {
    char buf[4096];
    int n = snprintf(buf, sizeof(buf), "\n!!! OBJC EXCEPTION: %s : %s !!!\n%s\n",
                     ex.name.UTF8String ?: "?",
                     ex.reason.UTF8String ?: "?",
                     ex.callStackSymbols.description.UTF8String ?: "?");
    if (n > 0) {
        size_t len = (size_t)n < sizeof(buf) ? (size_t)n : sizeof(buf) - 1;
        int fd = gBootLogFd >= 0 ? gBootLogFd : STDERR_FILENO;
        (void)write(fd, buf, len);
        fsync(fd);
    }
}

static void install_crash_diagnostics(void) {
    static BOOL installed = NO;
    if (installed) return;
    installed = YES;
    signal(SIGPIPE, SIG_IGN);
    atexit(winarm_atexit_logger);
    NSSetUncaughtExceptionHandler(winarm_objc_exception_logger);
    struct sigaction sa;
    memset(&sa, 0, sizeof(sa));
    sa.sa_sigaction = winarm_signal_handler;
    sa.sa_flags = SA_SIGINFO;
    sigemptyset(&sa.sa_mask);
    int sigs[] = { SIGABRT, SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGFPE, SIGSYS };
    for (size_t i = 0; i < sizeof(sigs) / sizeof(sigs[0]); i++) {
        sigaction(sigs[i], &sa, NULL);
    }
}

typedef void (*fn_qemu_init)(int argc, char **argv);
typedef int (*fn_qemu_main_loop)(void);
typedef void (*fn_qemu_cleanup)(int status);
typedef void (*fn_winarm_set_callbacks)(const WinARMCallbacks *cb);
typedef int (*fn_winarm_init_gl_display)(void);
typedef int (*fn_winarm_attach_console)(int target_fps);
typedef void (*fn_winarm_detach_console)(void);
typedef void (*fn_winarm_gl_frame_done)(void);
typedef void (*fn_winarm_gl_set_paused)(bool paused);
typedef void (*fn_winarm_set_refresh_hz)(int target_fps);
typedef void (*fn_winarm_send_key_qcode)(int qcode, bool down);
typedef void (*fn_winarm_send_mouse_abs)(int x, int y, int width, int height);
typedef void (*fn_winarm_send_mouse_rel)(int dx, int dy);
typedef void (*fn_winarm_send_mouse_btn)(int button, bool down);
typedef void (*fn_winarm_send_scroll)(int vertical_delta);
typedef void (*fn_winarm_request_powerdown)(void);
typedef void (*fn_winarm_request_reset)(void);
typedef void (*fn_winarm_request_quit)(void);
typedef void (*fn_winarm_send_hmp_async)(uint64_t request_id, const char *command);
typedef int (*fn_winarm_bridge_version)(void);

typedef struct QEMUSymbols {
    void *handle;
    fn_qemu_init qemu_init;
    fn_qemu_main_loop qemu_main_loop;
    fn_qemu_cleanup qemu_cleanup;
    fn_winarm_set_callbacks set_callbacks;
    fn_winarm_init_gl_display init_gl_display;
    fn_winarm_attach_console attach_console;
    fn_winarm_detach_console detach_console;
    fn_winarm_gl_frame_done gl_frame_done;
    fn_winarm_gl_set_paused gl_set_paused;
    fn_winarm_set_refresh_hz set_refresh_hz;
    fn_winarm_send_key_qcode send_key_qcode;
    fn_winarm_send_mouse_abs send_mouse_abs;
    fn_winarm_send_mouse_rel send_mouse_rel;
    fn_winarm_send_mouse_btn send_mouse_btn;
    fn_winarm_send_scroll send_scroll;
    fn_winarm_request_powerdown request_powerdown;
    fn_winarm_request_reset request_reset;
    fn_winarm_request_quit request_quit;
    fn_winarm_send_hmp_async send_hmp_async;
    fn_winarm_bridge_version bridge_version;
} QEMUSymbols;

static BOOL gWinARMHasRunQEMUOnce = NO;

@interface WinARMQEMUBridgeHost () {
    QEMUSymbols _sym;
    pthread_t _vmThread;
    BOOL _hasThread;
    int _pendingFPS;
    BOOL _pendingEnable3D;
    NSArray<NSString *> *_pendingArgs;
}
@property (nonatomic, readwrite) BOOL isLoaded;
@property (nonatomic, readwrite) BOOL isRunning;
@property (nonatomic, readwrite) BOOL hasDXMTBackend;
@property (nonatomic, readwrite) BOOL hasMoltenVKICD;
@property (nonatomic, readwrite, nullable) NSString *lastLoadError;
- (void)runVMThreadEntry;
- (void)configure3DEnvironment;
@end

static void trampoline_display_switch(void *ctx, int width, int height) {
    if (gBootLogFd >= 0) {
        fprintf(stderr, "[display] guest resolution -> %dx%d\n", width, height);
    }
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMDisplaySwitchBlock block = host.onDisplaySwitch;
    if (block) {
        block(width, height);
    }
}

static void trampoline_display_update(void *ctx, const uint8_t *bgra, int fw, int fh,
                                      int stride, int x, int y, int w, int h) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMDisplayUpdateBlock block = host.onDisplayUpdate;
    if (block) {
        block(bgra, fw, fh, stride, x, y, w, h);
    }
}

static void trampoline_gl_scanout(void *ctx, int kind, void *nativeHandle,
                                  uint32_t backingW, uint32_t backingH,
                                  uint32_t x, uint32_t y, uint32_t w, uint32_t h,
                                  bool y0Top) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    if (kind == WINARM_SCANOUT_METAL_TEXTURE) {
        WinARMGLMetalScanoutBlock block = host.onGLMetalScanout;
        if (block) {
            id<MTLTexture> tex = nativeHandle ? (__bridge id<MTLTexture>)nativeHandle : nil;
            block(tex, backingW, backingH, x, y, w, h, y0Top);
        }
    } else if (kind == WINARM_SCANOUT_IOSURFACE) {
        WinARMGLIOSurfaceScanoutBlock block = host.onGLIOSurfaceScanout;
        if (block) {
            IOSurfaceRef surf = (IOSurfaceRef)nativeHandle;
            block(surf, backingW, backingH, x, y, w, h, y0Top);
        }
    } else {
        WinARMGLMetalScanoutBlock block = host.onGLMetalScanout;
        if (block) {
            block(nil, 0, 0, 0, 0, 0, 0, true);
        }
    }
}

static void trampoline_gl_update(void *ctx, uint32_t x, uint32_t y, uint32_t w, uint32_t h) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMGLUpdateBlock block = host.onGLUpdate;
    if (block) {
        block(x, y, w, h);
    }
}

static void trampoline_cursor_define(void *ctx, const uint32_t *argb, int w, int h, int hx, int hy) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMCursorDefineBlock block = host.onCursorDefine;
    if (block) {
        block(argb, w, h, hx, hy);
    }
}

static void trampoline_cursor_move(void *ctx, int x, int y, bool visible) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMCursorMoveBlock block = host.onCursorMove;
    if (block) {
        block(x, y, visible);
    }
}

static void trampoline_audio_pcm(void *ctx, const void *data, size_t numBytes,
                                 int sampleRate, int channels, int bits,
                                 bool isFloat, bool isSigned) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMAudioPCMBlock block = host.onAudioPCM;
    if (block) {
        block(data, numBytes, sampleRate, channels, bits, isFloat, isSigned);
    }
}

static void trampoline_hmp_response(void *ctx, uint64_t requestId, const char *text) {
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMHMPResponseBlock block = host.onHMPResponse;
    if (block) {
        NSString *s = text ? [NSString stringWithUTF8String:text] ?: @"" : @"";
        block(requestId, s);
    }
}

static void trampoline_state_log(void *ctx, const char *message) {
    if (message && gBootLogFd >= 0) {
        fprintf(stderr, "[qemu-bridge] %s\n", message);
        fflush(stderr);
        fsync(gBootLogFd);
    }
    WinARMQEMUBridgeHost *host = (__bridge WinARMQEMUBridgeHost *)ctx;
    WinARMLogBlock block = host.onLog;
    if (block && message) {
        NSString *s = [NSString stringWithUTF8String:message];
        if (s) {
            block(s);
        }
    }
}

static void *qemu_pthread_trampoline(void *arg) {
    @autoreleasepool {
        pthread_setname_np("winarm.qemu.main");
        WinARMQEMUBridgeHost *host = (__bridge_transfer WinARMQEMUBridgeHost *)arg;
        [host runVMThreadEntry];
    }
    return NULL;
}

@implementation WinARMQEMUBridgeHost

+ (BOOL)hasRunQEMUInCurrentProcess {
    return gWinARMHasRunQEMUOnce;
}

- (void)configure3DEnvironment {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *fwDir = NSBundle.mainBundle.privateFrameworksPath;
    NSString *resDir = NSBundle.mainBundle.resourcePath;

    // 1. Force ANGLE to use the native Apple Metal backend
    setenv("ANGLE_DEFAULT_PLATFORM", "metal", 1);

    // 2. MoltenVK ICD for Vulkan-Loader -> virglrenderer Venus
    NSString *icdPath = [resDir stringByAppendingPathComponent:@"vulkan/icd.d/MoltenVK_icd.json"];
    if ([fm fileExistsAtPath:icdPath]) {
        setenv("VK_DRIVER_FILES", icdPath.fileSystemRepresentation, 1);
        setenv("VK_ICD_FILENAMES", icdPath.fileSystemRepresentation, 1);
        self.hasMoltenVKICD = YES;
    } else {
        self.hasMoltenVKICD = NO;
    }

    // 3. DXMT native D3D11/DXGI-on-Metal backend for virglrenderer Neptune
    NSString *dxmtPath = [fwDir stringByAppendingPathComponent:@"libdxmt-native.dylib"];
    if ([fm fileExistsAtPath:dxmtPath]) {
        setenv("NPT_D3D11_LIBRARY_PATH", dxmtPath.fileSystemRepresentation, 1);
        setenv("NPT_DXGI_LIBRARY_PATH", dxmtPath.fileSystemRepresentation, 1);
        setenv("NPT_D3D12_LIBRARY_PATH", dxmtPath.fileSystemRepresentation, 1);
        setenv("NPT_BACKEND", "dxmt", 1);
        self.hasDXMTBackend = YES;
    } else {
        self.hasDXMTBackend = NO;
    }
}

- (BOOL)loadQEMULibraryIfNeeded {
    if (self.isLoaded) {
        return YES;
    }

    [self configure3DEnvironment];

    NSString *fwPath = [NSBundle.mainBundle.privateFrameworksPath
                        stringByAppendingPathComponent:@"libqemu-aarch64-softmmu.dylib"];
    if (![[NSFileManager defaultManager] fileExistsAtPath:fwPath]) {
        self.lastLoadError = [NSString stringWithFormat:@"Не найден %@", fwPath];
        return NO;
    }

    void *h = dlopen(fwPath.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL);
    if (!h) {
        const char *err = dlerror();
        self.lastLoadError = [NSString stringWithFormat:@"dlopen failed: %s", err ? err : "unknown"];
        return NO;
    }

    memset(&_sym, 0, sizeof(_sym));
    _sym.handle = h;
#define RESOLVE(field, symname) \
    _sym.field = dlsym(h, symname); \
    if (!_sym.field) { \
        self.lastLoadError = [NSString stringWithFormat:@"Missing symbol: %s", symname]; \
        return NO; \
    }

    RESOLVE(qemu_init, "qemu_init")
    RESOLVE(qemu_main_loop, "qemu_main_loop")
    RESOLVE(qemu_cleanup, "qemu_cleanup")
    RESOLVE(set_callbacks, "winarm_set_callbacks")
    RESOLVE(init_gl_display, "winarm_init_gl_display")
    RESOLVE(attach_console, "winarm_attach_console")
    RESOLVE(detach_console, "winarm_detach_console")
    RESOLVE(gl_frame_done, "winarm_gl_frame_done")
    RESOLVE(gl_set_paused, "winarm_gl_set_paused")
    RESOLVE(set_refresh_hz, "winarm_set_refresh_hz")
    RESOLVE(send_key_qcode, "winarm_send_key_qcode")
    RESOLVE(send_mouse_abs, "winarm_send_mouse_abs")
    RESOLVE(send_mouse_rel, "winarm_send_mouse_rel")
    RESOLVE(send_mouse_btn, "winarm_send_mouse_btn")
    RESOLVE(send_scroll, "winarm_send_scroll")
    RESOLVE(request_powerdown, "winarm_request_powerdown")
    RESOLVE(request_reset, "winarm_request_reset")
    RESOLVE(request_quit, "winarm_request_quit")
    RESOLVE(send_hmp_async, "winarm_send_hmp_async")
    RESOLVE(bridge_version, "winarm_bridge_version")
#undef RESOLVE

    int ver = _sym.bridge_version();
    if (ver != 2) {
        self.lastLoadError = [NSString stringWithFormat:@"Unsupported WinARM bridge ABI version %d (expected 2)", ver];
        return NO;
    }

    self.isLoaded = YES;
    self.lastLoadError = nil;
    return YES;
}

- (BOOL)startWithArguments:(NSArray<NSString *> *)arguments
                 targetFPS:(int)targetFPS
                  enable3D:(BOOL)enable3D
                     error:(NSError **)error {
    if (self.isRunning) {
        if (error) {
            *error = [NSError errorWithDomain:@"WinARM" code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"ВМ уже запущена"}];
        }
        return NO;
    }

    if (gWinARMHasRunQEMUOnce) {
        if (error) {
            *error = [NSError errorWithDomain:@"WinARM" code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"Для повторного запуска ВМ закройте и заново откройте приложение WinARM (глобальное состояние QEMU нельзя сбрасывать в одном процессе)."}];
        }
        return NO;
    }

    if (![self loadQEMULibraryIfNeeded]) {
        if (error) {
            *error = [NSError errorWithDomain:@"WinARM" code:2
                                     userInfo:@{NSLocalizedDescriptionKey: self.lastLoadError ?: @"Ошибка загрузки QEMU"}];
        }
        return NO;
    }

    gWinARMHasRunQEMUOnce = YES;

    _pendingArgs = [arguments copy];
    _pendingFPS = targetFPS > 0 ? targetFPS : 60;
    _pendingEnable3D = enable3D;
    self.isRunning = YES;

    pthread_attr_t attr;
    pthread_attr_init(&attr);
    pthread_attr_setstacksize(&attr, 8 * 1024 * 1024);
    pthread_attr_set_qos_class_np(&attr, QOS_CLASS_USER_INTERACTIVE, 0);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);

    void *retainedSelf = (__bridge_retained void *)self;
    int rc = pthread_create(&_vmThread, &attr, qemu_pthread_trampoline, retainedSelf);
    pthread_attr_destroy(&attr);

    if (rc != 0) {
        CFRelease(retainedSelf);
        self.isRunning = NO;
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:rc
                                     userInfo:@{NSLocalizedDescriptionKey: @"Не удалось создать поток QEMU"}];
        }
        return NO;
    }
    _hasThread = YES;
    return YES;
}

- (void)runVMThreadEntry {
    // Capture QEMU stdout/stderr/signals/atexit/backtrace into Documents/last_boot.log.
    NSString *docsDir = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docsDir) {
        NSString *logPath = [docsDir stringByAppendingPathComponent:@"last_boot.log"];
        int logFd = open(logPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
        if (logFd >= 0) {
            gBootLogFd = logFd;
            dup2(logFd, STDERR_FILENO);
            dup2(logFd, STDOUT_FILENO);
            setvbuf(stderr, NULL, _IONBF, 0);
            setvbuf(stdout, NULL, _IONBF, 0);
            BOOL tci = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"WinARMTCIEnabled"] boolValue];
            NSString *tcgMode = [NSBundle.mainBundle objectForInfoDictionaryKey:@"WinARMTCGMode"] ?: (tci ? @"tci" : @"jit");
            fprintf(stderr, "=== WinARM Boot Log v3 (TCG_MODE=%s, NO_JIT=%d, 3D=%d, argc=%lu) ===\n",
                    tcgMode.UTF8String, tci ? 1 : 0, _pendingEnable3D ? 1 : 0, (unsigned long)_pendingArgs.count);
            for (NSString *a in _pendingArgs) {
                fprintf(stderr, "  arg: %s\n", a.UTF8String);
            }
            fsync(logFd);
        }
    }
    install_crash_diagnostics();

    int argc = (int)_pendingArgs.count;
    char **argv = calloc((size_t)argc + 1, sizeof(char *));
    for (int i = 0; i < argc; i++) {
        argv[i] = strdup(_pendingArgs[i].UTF8String);
    }

    WinARMCallbacks cb;
    memset(&cb, 0, sizeof(cb));
    cb.ctx = (__bridge void *)self;
    cb.on_display_switch = trampoline_display_switch;
    cb.on_display_update = trampoline_display_update;
    cb.on_gl_scanout = trampoline_gl_scanout;
    cb.on_gl_update = trampoline_gl_update;
    cb.on_cursor_define = trampoline_cursor_define;
    cb.on_cursor_move = trampoline_cursor_move;
    cb.on_audio_pcm = trampoline_audio_pcm;
    cb.on_hmp_response = trampoline_hmp_response;
    cb.on_state_log = trampoline_state_log;
    _sym.set_callbacks(&cb);

    if (_pendingEnable3D) {
        int glrc = _sym.init_gl_display();
        if (self.onLog) {
            self.onLog([NSString stringWithFormat:@"3D init_gl_display rc=%d (MoltenVK=%d, DXMT=%d)",
                        glrc, self.hasMoltenVKICD ? 1 : 0, self.hasDXMTBackend ? 1 : 0]);
        }
    }

    if (self.onLog) {
        NSString *msg = [NSString stringWithFormat:@"Launching QEMU (%d args, 3D=%d)...", argc, _pendingEnable3D ? 1 : 0];
        fprintf(stderr, "[step 1] %s\n", msg.UTF8String);
        if (gBootLogFd >= 0) fsync(gBootLogFd);
        self.onLog(msg);
    }

    fprintf(stderr, "[step 2] calling qemu_init()\n");
    if (gBootLogFd >= 0) fsync(gBootLogFd);
    _sym.qemu_init(argc, argv);

    fprintf(stderr, "[step 3] qemu_init() returned! calling attach_console(%d)\n", _pendingFPS);
    if (gBootLogFd >= 0) fsync(gBootLogFd);
    int arc = _sym.attach_console(_pendingFPS);

    fprintf(stderr, "[step 4] attach_console() returned %d! entering qemu_main_loop()\n", arc);
    if (gBootLogFd >= 0) fsync(gBootLogFd);
    int status = _sym.qemu_main_loop();

    fprintf(stderr, "[step 5] qemu_main_loop() returned %d\n", status);
    if (gBootLogFd >= 0) fsync(gBootLogFd);

    _sym.detach_console();
    _sym.set_callbacks(NULL);
    _sym.qemu_cleanup(status);

    for (int i = 0; i < argc; i++) {
        free(argv[i]);
    }
    free(argv);

    self.isRunning = NO;
    if (self.onExit) {
        self.onExit(status);
    }
}

- (void)notifyGLFrameDone {
    if (self.isRunning && _sym.gl_frame_done) {
        _sym.gl_frame_done();
    }
}

- (void)setGLPaused:(BOOL)paused {
    if (self.isRunning && _sym.gl_set_paused) {
        _sym.gl_set_paused(paused ? true : false);
    }
}

- (void)setRefreshHz:(int)targetFPS {
    if (self.isRunning && _sym.set_refresh_hz) {
        _sym.set_refresh_hz(targetFPS);
    }
}

- (void)sendKeyQCode:(int)qcode down:(BOOL)down {
    if (self.isRunning && _sym.send_key_qcode) {
        _sym.send_key_qcode(qcode, down ? true : false);
    }
}

- (void)sendMouseAbsX:(int)x y:(int)y width:(int)width height:(int)height {
    if (self.isRunning && _sym.send_mouse_abs) {
        _sym.send_mouse_abs(x, y, width, height);
    }
}

- (void)sendMouseRelDX:(int)dx dy:(int)dy {
    if (self.isRunning && _sym.send_mouse_rel) {
        _sym.send_mouse_rel(dx, dy);
    }
}

- (void)sendMouseButton:(int)button down:(BOOL)down {
    if (self.isRunning && _sym.send_mouse_btn) {
        _sym.send_mouse_btn(button, down ? true : false);
    }
}

- (void)sendScroll:(int)delta {
    if (self.isRunning && _sym.send_scroll) {
        _sym.send_scroll(delta);
    }
}

- (void)requestPowerdown {
    if (self.isRunning && _sym.request_powerdown) {
        _sym.request_powerdown();
    }
}

- (void)requestReset {
    if (self.isRunning && _sym.request_reset) {
        _sym.request_reset();
    }
}

- (void)requestQuit {
    if (self.isRunning && _sym.request_quit) {
        _sym.request_quit();
    }
}

- (void)sendHMPAsync:(uint64_t)requestId command:(NSString *)command {
    if (self.isRunning && _sym.send_hmp_async && command.length > 0) {
        _sym.send_hmp_async(requestId, command.UTF8String);
    }
}

@end
