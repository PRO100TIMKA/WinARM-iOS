/*
 * WinARM in-process Display/Input/HMP bridge for QEMU 10.0+ on iOS.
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
#include "system/runstate.h"
#include "ui/console.h"
#include "ui/input.h"
#include "ui/surface.h"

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

static void enqueue_event(WinARMEvent evt)
{
    ensure_locks();
    qemu_mutex_lock(&g_evt_lock);
    size_t next = (g_q_tail + 1) % WINARM_EVENT_CAP;
    if (next == g_q_head) {
        /* Drop oldest event to keep input responsive under saturation. */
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

static void convert_surface_to_bgra(DisplaySurface *s, int x, int y, int w, int h,
                                    const uint8_t **out_ptr, int *out_stride)
{
    pixman_format_code_t fmt = surface_format(s);
    int full_w = surface_width(s);
    int full_h = surface_height(s);
    int src_stride = surface_stride(s);
    const uint8_t *src = surface_data(s);

    if (fmt == PIXMAN_a8r8g8b8 || fmt == PIXMAN_x8r8g8b8) {
        /* Little-endian memory layout is B, G, R, A/X -> native MTLPixelFormatBGRA8Unorm. */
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
    if (!cursor || !cursor->data || cursor->width <= 0 || cursor->height <= 0) {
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

static const DisplayChangeListenerOps winarm_dcl_ops = {
    .dpy_name          = "winarm-metal",
    .dpy_refresh       = winarm_dpy_refresh,
    .dpy_gfx_update    = winarm_dpy_gfx_update,
    .dpy_gfx_switch    = winarm_dpy_gfx_switch,
    .dpy_mouse_set     = winarm_dpy_mouse_set,
    .dpy_cursor_define = winarm_dpy_cursor_define,
};

/* Public C ABI */

int winarm_bridge_version(void)
{
    return 1;
}

void winarm_set_callbacks(const WinARMCallbacks *cb)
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

int winarm_attach_console(int target_fps)
{
    ensure_locks();
    if (!g_drain_bh) {
        g_drain_bh = qemu_bh_new(winarm_drain_queue_bh, NULL);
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
    g_dcl.ops = &winarm_dcl_ops;
    g_dcl.con = con;
    g_dcl.update_interval = target_fps >= 90 ? 8 : 16;
    register_displaychangelistener(&g_dcl);
    g_dcl_registered = true;
    log_msg("winarm_attach_console: Metal DisplayChangeListener attached");
    return 0;
}

void winarm_detach_console(void)
{
    if (g_dcl_registered) {
        unregister_displaychangelistener(&g_dcl);
        g_dcl_registered = false;
    }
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

void winarm_set_refresh_hz(int target_fps)
{
    WinARMEvent evt = { .kind = EVT_REFRESH_HZ, .a = target_fps };
    enqueue_event(evt);
}

void winarm_send_key_qcode(int qcode, bool down)
{
    WinARMEvent evt = { .kind = EVT_KEY, .a = qcode, .flag = down };
    enqueue_event(evt);
}

void winarm_send_mouse_abs(int x, int y, int width, int height)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_ABS, .a = x, .b = y, .c = width, .d = height };
    enqueue_event(evt);
}

void winarm_send_mouse_rel(int dx, int dy)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_REL, .a = dx, .b = dy };
    enqueue_event(evt);
}

void winarm_send_mouse_btn(int button, bool down)
{
    WinARMEvent evt = { .kind = EVT_MOUSE_BTN, .a = button, .flag = down };
    enqueue_event(evt);
}

void winarm_send_scroll(int vertical_delta)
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

void winarm_request_powerdown(void)
{
    WinARMEvent evt = { .kind = EVT_POWERDOWN };
    enqueue_event(evt);
}

void winarm_request_reset(void)
{
    WinARMEvent evt = { .kind = EVT_RESET };
    enqueue_event(evt);
}

void winarm_request_quit(void)
{
    WinARMEvent evt = { .kind = EVT_QUIT };
    enqueue_event(evt);
}

void winarm_send_hmp_async(uint64_t request_id, const char *command)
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

void winarm_audio_dispatch(const void *data,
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
