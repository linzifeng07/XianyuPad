#!/usr/bin/env python3
import os
import plistlib
import shutil
import struct
import subprocess
import sys

LC_SEGMENT_64 = 0x19
LC_LOAD_DYLIB = 0xC
MH_MAGIC_64 = 0xFEEDFACF


def inject_dylib(macho_path: str, dylib_name: str) -> None:
    with open(macho_path, "rb") as f:
        data = bytearray(f.read())

    magic, cputype, cpusubtype, filetype, ncmds, sizeofcmds, flags, reserved = struct.unpack_from(
        "<IIIIIIII", data, 0
    )
    if magic != MH_MAGIC_64:
        raise RuntimeError(f"{macho_path} is not a thin 64-bit Mach-O (magic=0x{magic:x})")

    header_size = 32
    offset = header_size
    first_section_off = None

    for _ in range(ncmds):
        cmd, cmdsize = struct.unpack_from("<II", data, offset)
        if cmd == LC_LOAD_DYLIB:
            str_off = struct.unpack_from("<I", data, offset + 8)[0]
            existing = data[offset + str_off : offset + cmdsize].split(b"\x00", 1)[0].decode("utf-8", "ignore")
            if existing == dylib_name:
                print(f"[patch_ipa] {dylib_name} already injected in {os.path.basename(macho_path)}")
                return
        elif cmd == LC_SEGMENT_64:
            segname = data[offset + 8 : offset + 24].split(b"\x00", 1)[0].decode("utf-8", "ignore")
            nsects = struct.unpack_from("<I", data, offset + 64)[0]
            if segname == "__TEXT" and nsects > 0:
                sect0_off = struct.unpack_from("<I", data, offset + 72 + 48)[0]
                if sect0_off > 0:
                    first_section_off = sect0_off
        offset += cmdsize

    if first_section_off is None:
        raise RuntimeError("Could not locate __TEXT first section offset")

    str_bytes = dylib_name.encode("utf-8") + b"\x00"
    raw_len = 24 + len(str_bytes)
    cmdsize = (raw_len + 7) & ~7
    pad_len = cmdsize - raw_len

    cmds_end = header_size + sizeofcmds
    if cmds_end + cmdsize > first_section_off:
        raise RuntimeError(
            f"Insufficient header padding: need {cmdsize} bytes, have {first_section_off - cmds_end}"
        )

    if any(b != 0 for b in data[cmds_end : cmds_end + cmdsize]):
        raise RuntimeError("Header padding region is not zeroed; aborting injection")

    lc = struct.pack("<IIIIII", LC_LOAD_DYLIB, cmdsize, 24, 2, 0x00010000, 0x00010000) + str_bytes + (b"\x00" * pad_len)
    data[cmds_end : cmds_end + cmdsize] = lc

    struct.pack_into("<II", data, 16, ncmds + 1, sizeofcmds + cmdsize)

    with open(macho_path, "wb") as f:
        f.write(data)
    print(f"[patch_ipa] Injected {dylib_name} into {os.path.basename(macho_path)} (free padding left: {first_section_off - (cmds_end + cmdsize)} bytes)")


def patch_info_plist(plist_path: str) -> None:
    with open(plist_path, "rb") as f:
        plist = plistlib.load(f)

    plist["UIDeviceFamily"] = [1, 2]
    plist["UIRequiresFullScreen"] = False
    plist.pop("UIRequiresFullScreen~ipad", None)
    # Keep stock compatibility flag for iOS 26 SDK UIKit tab/chrome expectations.
    plist["UIDesignRequiresCompatibility"] = True
    plist["UISupportedInterfaceOrientations~ipad"] = [
        "UIInterfaceOrientationPortrait",
        "UIInterfaceOrientationPortraitUpsideDown",
        "UIInterfaceOrientationLandscapeLeft",
        "UIInterfaceOrientationLandscapeRight",
    ]
    plist.pop("UISupportedDevices", None)

    with open(plist_path, "wb") as f:
        plistlib.dump(plist, f, fmt=plistlib.FMT_BINARY)
    print("[patch_ipa] Updated Info.plist for iPadOS Stage Manager free resizing")


def clean_stale_metadata(app_dir: str) -> None:
    removed = 0
    for root, dirs, _ in os.walk(app_dir, topdown=True):
        for d in list(dirs):
            if d in ("SC_Info", "_CodeSignature"):
                full = os.path.join(root, d)
                shutil.rmtree(full)
                dirs.remove(d)
                removed += 1
    print(f"[patch_ipa] Removed {removed} stale SC_Info/_CodeSignature directories")


def adhoc_sign(path: str) -> None:
    subprocess.run(["codesign", "-f", "-s", "-", path], check=True)


def sign_bundle(app_dir: str) -> None:
    fw_dir = os.path.join(app_dir, "Frameworks")
    if os.path.isdir(fw_dir):
        for entry in sorted(os.listdir(fw_dir)):
            p = os.path.join(fw_dir, entry)
            if entry.endswith(".dylib") or entry.endswith(".framework"):
                adhoc_sign(p)

    plugins_dir = os.path.join(app_dir, "PlugIns")
    if os.path.isdir(plugins_dir):
        for entry in sorted(os.listdir(plugins_dir)):
            p = os.path.join(plugins_dir, entry)
            if entry.endswith(".appex"):
                adhoc_sign(p)

    adhoc_sign(app_dir)
    print("[patch_ipa] Ad-hoc signed frameworks, plugins, and Runner.app")


def main() -> None:
    if len(sys.argv) != 3:
        print(f"Usage: {sys.argv[0]} <Payload/Runner.app> <path/to/libXianyuPad.dylib>")
        sys.exit(1)

    app_dir = os.path.abspath(sys.argv[1])
    dylib_src = os.path.abspath(sys.argv[2])
    runner_bin = os.path.join(app_dir, "Runner")
    plist_path = os.path.join(app_dir, "Info.plist")
    frameworks_dir = os.path.join(app_dir, "Frameworks")
    dylib_dst = os.path.join(frameworks_dir, "libXianyuPad.dylib")

    clean_stale_metadata(app_dir)

    # Remove existing code signature from Runner and extensions before modifying Mach-O
    subprocess.run(["codesign", "--remove-signature", runner_bin], check=False)
    for root, dirs, files in os.walk(app_dir):
        for fn in files:
            fp = os.path.join(root, fn)
            if fp.endswith(".dylib") or (os.path.basename(root).endswith(".framework") and fn == os.path.basename(root)[:-10]) or (os.path.basename(root).endswith(".appex") and fn == os.path.basename(root)[:-6]):
                subprocess.run(["codesign", "--remove-signature", fp], check=False)

    os.makedirs(frameworks_dir, exist_ok=True)
    shutil.copy2(dylib_src, dylib_dst)
    os.chmod(dylib_dst, 0o755)

    inject_dylib(runner_bin, "@rpath/libXianyuPad.dylib")
    patch_info_plist(plist_path)
    sign_bundle(app_dir)


if __name__ == "__main__":
    main()
