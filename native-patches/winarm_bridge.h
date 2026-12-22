#ifndef WINARM_BRIDGE_H
#define WINARM_BRIDGE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#if defined(__GNUC__) || defined(__clang__)
#define WINARM_API __attribute__((visibility("default"), used))
#else
#define WINARM_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef enum WinARMMouseButton {
    WINARM_BTN_LEFT = 0,
    WINARM_BTN_MIDDLE = 1,
    WINARM_BTN_RIGHT = 2,
    WINARM_BTN_WHEEL_UP = 3,
    WINARM_BTN_WHEEL_DOWN = 4,
    WINARM_BTN_SIDE = 5,
    WINARM_BTN_EXTRA = 6,
} WinARMMouseButton;

typedef enum WinARMGLScanoutKind {
    WINARM_SCANOUT_NONE = 0,
    /* native_handle is an id<MTLTexture> (unretained during callback; host must retain). */
    WINARM_SCANOUT_METAL_TEXTURE = 1,
    /* native_handle is an IOSurfaceRef owned by bridge (host must CFRetain during callback). */
    WINARM_SCANOUT_IOSURFACE = 2,
} WinARMGLScanoutKind;

typedef struct WinARMCallbacks {
    void *ctx;
    /* Called on QEMU main thread when framebuffer dimensions or format change. */
    void (*on_display_switch)(void *ctx, int width, int height);
    /* Called on QEMU main thread with BGRA8888 pixels (bytes_per_row = stride). */
    void (*on_display_update)(void *ctx,
                              const uint8_t *bgra_data,
                              int full_width,
                              int full_height,
                              int stride,
                              int x, int y, int w, int h);
    /* Called on QEMU main thread when a 3D hardware scanout is bound (or disabled when kind == NONE). */
    void (*on_gl_scanout)(void *ctx,
                          int kind,
                          void *native_handle,
                          uint32_t backing_width,
                          uint32_t backing_height,
                          uint32_t x, uint32_t y,
                          uint32_t w, uint32_t h,
                          bool y_0_top);
    /* Called on QEMU main thread when a 3D scanout dirty rect is ready to present. */
    void (*on_gl_update)(void *ctx,
                         uint32_t x, uint32_t y,
                         uint32_t w, uint32_t h);
    /* Called when guest cursor image changes (BGRA/ARGB 32-bit pixels). */
    void (*on_cursor_define)(void *ctx,
                             const uint32_t *argb_data,
                             int width, int height,
                             int hot_x, int hot_y);
    /* Called when guest cursor position or visibility changes. */
    void (*on_cursor_move)(void *ctx, int x, int y, bool visible);
    /* Called with interleaved PCM samples from winarmaudio driver. */
    void (*on_audio_pcm)(void *ctx,
                         const void *data,
                         size_t num_bytes,
                         int sample_rate,
                         int channels,
                         int bits_per_sample,
                         bool is_float,
                         bool is_signed);
    /* Called for HMP command responses or runtime messages. */
    void (*on_hmp_response)(void *ctx, uint64_t request_id, const char *text);
    /* Called when QEMU finishes shutdown / reset state changes. */
    void (*on_state_log)(void *ctx, const char *message);
} WinARMCallbacks;

/* Host-side registration (safe before qemu_init). */
WINARM_API void winarm_set_callbacks(const WinARMCallbacks *cb);

/* Initialize ANGLE Metal EGL display and set display_opengl = DISPLAY_GL_MODE_ES.
 * MUST be called before qemu_init() when starting a 3D display device (virtio-ramfb-gl / virtio-gpu-gl-pci). */
WINARM_API int winarm_init_gl_display(void);

/* Attach DisplayChangeListener + DisplayGLCtx + BH input queue after qemu_init, before qemu_main_loop. */
WINARM_API int winarm_attach_console(int target_fps);

/* Detach DisplayChangeListener before qemu_cleanup. */
WINARM_API void winarm_detach_console(void);

/* Notify bridge that the host Metal command buffer finished presenting the current GL frame. */
WINARM_API void winarm_gl_frame_done(void);

/* Tell bridge whether the iOS app is backgrounded/paused (unblocks GL immediately to avoid guest TDR). */
WINARM_API void winarm_gl_set_paused(bool paused);

/* Update display refresh interval dynamically (e.g. 60 or 120 Hz). */
WINARM_API void winarm_set_refresh_hz(int target_fps);

/* Thread-safe input API (callable from UI/touch/GameController threads). */
WINARM_API void winarm_send_key_qcode(int qcode, bool down);
WINARM_API void winarm_send_mouse_abs(int x, int y, int width, int height);
WINARM_API void winarm_send_mouse_rel(int dx, int dy);
WINARM_API void winarm_send_mouse_btn(int button, bool down);
WINARM_API void winarm_send_scroll(int vertical_delta);

/* Thread-safe power / control API. */
WINARM_API void winarm_request_powerdown(void);
WINARM_API void winarm_request_reset(void);
WINARM_API void winarm_request_quit(void);
WINARM_API void winarm_send_hmp_async(uint64_t request_id, const char *command);

/* Internal hook used by audio/winarmaudio.c. */
WINARM_API void winarm_audio_dispatch(const void *data,
                           size_t num_bytes,
                           int sample_rate,
                           int channels,
                           int bits_per_sample,
                           bool is_float,
                           bool is_signed);

/* Query bridge ABI version (returns 2). */
WINARM_API int winarm_bridge_version(void);
WINARM_API void winarm_audio_force_link(void);

#ifdef __cplusplus
}
#endif

#endif /* WINARM_BRIDGE_H */
