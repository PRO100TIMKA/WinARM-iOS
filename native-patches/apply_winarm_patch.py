#!/usr/bin/env python3
"""Deterministically wire WinARM's Display (2D + Metal/ANGLE 3D)/Input/Audio bridge into QEMU 10.0.12."""
import pathlib
import shutil
import sys


def replace_once(path: pathlib.Path, old: str, new: str) -> None:
    text = path.read_text(encoding="utf-8")
    if new in text:
        print(f"[patch] Already patched: {path}")
        return
    if old not in text:
        raise RuntimeError(f"[patch] Anchor not found in {path}:\n{old!r}")
    path.write_text(text.replace(old, new, 1), encoding="utf-8")
    print(f"[patch] Patched: {path}")


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("Usage: apply_winarm_patch.py <qemu_src_dir> <native_patches_dir>")
    qemu_dir = pathlib.Path(sys.argv[1]).resolve()
    patches_dir = pathlib.Path(sys.argv[2]).resolve()

    shutil.copy2(patches_dir / "winarm_bridge.h", qemu_dir / "include/ui/winarm_bridge.h")
    shutil.copy2(patches_dir / "winarm_bridge.c", qemu_dir / "ui/winarm_bridge.c")
    shutil.copy2(patches_dir / "winarmaudio.c", qemu_dir / "audio/winarmaudio.c")

    replace_once(
        qemu_dir / "ui/meson.build",
        "  'ui-qmp-cmds.c',\n  'util.c',\n))",
        "  'ui-qmp-cmds.c',\n  'util.c',\n  'winarm_bridge.c',\n))",
    )

    # Link egl-helpers.c / egl-context.c / shader.c / console-gl.c directly into system_ss
    # so winarm_bridge.c can call qemu_egl_init_dpy_cocoa / qemu_egl_* inside libqemu-aarch64-softmmu.dylib
    # without needing a separate ui-opengl.so loadable module on iOS.
    replace_once(
        qemu_dir / "ui/meson.build",
        "  ui_modules += {'opengl' : opengl_ss}",
        "  system_ss.add_all(opengl_ss)",
    )

    replace_once(
        qemu_dir / "audio/meson.build",
        "  'wavaudio.c',\n  'wavcapture.c',\n))",
        "  'wavaudio.c',\n  'wavcapture.c',\n  'winarmaudio.c',\n))",
    )

    replace_once(
        qemu_dir / "qapi/audio.json",
        "            'wav' ] }",
        "            'wav',\n            'winarmaudio' ] }",
    )

    replace_once(
        qemu_dir / "qapi/audio.json",
        "    'wav':       'AudiodevWavOptions' } }",
        "    'wav':         'AudiodevWavOptions',\n    'winarmaudio': 'AudiodevGenericOptions' } }",
    )

    # Force Darwin ld to pull ui_winarm_bridge.c.o and audio_winarmaudio.c.o out of libcommon.a
    # into libqemu-aarch64-softmmu.dylib (otherwise dlsym("winarm_set_callbacks") fails and
    # winarmaudio's type_init constructor never runs).
    replace_once(
        qemu_dir / "meson.build",
        "    build_lib_args = {\n      'target_type': 'shared_library',\n      'install': true,\n      'dependencies': arch_deps,\n      'link_depends': [block_syms, qemu_syms],\n      'link_args': link_args,\n      'gnu_symbol_visibility': 'default'\n    }",
        "    winarm_export_args = host_os == 'darwin' ? [\n"
        "      '-Wl,-u,_winarm_set_callbacks',\n"
        "      '-Wl,-u,_winarm_bridge_version',\n"
        "      '-Wl,-u,_winarm_init_gl_display',\n"
        "      '-Wl,-u,_winarm_attach_console',\n"
        "      '-Wl,-u,_winarm_detach_console',\n"
        "      '-Wl,-u,_winarm_gl_frame_done',\n"
        "      '-Wl,-u,_winarm_gl_set_paused',\n"
        "      '-Wl,-u,_winarm_set_refresh_hz',\n"
        "      '-Wl,-u,_winarm_send_key_qcode',\n"
        "      '-Wl,-u,_winarm_send_mouse_abs',\n"
        "      '-Wl,-u,_winarm_send_mouse_rel',\n"
        "      '-Wl,-u,_winarm_send_mouse_btn',\n"
        "      '-Wl,-u,_winarm_send_scroll',\n"
        "      '-Wl,-u,_winarm_request_powerdown',\n"
        "      '-Wl,-u,_winarm_request_reset',\n"
        "      '-Wl,-u,_winarm_request_quit',\n"
        "      '-Wl,-u,_winarm_send_hmp_async',\n"
        "      '-Wl,-u,_winarm_audio_dispatch',\n"
        "      '-Wl,-u,_winarm_audio_force_link',\n"
        "    ] : []\n"
        "    build_lib_args = {\n"
        "      'target_type': 'shared_library',\n"
        "      'install': true,\n"
        "      'dependencies': arch_deps,\n"
        "      'link_depends': [block_syms, qemu_syms],\n"
        "      'link_args': link_args + winarm_export_args,\n"
        "      'gnu_symbol_visibility': 'default'\n"
        "    }",
    )

    # Export all winarm_* symbols via utmapp/qemu's real ld64 export list (system/qemu.symbols -> system/qemu-ld64.symbols)
    sys_syms = qemu_dir / "system/qemu.symbols"
    if sys_syms.exists():
        stxt = sys_syms.read_text(encoding="utf-8")
        if "winarm_set_callbacks" not in stxt:
            add_block = '  winarm_set_callbacks;\n  winarm_bridge_version;\n  winarm_init_gl_display;\n  winarm_attach_console;\n  winarm_detach_console;\n  winarm_gl_frame_done;\n  winarm_gl_set_paused;\n  winarm_set_refresh_hz;\n  winarm_send_key_qcode;\n  winarm_send_mouse_abs;\n  winarm_send_mouse_rel;\n  winarm_send_mouse_btn;\n  winarm_send_scroll;\n  winarm_request_powerdown;\n  winarm_request_reset;\n  winarm_request_quit;\n  winarm_send_hmp_async;\n  winarm_audio_dispatch;\n  winarm_audio_force_link;\n'
            sys_syms.write_text(stxt.replace("};", add_block + "};", 1), encoding="utf-8")
            print(f"[patch] Exported 19 winarm_* symbols in {sys_syms}")
    else:
        raise RuntimeError(f"[patch] Missing {sys_syms} — cannot export winarm_* symbols!")

    # Ensure shared library exports all winarm_* symbols even when link maps apply.
    syms = qemu_dir / "qemu-system.syms"
    if syms.exists():
        txt = syms.read_text(encoding="utf-8")
        if "winarm_*" not in txt:
            syms.write_text(txt.replace("};", "  winarm_*;\n};", 1), encoding="utf-8")
            print(f"[patch] Exported winarm_* in {syms}")

    print("[patch] WinARM 2D+3D bridge successfully integrated into QEMU.")


if __name__ == "__main__":
    main()
