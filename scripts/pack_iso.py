#!/usr/bin/env python3
"""Create an ISO-9660 + Joliet + RockRidge image from a staging directory (pure Python via pycdlib)."""
import os
import pathlib
import sys
import pycdlib


def main() -> None:
    if len(sys.argv) != 3:
        sys.exit("Usage: pack_iso.py <staging_dir> <output.iso>")
    stage = pathlib.Path(sys.argv[1]).resolve()
    iso_path = pathlib.Path(sys.argv[2]).resolve()

    iso = pycdlib.PyCdlib()
    iso.new(interchange_level=4, joliet=3, rock_ridge="1.12", vol_ident="WINARM_GPU3D")

    created_dirs = {"/"}
    for p in sorted(stage.rglob("*")):
        rel = p.relative_to(stage).as_posix()
        iso_rel = "/" + rel
        if p.is_dir():
            if iso_rel not in created_dirs:
                iso.add_directory(iso_path=iso_rel, joliet_path=iso_rel, rr_name=p.name)
                created_dirs.add(iso_rel)
        else:
            iso.add_file(str(p), iso_path=iso_rel, joliet_path=iso_rel, rr_name=p.name)

    iso.write(str(iso_path))
    iso.close()
    print(f"Created ISO via pycdlib: {iso_path} ({os.path.getsize(iso_path)} bytes)")


if __name__ == "__main__":
    main()
