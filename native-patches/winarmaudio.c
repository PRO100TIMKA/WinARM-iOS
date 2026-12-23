/*
 * WinARM native iOS PCM audio backend for QEMU (feeds AVAudioEngine ring buffer).
 * SPDX-License-Identifier: GPL-2.0-or-later
 */

#include "qemu/osdep.h"
#include "qemu/host-utils.h"
#include "qemu/module.h"
#include "qemu/timer.h"
#include "audio.h"
#include "ui/winarm_bridge.h"

#define AUDIO_CAP "winarmaudio"
#include "audio_int.h"

typedef struct WinARMVoiceOut {
    HWVoiceOut hw;
    RateCtl rate;
} WinARMVoiceOut;

static size_t winarm_write(HWVoiceOut *hw, void *buf, size_t len)
{
    WinARMVoiceOut *wa = (WinARMVoiceOut *)hw;
    size_t consumed = audio_rate_get_bytes(&wa->rate, &hw->info, len);
    if (consumed > 0) {
        winarm_audio_dispatch(buf,
                              consumed,
                              hw->info.freq,
                              hw->info.nchannels,
                              hw->info.bits,
                              hw->info.is_float,
                              hw->info.is_signed);
    }
    return consumed;
}

static int winarm_init_out(HWVoiceOut *hw, struct audsettings *as, void *drv_opaque)
{
    WinARMVoiceOut *wa = (WinARMVoiceOut *)hw;
    (void)drv_opaque;
    audio_pcm_init_info(&hw->info, as);
    hw->samples = 2048;
    audio_rate_start(&wa->rate);
    return 0;
}

static void winarm_fini_out(HWVoiceOut *hw)
{
    (void)hw;
}

static void winarm_enable_out(HWVoiceOut *hw, bool enable)
{
    WinARMVoiceOut *wa = (WinARMVoiceOut *)hw;
    if (enable) {
        audio_rate_start(&wa->rate);
    }
}

static void *winarm_audio_init(Audiodev *dev, Error **errp)
{
    (void)dev;
    (void)errp;
    return &winarm_audio_init;
}

static void winarm_audio_fini(void *opaque)
{
    (void)opaque;
}

static struct audio_pcm_ops winarm_pcm_ops = {
    .init_out        = winarm_init_out,
    .fini_out        = winarm_fini_out,
    .write           = winarm_write,
    .buffer_get_free = audio_generic_buffer_get_free,
    .run_buffer_out  = audio_generic_run_buffer_out,
    .enable_out      = winarm_enable_out,
};

static struct audio_driver winarm_audio_driver = {
    .name           = "winarmaudio",
    .descr          = "WinARM iOS AVAudioEngine PCM backend",
    .init           = winarm_audio_init,
    .fini           = winarm_audio_fini,
    .pcm_ops        = &winarm_pcm_ops,
    .max_voices_out = INT_MAX,
    .max_voices_in  = 0,
    .voice_size_out = sizeof(WinARMVoiceOut),
    .voice_size_in  = 0,
};

static void register_audio_winarm(void)
{
    audio_driver_register(&winarm_audio_driver);
}
type_init(register_audio_winarm);

/* Referenced via -Wl,-u,_winarm_audio_force_link so Darwin ld pulls this
 * archive member out of libcommon.a and runs the type_init constructor. */
WINARM_API void winarm_audio_force_link(void);
WINARM_API void winarm_audio_force_link(void)
{
}
