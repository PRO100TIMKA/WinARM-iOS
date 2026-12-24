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

    # Wire AUDIODEV_DRIVER_WINARMAUDIO into both audio_create_pdos() and audio_get_pdo_in/out();
    # otherwise -audiodev driver=winarmaudio hits abort() in audio/audio_template.h:394!
    replace_once(
        qemu_dir / "audio/audio.c",
        "        CASE(WAV, wav, );\n\n    case AUDIODEV_DRIVER__MAX:",
        "        CASE(WAV, wav, );\n        CASE(WINARMAUDIO, winarmaudio, );\n\n    case AUDIODEV_DRIVER__MAX:",
    )

    replace_once(
        qemu_dir / "audio/audio_template.h",
        "    case AUDIODEV_DRIVER_WAV:\n        return dev->u.wav.TYPE;\n",
        "    case AUDIODEV_DRIVER_WAV:\n        return dev->u.wav.TYPE;\n    case AUDIODEV_DRIVER_WINARMAUDIO:\n        return dev->u.winarmaudio.TYPE;\n",
    )

    # Force Darwin ld to pull ui_winarm_bridge.c.o and audio_winarmaudio.c.o out of libcommon.a
    # into libqemu-aarch64-softmmu.dylib (otherwise dlsym("winarm_set_callbacks") fails and
    # winarmaudio's type_init constructor never runs).
    replace_once(
        qemu_dir / "meson.build",
        "    build_lib_args = {\n      'target_type': 'shared_library',\n      'install': true,\n      'dependencies': arch_deps,\n      'link_depends': [block_syms, qemu_syms],\n      'link_args': link_args,\n      'gnu_symbol_visibility': 'default'\n    }",
        "    winarm_export_args = [\n"
        "      '-Wl,-framework,IOSurface',\n"
        "      '-Wl,-framework,CoreFoundation',\n"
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
        "    ]\n"
        "    build_lib_args = {\n"
        "      'target_type': 'shared_library',\n"
        "      'install': true,\n"
        "      'dependencies': arch_deps,\n"
        "      'link_depends': [block_syms, qemu_syms],\n"
        "      'link_args': link_args + winarm_export_args,\n"
        "      'gnu_symbol_visibility': 'default'\n"
        "    }",
    )

    # Also ensure ui/winarm_bridge.c and audio/winarmaudio.c are passed as direct link inputs
    # in build_target('qemu-' + target, ...) by compiling them via meson's -Wl,-force_load? No:
    # verify winarm_export_args appears directly in build.ninja link_args.

    # Export all WinARM bridge + audio symbols via system/qemu.symbols
    # (system/meson.build feeds it through sed into -Wl,-exported_symbols_list,system/qemu-ld64.symbols;
    # the sed pattern only matches explicit identifiers, NOT globs like winarm_*).
    winarm_symbols = [
        "winarm_set_callbacks",
        "winarm_bridge_version",
        "winarm_init_gl_display",
        "winarm_attach_console",
        "winarm_detach_console",
        "winarm_gl_frame_done",
        "winarm_gl_set_paused",
        "winarm_set_refresh_hz",
        "winarm_send_key_qcode",
        "winarm_send_mouse_abs",
        "winarm_send_mouse_rel",
        "winarm_send_mouse_btn",
        "winarm_send_scroll",
        "winarm_request_powerdown",
        "winarm_request_reset",
        "winarm_request_quit",
        "winarm_send_hmp_async",
        "winarm_audio_dispatch",
        "winarm_audio_force_link",
    ]
    syms = qemu_dir / "system/qemu.symbols"
    if not syms.exists():
        raise RuntimeError(f"[patch] Expected QEMU symbol list not found: {syms}")
    txt = syms.read_text(encoding="utf-8")
    missing = [s for s in winarm_symbols if f"  {s};" not in txt]
    if missing:
        insertion = "".join(f"  {s};\n" for s in missing)
        if "};" not in txt:
            raise RuntimeError(f"[patch] Closing '}};' not found in {syms}")
        syms.write_text(txt.replace("};", f"{insertion}}};", 1), encoding="utf-8")
        print(f"[patch] Exported {len(missing)} winarm symbols in {syms}")
    else:
        print(f"[patch] All winarm symbols already exported in {syms}")

    print("[patch] WinARM 2D+3D bridge successfully integrated into QEMU.")


if __name__ == "__main__":
    main()
