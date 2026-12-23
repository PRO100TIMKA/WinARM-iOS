/*
 * WinARM in-process Display (2D + Zero-Copy Metal/ANGLE 3D)/Input/HMP bridge
 * for QEMU 10.0+ on iOS arm64.
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "ui/winarm_bridge.h"

#include "pixman.h"
#include "qapi/error.h"
#include "qapi/qapi-commands-misc.h"
#include "qapi/qapi-types-ui.h"
#include "qemu/main-loop.h"
#include "qemu/thread.h"
#include "qemu/timer.h"
#include "system/runstate.h"
#include "ui/console.h"
#include "ui/input.h"
#include "ui/surface.h"

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
#include "ui/egl-context.h"
#include "ui/egl-helpers.h"
#include "ui/shader.h"
#endif

#if defined(__APPLE__) && defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
#include <CoreFoundation/CoreFoundation.h>
#include <IOSurface/IOSurfaceRef.h>
#ifndef EGL_IOSURFACE_ANGLE
#define EGL_IOSURFACE_ANGLE 0x3454
#endif
#ifndef EGL_TEXTURE_INTERNAL_FORMAT_ANGLE
#define EGL_TEXTURE_INTERNAL_FORMAT_ANGLE 0x345D
#endif
#ifndef EGL_IOSURFACE_PLANE_ANGLE
#define EGL_IOSURFACE_PLANE_ANGLE 0x345A
#endif
#ifndef EGL_TEXTURE_TYPE_ANGLE
#define EGL_TEXTURE_TYPE_ANGLE 0x345B
#endif
#ifndef EGL_TEXTURE_RECTANGLE_ANGLE
#define EGL_TEXTURE_RECTANGLE_ANGLE 0x3480
#endif
#ifndef GL_TEXTURE_RECTANGLE
#define GL_TEXTURE_RECTANGLE 0x84F5
#endif
#ifndef GL_BGRA_EXT
#define GL_BGRA_EXT 0x80E1
#endif
#endif

extern int display_opengl;

typedef enum WinARMEventKind {
    EVT_KEY = 1,
    EVT_MOUSE_ABS,
    EVT_MOUSE_REL,
    EVT_MOUSE_BTN,
    EVT_POWERDOWN,
    EVT_RESET,
    EVT_QUIT,
    EVT_HMP,
    EVT_REFRESH_HZ,
    EVT_GL_FRAME_DONE,
} WinARMEventKind;

typedef struct WinARMEvent {
    WinARMEventKind kind;
    int a;
    int b;
    int c;
    int d;
    bool flag;
    uint64_t req_id;
    char *text;
} WinARMEvent;

#define WINARM_EVENT_CAP 1024
#define WINARM_GL_UNBLOCK_TIMEOUT_MS 120

static WinARMCallbacks g_cb = {0};
static QemuMutex g_cb_lock;
static QemuMutex g_evt_lock;
static bool g_locks_inited = false;

static WinARMEvent g_queue[WINARM_EVENT_CAP];
static size_t g_q_head = 0;
static size_t g_q_tail = 0;

static QEMUBH *g_drain_bh = NULL;
static DisplayChangeListener g_dcl;
static bool g_dcl_registered = false;
static uint8_t *g_conv_buf = NULL;
static size_t g_conv_cap = 0;
static int g_cur_w = 0;
static int g_cur_h = 0;

static bool g_gl_blocked = false;
static bool g_gl_paused = false;
static QEMUTimer *g_gl_unblock_timer = NULL;

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
static bool g_gl_inited = false;
static DisplayGLCtx g_dgc;
static QEMUGLContext g_primary_gl_ctx = NULL;
static QemuGLShader *g_gls = NULL;
#if defined(__APPLE__)
static IOSurfaceRef g_iosurface = NULL;
static EGLSurface g_iosurface_esurf = EGL_NO_SURFACE;
static egl_fb g_iosurface_fb = EGL_FB_INIT;
static uint32_t g_iosurface_w = 0;
static uint32_t g_iosurface_h = 0;
static uint32_t g_gl_scanout_tex_id = 0;
static bool g_gl_scanout_y0_top = false;
static bool g_gl_scanout_is_native_metal = false;
#endif
#endif

static void ensure_locks(void)
{
    if (!g_locks_inited) {
        qemu_mutex_init(&g_cb_lock);
        qemu_mutex_init(&g_evt_lock);
        g_locks_inited = true;
    }
}

static InputButton map_mouse_button(int btn)
{
    switch (btn) {
    case WINARM_BTN_LEFT: return INPUT_BUTTON_LEFT;
    case WINARM_BTN_MIDDLE: return INPUT_BUTTON_MIDDLE;
    case WINARM_BTN_RIGHT: return INPUT_BUTTON_RIGHT;
    case WINARM_BTN_WHEEL_UP: return INPUT_BUTTON_WHEEL_UP;
    case WINARM_BTN_WHEEL_DOWN: return INPUT_BUTTON_WHEEL_DOWN;
    case WINARM_BTN_SIDE: return INPUT_BUTTON_SIDE;
    case WINARM_BTN_EXTRA: return INPUT_BUTTON_EXTRA;
    default: return INPUT_BUTTON_LEFT;
    }
}

static void log_msg(const char *msg)
{
    WinARMCallbacks cb;
    ensure_locks();
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);
    if (cb.on_state_log) {
        cb.on_state_log(cb.ctx, msg);
    }
}

static void gl_unblock_now(void)
{
    if (g_gl_unblock_timer) {
        timer_del(g_gl_unblock_timer);
    }
    if (g_gl_blocked && g_dcl_registered && g_dcl.con) {
        g_gl_blocked = false;
        graphic_hw_gl_block(g_dcl.con, false);
    }
}

static void gl_unblock_timer_cb(void *opaque)
{
    (void)opaque;
    gl_unblock_now();
}

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
static void gl_arm_block(void)
{
    if (!g_dcl_registered || !g_dcl.con) {
        return;
    }
    if (__atomic_load_n(&g_gl_paused, __ATOMIC_ACQUIRE)) {
        /* App is backgrounded/paused: never stall guest GPU into Windows TDR 0x7E. */
        return;
    }
    if (!g_gl_blocked) {
        g_gl_blocked = true;
        graphic_hw_gl_block(g_dcl.con, true);
    }
    if (g_gl_unblock_timer) {
        timer_mod(g_gl_unblock_timer,
                  qemu_clock_get_ms(QEMU_CLOCK_REALTIME) + WINARM_GL_UNBLOCK_TIMEOUT_MS);
    }
}
#endif

static void enqueue_event(WinARMEvent evt)
{
    ensure_locks();
    qemu_mutex_lock(&g_evt_lock);
    size_t next = (g_q_tail + 1) % WINARM_EVENT_CAP;
    if (next == g_q_head) {
        if (g_queue[g_q_head].text) {
            g_free(g_queue[g_q_head].text);
            g_queue[g_q_head].text = NULL;
        }
        g_q_head = (g_q_head + 1) % WINARM_EVENT_CAP;
    }
    g_queue[g_q_tail] = evt;
    g_q_tail = next;
    QEMUBH *bh = g_drain_bh;
    qemu_mutex_unlock(&g_evt_lock);

    if (bh) {
        qemu_bh_schedule(bh);
    }
}

static void winarm_drain_queue_bh(void *opaque)
{
    (void)opaque;
    for (;;) {
        WinARMEvent evt;
        bool has_evt = false;

        qemu_mutex_lock(&g_evt_lock);
        if (g_q_head != g_q_tail) {
            evt = g_queue[g_q_head];
            g_queue[g_q_head].text = NULL;
            g_q_head = (g_q_head + 1) % WINARM_EVENT_CAP;
            has_evt = true;
        }
        qemu_mutex_unlock(&g_evt_lock);

        if (!has_evt) {
            break;
        }

        switch (evt.kind) {
        case EVT_KEY:
            if (evt.a >= 0 && evt.a < Q_KEY_CODE__MAX) {
                qemu_input_event_send_key_qcode(NULL, (QKeyCode)evt.a, evt.flag);
            }
            break;
        case EVT_MOUSE_ABS: {
            int max_x = evt.c > 1 ? evt.c - 1 : 1;
            int max_y = evt.d > 1 ? evt.d - 1 : 1;
            int x = evt.a < 0 ? 0 : (evt.a > max_x ? max_x : evt.a);
            int y = evt.b < 0 ? 0 : (evt.b > max_y ? max_y : evt.b);
            qemu_input_queue_abs(NULL, INPUT_AXIS_X, x, 0, max_x);
            qemu_input_queue_abs(NULL, INPUT_AXIS_Y, y, 0, max_y);
            qemu_input_event_sync();
            break;
        }
        case EVT_MOUSE_REL:
            qemu_input_queue_rel(NULL, INPUT_AXIS_X, evt.a);
            qemu_input_queue_rel(NULL, INPUT_AXIS_Y, evt.b);
            qemu_input_event_sync();
            break;
        case EVT_MOUSE_BTN:
            qemu_input_queue_btn(NULL, map_mouse_button(evt.a), evt.flag);
            qemu_input_event_sync();
            break;
        case EVT_POWERDOWN:
            qemu_system_powerdown_request();
            break;
        case EVT_RESET:
            qemu_system_reset_request(SHUTDOWN_CAUSE_HOST_UI);
            break;
        case EVT_QUIT:
            qemu_system_shutdown_request(SHUTDOWN_CAUSE_HOST_UI);
            break;
        case EVT_REFRESH_HZ:
            if (g_dcl_registered && evt.a >= 15 && evt.a <= 240) {
                int interval_ms = 1000 / evt.a;
                if (interval_ms < 8) {
                    interval_ms = 8;
                }
                update_displaychangelistener(&g_dcl, interval_ms);
            }
            break;
        case EVT_GL_FRAME_DONE:
            gl_unblock_now();
            break;
        case EVT_HMP:
            if (evt.text) {
                Error *err = NULL;
                char *resp = qmp_human_monitor_command(evt.text, false, 0, &err);
                const char *out = resp ? resp : (err ? error_get_pretty(err) : "");
                WinARMCallbacks cb;
                qemu_mutex_lock(&g_cb_lock);
                cb = g_cb;
                qemu_mutex_unlock(&g_cb_lock);
                if (cb.on_hmp_response) {
                    cb.on_hmp_response(cb.ctx, evt.req_id, out);
                }
                if (err) {
                    error_free(err);
                }
                g_free(resp);
                g_free(evt.text);
            }
            break;
        }
    }
}

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL) && defined(__APPLE__)
static void iosurface_destroy(void)
{
    if (g_iosurface_esurf != EGL_NO_SURFACE && qemu_egl_display) {
        if (g_primary_gl_ctx) {
            eglMakeCurrent(qemu_egl_display, g_iosurface_esurf, g_iosurface_esurf, g_primary_gl_ctx);
            eglReleaseTexImage(qemu_egl_display, g_iosurface_esurf, EGL_BACK_BUFFER);
            egl_fb_destroy(&g_iosurface_fb);
        }
        qemu_egl_destroy_surface(g_iosurface_esurf);
        g_iosurface_esurf = EGL_NO_SURFACE;
    }
    if (g_iosurface) {
        CFRelease(g_iosurface);
        g_iosurface = NULL;
    }
    g_iosurface_w = 0;
    g_iosurface_h = 0;
}

static bool iosurface_ensure(uint32_t width, uint32_t height)
{
    if (width == 0 || height == 0 || !qemu_egl_display || !g_primary_gl_ctx) {
        return false;
    }
    if (g_iosurface && g_iosurface_w == width && g_iosurface_h == height &&
        g_iosurface_esurf != EGL_NO_SURFACE) {
        return true;
    }
    iosurface_destroy();

    int bpe = 4;
    int bytes_per_row = (int)IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, (size_t)width * bpe);
    size_t alloc_size = IOSurfaceAlignProperty(kIOSurfaceAllocSize, (size_t)bytes_per_row * height);

    CFMutableDictionaryRef dict = CFDictionaryCreateMutable(
        kCFAllocatorDefault, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    if (!dict) {
        return false;
    }
    int w_i = (int)width;
    int h_i = (int)height;
    uint32_t fmt = 'BGRA';
    int64_t alloc_i = (int64_t)alloc_size;

    CFNumberRef cf_w = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &w_i);
    CFNumberRef cf_h = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &h_i);
    CFNumberRef cf_bpe = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &bpe);
    CFNumberRef cf_bpr = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &bytes_per_row);
    CFNumberRef cf_alloc = CFNumberCreate(kCFAllocatorDefault, kCFNumberSInt64Type, &alloc_i);
    CFNumberRef cf_fmt = CFNumberCreate(kCFAllocatorDefault, kCFNumberIntType, &fmt);

    CFDictionarySetValue(dict, kIOSurfaceWidth, cf_w);
    CFDictionarySetValue(dict, kIOSurfaceHeight, cf_h);
    CFDictionarySetValue(dict, kIOSurfaceBytesPerElement, cf_bpe);
    CFDictionarySetValue(dict, kIOSurfaceBytesPerRow, cf_bpr);
    CFDictionarySetValue(dict, kIOSurfaceAllocSize, cf_alloc);
    CFDictionarySetValue(dict, kIOSurfacePixelFormat, cf_fmt);

    CFRelease(cf_w);
    CFRelease(cf_h);
    CFRelease(cf_bpe);
    CFRelease(cf_bpr);
    CFRelease(cf_alloc);
    CFRelease(cf_fmt);

    IOSurfaceRef surf = IOSurfaceCreate(dict);
    CFRelease(dict);
    if (!surf) {
        log_msg("winarm_bridge: IOSurfaceCreate failed");
        return false;
    }

    EGLint target = 0;
    GLenum tex_target = GL_TEXTURE_2D;
    if (eglGetConfigAttrib(qemu_egl_display, qemu_egl_config,
                           EGL_BIND_TO_TEXTURE_TARGET_ANGLE, &target) == EGL_TRUE) {
        if (target == EGL_TEXTURE_RECTANGLE_ANGLE) {
            tex_target = GL_TEXTURE_RECTANGLE;
        }
    }

    const EGLint attribs[] = {
        EGL_WIDTH,                         (EGLint)width,
        EGL_HEIGHT,                        (EGLint)height,
        EGL_IOSURFACE_PLANE_ANGLE,         0,
        EGL_TEXTURE_TARGET,                target ? target : EGL_TEXTURE_2D,
        EGL_TEXTURE_INTERNAL_FORMAT_ANGLE, GL_BGRA_EXT,
        EGL_TEXTURE_FORMAT,                EGL_TEXTURE_RGBA,
        EGL_TEXTURE_TYPE_ANGLE,            GL_UNSIGNED_BYTE,
        EGL_NONE,                          EGL_NONE,
    };

    EGLSurface esurf = qemu_egl_init_buffer_surface(
        g_primary_gl_ctx, EGL_IOSURFACE_ANGLE, (EGLClientBuffer)surf, attribs);
    if (esurf == EGL_NO_SURFACE) {
        log_msg("winarm_bridge: EGL IOSurface pbuffer creation failed");
        CFRelease(surf);
        return false;
    }

    eglMakeCurrent(qemu_egl_display, esurf, esurf, g_primary_gl_ctx);
    egl_fb_setup_new_tex_target(&g_iosurface_fb, (int)width, (int)height, tex_target);
    if (eglBindTexImage(qemu_egl_display, esurf, EGL_BACK_BUFFER) != EGL_TRUE) {
        log_msg("winarm_bridge: eglBindTexImage failed");
        egl_fb_destroy(&g_iosurface_fb);
        qemu_egl_destroy_surface(esurf);
        CFRelease(surf);
        return false;
    }

    g_iosurface = surf;
    g_iosurface_esurf = esurf;
    g_iosurface_w = width;
    g_iosurface_h = height;
    return true;
}

static void iosurface_blit_gl_texture(uint32_t src_tex, bool flip)
{
    if (!g_iosurface || g_iosurface_esurf == EGL_NO_SURFACE || !g_gls || src_tex == 0) {
        return;
    }
    egl_fb tmp_fb = { .texture = src_tex, .texture_target = GL_TEXTURE_2D };
    eglMakeCurrent(qemu_egl_display, g_iosurface_esurf, g_iosurface_esurf, g_primary_gl_ctx);
    egl_texture_blit(g_gls, &g_iosurface_fb, &tmp_fb, flip);
    glFlush();
}
#endif

static void convert_surface_to_bgra(DisplaySurface *s, int x, int y, int w, int h,
                                    const uint8_t **out_ptr, int *out_stride)
{
    pixman_format_code_t fmt = surface_format(s);
    int full_w = surface_width(s);
    int full_h = surface_height(s);
    int src_stride = surface_stride(s);
    const uint8_t *src = surface_data(s);

    if (fmt == PIXMAN_a8r8g8b8 || fmt == PIXMAN_x8r8g8b8) {
        *out_ptr = src;
        *out_stride = src_stride;
        return;
    }

    size_t needed = (size_t)full_w * (size_t)full_h * 4;
    if (needed > g_conv_cap) {
        g_free(g_conv_buf);
        g_conv_buf = g_malloc(needed);
        g_conv_cap = needed;
    }
    int dst_stride = full_w * 4;

    for (int row = y; row < y + h; row++) {
        uint8_t *dst_row = g_conv_buf + row * dst_stride;
        if (fmt == PIXMAN_a8b8g8r8 || fmt == PIXMAN_x8b8g8r8) {
            const uint8_t *sp = src + row * src_stride + x * 4;
            uint8_t *dp = dst_row + x * 4;
            for (int col = 0; col < w; col++) {
                dp[0] = sp[2];
                dp[1] = sp[1];
                dp[2] = sp[0];
                dp[3] = 0xFF;
                sp += 4;
                dp += 4;
            }
        } else if (fmt == PIXMAN_r5g6b5) {
            const uint16_t *sp = (const uint16_t *)(src + row * src_stride) + x;
            uint8_t *dp = dst_row + x * 4;
            for (int col = 0; col < w; col++) {
                uint16_t px = sp[col];
                dp[0] = (uint8_t)(((px & 0x001F) * 255) / 31);
                dp[1] = (uint8_t)((((px >> 5) & 0x003F) * 255) / 63);
                dp[2] = (uint8_t)((((px >> 11) & 0x001F) * 255) / 31);
                dp[3] = 0xFF;
                dp += 4;
            }
        } else {
            memset(dst_row + x * 4, 0, (size_t)w * 4);
        }
    }

    *out_ptr = g_conv_buf;
    *out_stride = dst_stride;
}

static void winarm_dpy_refresh(DisplayChangeListener *dcl)
{
    graphic_hw_update(dcl->con);
}

static void winarm_dpy_gfx_switch(DisplayChangeListener *dcl, DisplaySurface *new_surface)
{
    (void)dcl;
    if (!new_surface) {
        return;
    }
    int w = surface_width(new_surface);
    int h = surface_height(new_surface);
    g_cur_w = w;
    g_cur_h = h;

    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);

    if (cb.on_display_switch) {
        cb.on_display_switch(cb.ctx, w, h);
    }

    if (w > 0 && h > 0 && cb.on_display_update) {
        const uint8_t *ptr = NULL;
        int stride = 0;
        convert_surface_to_bgra(new_surface, 0, 0, w, h, &ptr, &stride);
        cb.on_display_update(cb.ctx, ptr, w, h, stride, 0, 0, w, h);
    }
}

static void winarm_dpy_gfx_update(DisplayChangeListener *dcl, int x, int y, int w, int h)
{
    if (!dcl->con) {
        return;
    }
    DisplaySurface *s = qemu_console_surface(dcl->con);
    if (!s || w <= 0 || h <= 0) {
        return;
    }
    int fw = surface_width(s);
    int fh = surface_height(s);
    if (x < 0) { w += x; x = 0; }
    if (y < 0) { h += y; y = 0; }
    if (x + w > fw) { w = fw - x; }
    if (y + h > fh) { h = fh - y; }
    if (w <= 0 || h <= 0) {
        return;
    }

    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);

    if (fw != g_cur_w || fh != g_cur_h) {
        g_cur_w = fw;
        g_cur_h = fh;
        if (cb.on_display_switch) {
            cb.on_display_switch(cb.ctx, fw, fh);
        }
    }
    if (cb.on_display_update) {
        const uint8_t *ptr = NULL;
        int stride = 0;
        convert_surface_to_bgra(s, x, y, w, h, &ptr, &stride);
        cb.on_display_update(cb.ctx, ptr, fw, fh, stride, x, y, w, h);
    }
}

static void winarm_dpy_mouse_set(DisplayChangeListener *dcl, int x, int y, bool on)
{
    (void)dcl;
    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);
    if (cb.on_cursor_move) {
        cb.on_cursor_move(cb.ctx, x, y, on);
    }
}

static void winarm_dpy_cursor_define(DisplayChangeListener *dcl, QEMUCursor *cursor)
{
    (void)dcl;
    if (!cursor || cursor->width <= 0 || cursor->height <= 0) {
        return;
    }
    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);
    if (cb.on_cursor_define) {
        cb.on_cursor_define(cb.ctx, cursor->data, cursor->width, cursor->height,
                            cursor->hot_x, cursor->hot_y);
    }
}

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
static void winarm_dpy_gl_scanout_disable(DisplayChangeListener *dcl)
{
    (void)dcl;
#if defined(__APPLE__)
    g_gl_scanout_tex_id = 0;
    g_gl_scanout_is_native_metal = false;
#endif
    gl_unblock_now();

    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);
    if (cb.on_gl_scanout) {
        cb.on_gl_scanout(cb.ctx, WINARM_SCANOUT_NONE, NULL, 0, 0, 0, 0, 0, 0, false);
    }
}

static void winarm_dpy_gl_scanout_texture(DisplayChangeListener *dcl,
                                          uint32_t backing_id,
                                          bool backing_y_0_top,
                                          uint32_t backing_width,
                                          uint32_t backing_height,
                                          uint32_t x, uint32_t y,
                                          uint32_t w, uint32_t h,
                                          ScanoutTextureNative native)
{
    (void)dcl;
    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);

    if (native.type == SCANOUT_TEXTURE_NATIVE_TYPE_METAL && native.handle) {
        /* Direct zero-copy id<MTLTexture> from MoltenVK (Venus) or DXMT (Neptune). */
#if defined(__APPLE__)
        g_gl_scanout_is_native_metal = true;
        g_gl_scanout_tex_id = 0;
#endif
        if (cb.on_gl_scanout) {
            cb.on_gl_scanout(cb.ctx, WINARM_SCANOUT_METAL_TEXTURE, native.handle,
                             backing_width, backing_height, x, y, w, h, backing_y_0_top);
        }
        return;
    }

#if defined(__APPLE__)
    /* Fallback zero-copy path for VirGL / OpenGL ES textures rendered by ANGLE (Metal). */
    g_gl_scanout_is_native_metal = false;
    g_gl_scanout_tex_id = backing_id;
    g_gl_scanout_y0_top = backing_y_0_top;
    if (backing_id != 0 && backing_width > 0 && backing_height > 0 &&
        iosurface_ensure(backing_width, backing_height)) {
        iosurface_blit_gl_texture(backing_id, !backing_y_0_top);
        if (cb.on_gl_scanout) {
            cb.on_gl_scanout(cb.ctx, WINARM_SCANOUT_IOSURFACE, (void *)g_iosurface,
                             backing_width, backing_height, x, y, w, h, true);
        }
        return;
    }
#endif

    if (cb.on_gl_scanout) {
        cb.on_gl_scanout(cb.ctx, WINARM_SCANOUT_NONE, NULL, 0, 0, 0, 0, 0, 0, false);
    }
}

static void winarm_dpy_gl_update(DisplayChangeListener *dcl,
                                 uint32_t x, uint32_t y,
                                 uint32_t w, uint32_t h)
{
    (void)dcl;
#if defined(__APPLE__)
    if (!g_gl_scanout_is_native_metal && g_gl_scanout_tex_id != 0 && g_iosurface) {
        iosurface_blit_gl_texture(g_gl_scanout_tex_id, !g_gl_scanout_y0_top);
    }
#endif

    WinARMCallbacks cb;
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);

    if (cb.on_gl_update) {
        gl_arm_block();
        cb.on_gl_update(cb.ctx, x, y, w, h);
    }
}

static bool winarm_gl_is_compatible_dcl(DisplayGLCtx *dgc, DisplayChangeListener *dcl)
{
    (void)dgc;
    return dcl == &g_dcl;
}

static QEMUGLContext winarm_gl_create_context(DisplayGLCtx *dgc, QEMUGLParams *params)
{
    if (g_primary_gl_ctx && qemu_egl_display) {
        eglMakeCurrent(qemu_egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE, g_primary_gl_ctx);
    }
    return qemu_egl_create_context(dgc, params);
}

static void winarm_gl_destroy_context(DisplayGLCtx *dgc, QEMUGLContext ctx)
{
    qemu_egl_destroy_context(dgc, ctx);
}

static int winarm_gl_make_context_current(DisplayGLCtx *dgc, QEMUGLContext ctx)
{
    return qemu_egl_make_context_current(dgc, ctx);
}

static const DisplayGLCtxOps winarm_dgc_ops = {
    .dpy_gl_ctx_is_compatible_dcl = winarm_gl_is_compatible_dcl,
    .dpy_gl_ctx_create            = winarm_gl_create_context,
    .dpy_gl_ctx_destroy           = winarm_gl_destroy_context,
    .dpy_gl_ctx_make_current      = winarm_gl_make_context_current,
};

static const DisplayChangeListenerOps winarm_dcl_gl_ops = {
    .dpy_name               = "winarm-metal-gl",
    .dpy_refresh            = winarm_dpy_refresh,
    .dpy_gfx_update         = winarm_dpy_gfx_update,
    .dpy_gfx_switch         = winarm_dpy_gfx_switch,
    .dpy_mouse_set          = winarm_dpy_mouse_set,
    .dpy_cursor_define      = winarm_dpy_cursor_define,
    .dpy_gl_scanout_disable = winarm_dpy_gl_scanout_disable,
    .dpy_gl_scanout_texture = winarm_dpy_gl_scanout_texture,
    .dpy_gl_update          = winarm_dpy_gl_update,
};
#endif /* CONFIG_OPENGL && CONFIG_EGL */

static const DisplayChangeListenerOps winarm_dcl_ops = {
    .dpy_name          = "winarm-metal",
    .dpy_refresh       = winarm_dpy_refresh,
    .dpy_gfx_update    = winarm_dpy_gfx_update,
    .dpy_gfx_switch    = winarm_dpy_gfx_switch,
    .dpy_mouse_set     = winarm_dpy_mouse_set,
    .dpy_cursor_define = winarm_dpy_cursor_define,
};

/* Public C ABI */

WINARM_API int winarm_bridge_version(void)
{
    return 2;
}

WINARM_API void winarm_set_callbacks(const WinARMCallbacks *cb)
{
    ensure_locks();
    qemu_mutex_lock(&g_cb_lock);
    if (cb) {
        g_cb = *cb;
    } else {
        memset(&g_cb, 0, sizeof(g_cb));
    }
    qemu_mutex_unlock(&g_cb_lock);
}

WINARM_API int winarm_init_gl_display(void)
{
#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
    if (g_gl_inited) {
        return 0;
    }
    if (qemu_egl_init_dpy_cocoa(DISPLAY_GL_MODE_ES) < 0) {
        log_msg("winarm_init_gl_display: qemu_egl_init_dpy_cocoa(DISPLAY_GL_MODE_ES) failed");
        return -1;
    }
    g_primary_gl_ctx = qemu_egl_init_ctx();
    if (!g_primary_gl_ctx) {
        log_msg("winarm_init_gl_display: qemu_egl_init_ctx() failed");
        return -1;
    }
    display_opengl = DISPLAY_GL_MODE_ES;
    g_gls = qemu_gl_init_shader();
    g_gl_inited = true;
    log_msg("winarm_init_gl_display: ANGLE Metal EGL display initialized (DISPLAY_GL_MODE_ES)");
    return 0;
#else
    log_msg("winarm_init_gl_display: OpenGL/EGL not compiled into this QEMU build");
    return -1;
#endif
}

WINARM_API int winarm_attach_console(int target_fps)
{
    ensure_locks();
    if (!g_drain_bh) {
        g_drain_bh = qemu_bh_new(winarm_drain_queue_bh, NULL);
    }
    if (!g_gl_unblock_timer) {
        g_gl_unblock_timer = timer_new_ms(QEMU_CLOCK_REALTIME, gl_unblock_timer_cb, NULL);
    }
    if (g_dcl_registered) {
        return 0;
    }
    QemuConsole *con = qemu_console_lookup_by_index(0);
    if (!con) {
        log_msg("winarm_attach_console: no QemuConsole index 0");
        return -1;
    }
    memset(&g_dcl, 0, sizeof(g_dcl));
    g_dcl.con = con;
    g_dcl.update_interval = target_fps >= 90 ? 8 : 16;

#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL)
    if (g_gl_inited) {
        memset(&g_dgc, 0, sizeof(g_dgc));
        g_dgc.ops = &winarm_dgc_ops;
        g_dcl.ops = &winarm_dcl_gl_ops;
        qemu_console_set_display_gl_ctx(con, &g_dgc);
        register_displaychangelistener(&g_dcl);
        g_dcl_registered = true;
        log_msg("winarm_attach_console: Metal 3D GL DisplayChangeListener + DisplayGLCtx attached");
        return 0;
    }
#endif

    g_dcl.ops = &winarm_dcl_ops;
    register_displaychangelistener(&g_dcl);
    g_dcl_registered = true;
    log_msg("winarm_attach_console: Metal 2D DisplayChangeListener attached");
    return 0;
}

WINARM_API void winarm_detach_console(void)
{
    gl_unblock_now();
    if (g_gl_unblock_timer) {
        timer_free(g_gl_unblock_timer);
        g_gl_unblock_timer = NULL;
    }
    if (g_dcl_registered) {
        unregister_displaychangelistener(&g_dcl);
        g_dcl_registered = false;
    }
#if defined(CONFIG_OPENGL) && defined(CONFIG_EGL) && defined(__APPLE__)
    iosurface_destroy();
    if (g_gls) {
        qemu_gl_fini_shader(g_gls);
        g_gls = NULL;
    }
    if (g_primary_gl_ctx && qemu_egl_display) {
        eglDestroyContext(qemu_egl_display, g_primary_gl_ctx);
        g_primary_gl_ctx = NULL;
    }
#endif
    if (g_drain_bh) {
        qemu_bh_delete(g_drain_bh);
        g_drain_bh = NULL;
    }
    if (g_conv_buf) {
        g_free(g_conv_buf);
        g_conv_buf = NULL;
        g_conv_cap = 0;
    }
    qemu_mutex_lock(&g_evt_lock);
    while (g_q_head != g_q_tail) {
        if (g_queue[g_q_head].text) {
            g_free(g_queue[g_q_head].text);
            g_queue[g_q_head].text = NULL;
        }
        g_q_head = (g_q_head + 1) % WINARM_EVENT_CAP;
    }
    qemu_mutex_unlock(&g_evt_lock);
}

WINARM_API void winarm_gl_frame_done(void)
{
    WinARMEvent evt = { .kind = EVT_GL_FRAME_DONE };
    enqueue_event(evt);
}

WINARM_API void winarm_gl_set_paused(bool paused)
{
    __atomic_store_n(&g_gl_paused, paused, __ATOMIC_RELEASE);
    if (paused) {
        winarm_gl_frame_done();
    }
}

WINARM_API void winarm_set_refresh_hz(int target_fps)
{
    WinARMEvent evt = { .kind = EVT_REFRESH_HZ, .a = target_fps };
    enqueue_event(evt);
}

WINARM_API void winarm_send_key_qcode(int qcode, bool down)
{
    WinARMEvent evt = { .kind = EVT_KEY, .a = qcode, .flag = down };
    enqueue_event(evt);
}

WINARM_API void winarm_send_mouse_abs(int x, int y, int width, int height)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_ABS, .a = x, .b = y, .c = width, .d = height };
    enqueue_event(evt);
}

WINARM_API void winarm_send_mouse_rel(int dx, int dy)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_REL, .a = dx, .b = dy };
    enqueue_event(evt);
}

WINARM_API void winarm_send_mouse_btn(int button, bool down)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_BTN, .a = button, .flag = down };
    enqueue_event(evt);
}

WINARM_API void winarm_send_scroll(int vertical_delta)
{
    if (vertical_delta == 0) {
        return;
    }
    int btn = vertical_delta > 0 ? WINARM_BTN_WHEEL_UP : WINARM_BTN_WHEEL_DOWN;
    int steps = vertical_delta > 0 ? vertical_delta : -vertical_delta;
    if (steps > 8) {
        steps = 8;
    }
    for (int i = 0; i < steps; i++) {
        winarm_send_mouse_btn(btn, true);
        winarm_send_mouse_btn(btn, false);
    }
}

WINARM_API void winarm_request_powerdown(void)
{
    WinARMEvent evt = { .kind = EVT_POWERDOWN };
    enqueue_event(evt);
}

WINARM_API void winarm_request_reset(void)
{
    WinARMEvent evt = { .kind = EVT_RESET };
    enqueue_event(evt);
}

WINARM_API void winarm_request_quit(void)
{
    WinARMEvent evt = { .kind = EVT_QUIT };
    enqueue_event(evt);
}

WINARM_API void winarm_send_hmp_async(uint64_t request_id, const char *command)
{
    if (!command) {
        return;
    }
    WinARMEvent evt = {
        .kind = EVT_HMP,
        .req_id = request_id,
        .text = g_strdup(command),
    };
    enqueue_event(evt);
}

WINARM_API void winarm_audio_dispatch(const void *data,
                           size_t num_bytes,
                           int sample_rate,
                           int channels,
                           int bits_per_sample,
                           bool is_float,
                           bool is_signed)
{
    WinARMCallbacks cb;
    ensure_locks();
    qemu_mutex_lock(&g_cb_lock);
    cb = g_cb;
    qemu_mutex_unlock(&g_cb_lock);
    if (cb.on_audio_pcm) {
        cb.on_audio_pcm(cb.ctx, data, num_bytes, sample_rate, channels,
                        bits_per_sample, is_float, is_signed);
    }
}
