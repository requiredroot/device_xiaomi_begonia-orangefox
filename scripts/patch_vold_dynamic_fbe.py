#!/usr/bin/env python3
"""Patch OrangeFox vold for runtime FBE v1/v2 decryption on Android 16.

Ported from the working begonia OrangeFox 12.1 build to the Android 16
(fox_16.0) system/vold layout:

* Prefer the installed ROM's fstab that TWRP copies to /etc/additional.fstab,
  so the ROM's FBE policy version, metadata flags and wrapped-key options are
  used instead of the recovery fallback fstab.
* Read the policy actually present on /data/misc and override the fstab
  version when a ROM update changed the layout without reformatting /data.
  A v1 policy is normalized to vold's version 1 and never uses v2-only
  wrapped keys or IV_INO_LBLK_32.
* Create /data/misc and /data/misc/vold before fscrypt_init_user0() prepares
  user_keys, since recovery reaches vold without Android init creating them.
"""

import sys
from pathlib import Path


def patch_parent_dirs(src: str, path: Path) -> str:
    marker = 'prepare_dir("/data/misc/vold"'
    if marker in src:
        print("FBE parent-directory patch already applied")
        return src

    needle = ("    if (IsFbeEnabled()) {\n"
              "        if (!prepare_dir(user_key_dir, 0700, AID_ROOT, AID_ROOT)) return false;")
    insert = (
        "    if (IsFbeEnabled()) {\n"
        "        // Recovery mounts /data before vold starts, so Android's init has not\n"
        "        // created /data/misc/vold yet.  PrepareDir only creates the final path\n"
        "        // component; create the parents first, otherwise user_keys cannot be\n"
        "        // created and FBE DE decryption never completes.\n"
        "        if (!prepare_dir(\"/data/misc\", 01771, AID_SYSTEM, AID_MISC)) return false;\n"
        "        if (!prepare_dir(\"/data/misc/vold\", 0700, AID_ROOT, AID_ROOT)) return false;\n"
        "        if (!prepare_dir(user_key_dir, 0700, AID_ROOT, AID_ROOT)) return false;"
    )
    if needle not in src:
        raise SystemExit(f"expected fscrypt_init_user0 snippet not found in {path}")
    src = src.replace(needle, insert, 1)
    print("patched FBE parent directories")
    return src


def patch_includes(src: str, path: Path) -> str:
    if '#include "fscrypt_policy.h"' not in src:
        needle = '#include "FsCrypt.h"'
        if needle not in src:
            raise SystemExit(f"expected FsCrypt.h include in {path}")
        src = src.replace(needle, needle + '\n#include "fscrypt_policy.h"', 1)
        print("added fscrypt_policy.h include")

    if "#include <cstring>" not in src:
        anchor = '#include "fscrypt_policy.h"'
        if anchor not in src:
            anchor = '#include "FsCrypt.h"'
        src = src.replace(anchor, anchor + "\n#include <cstring>", 1)
        print("added cstring include")
    return src


def patch_fstab_selection(src: str, path: Path) -> str:
    old_fstab = '''    if (fstab_default.empty()) {
        if (!ReadDefaultFstab(&fstab_default)) {
            PLOG(ERROR) << "Failed to open default fstab";
            return false;
        }
    }
    auto entry = GetEntryForMountPoint(&fstab_default, DATA_MNT_POINT);'''
    new_fstab = '''    if (fstab_default.empty() && !ReadDefaultFstab(&fstab_default)) {
        // Keep going: the additional fstab may still be usable.
        PLOG(ERROR) << "Failed to open default fstab";
    }
    android::fs_mgr::Fstab rom_fstab;
    android::fs_mgr::Fstab* fstab = &fstab_default;
    if (access("/etc/additional.fstab", R_OK) == 0 &&
        ReadFstabFromFile("/etc/additional.fstab", &rom_fstab)) {
        fstab = &rom_fstab;
        LOG(INFO) << "FBE: using installed ROM fstab /etc/additional.fstab";
    }
    if (fstab->empty()) {
        LOG(ERROR) << "No fstab entries available for " << DATA_MNT_POINT;
        return false;
    }
    auto entry = GetEntryForMountPoint(fstab, DATA_MNT_POINT);'''
    if "FBE: using installed ROM fstab" not in src:
        if old_fstab not in src:
            raise SystemExit(f"expected init_data_file_encryption_options fstab block in {path}")
        src = src.replace(old_fstab, new_fstab, 1)
        print("patched fstab selection")
    return src


def patch_policy_detection(src: str, path: Path) -> str:
    old_parse = '''    if (!ParseOptions(entry->encryption_options, &s_data_options)) {
        LOG(ERROR) << "Unable to parse encryption options for " << DATA_MNT_POINT ": "
                   << entry->encryption_options;
        return false;
    }'''
    new_parse = old_parse + '''
    bool detected_v1 = false;
    bool detected = false;
    int installed_version = -1;
    fscrypt_policy installed_policy{};
    // Cache the normalized vold version (1 or 2), not the raw kernel policy
    // version.  FSCRYPT_POLICY_V1 is 0 in the kernel UAPI, while
    // EncryptionOptions::version uses 1 for v1.  Passing 0 to installKey()
    // makes it reject the key with "Invalid encryption policy version: 0".
    static int cached_policy_version = -1;
    if (cached_policy_version == 1 || cached_policy_version == 2) {
        installed_version = cached_policy_version;
        detected = true;
    } else if (fscrypt_policy_get_struct("/data/misc", &installed_policy)) {
        if (installed_policy.version == FSCRYPT_POLICY_V1) {
            installed_version = 1;
        } else if (installed_policy.version == FSCRYPT_POLICY_V2) {
            installed_version = 2;
        }
        detected = installed_version != -1;
    } else {
        DIR* dir = opendir("/data/misc");
        if (dir != nullptr) {
            struct dirent* de;
            while ((de = readdir(dir)) != nullptr) {
                if (de->d_name[0] == '.') continue;
                // Legacy v1 encrypted dirents contain a comma; v2 base64url
                // names do not.
                installed_version = std::strchr(de->d_name, ',') != nullptr ? 1 : 2;
                detected = true;
                break;
            }
            closedir(dir);
        }
    }
    if (detected) {
        if (s_data_options.version != installed_version) {
            LOG(INFO) << "FBE: installed /data policy is v"
                      << installed_version
                      << "; overriding fstab policy v"
                      << s_data_options.version;
        }
        s_data_options.version = installed_version;
        detected_v1 = installed_version == 1;
        cached_policy_version = installed_version;
    }
    if (detected_v1) {
        // Hardware-wrapped keys and IV_INO_LBLK_32 are v2-only features.
        s_data_options.use_hw_wrapped_key = false;
        s_data_options.flags &= ~FSCRYPT_POLICY_FLAG_IV_INO_LBLK_32;
    }'''
    if "FBE: installed /data policy is v" not in src:
        if old_parse not in src:
            raise SystemExit(f"expected ParseOptions block in {path}")
        src = src.replace(old_parse, new_parse, 1)
        print("patched installed-policy detection")
    return src


def patch_wrapped_key(src: str, path: Path) -> str:
    old_wrapped = '''    if (s_data_options.version == 1 || !retry) {
        s_data_options.use_hw_wrapped_key =
            GetEntryForMountPoint(&fstab_default, DATA_MNT_POINT)->fs_mgr_flags.wrapped_key;
    }'''
    new_wrapped = '''    if (s_data_options.version == 1 || !retry) {
        s_data_options.use_hw_wrapped_key = entry->fs_mgr_flags.wrapped_key;
    }
    if (detected_v1) {
        s_data_options.use_hw_wrapped_key = false;
    }'''
    if "s_data_options.use_hw_wrapped_key = entry->fs_mgr_flags.wrapped_key;" not in src:
        if old_wrapped not in src:
            raise SystemExit(f"expected wrapped-key block in {path}")
        src = src.replace(old_wrapped, new_wrapped, 1)
        print("patched wrapped-key selection")
    return src


def patch_wrapped_key_retry(src: str, path: Path) -> str:
    old_retry = '''        if (retry) {
            printf("Trying %s wrappedkey\\n", options.use_hw_wrapped_key ? "without" : "with");
            GetEntryForMountPoint(&fstab_default, DATA_MNT_POINT)->fs_mgr_flags.wrapped_key =
                options.use_hw_wrapped_key = !options.use_hw_wrapped_key;
            retry = false;
            goto install;
        }'''
    new_retry = '''        if (retry && s_data_options.version != 1) {
            printf("Trying %s wrappedkey\\n", s_data_options.use_hw_wrapped_key ? "without" : "with");
            GetEntryForMountPoint(&fstab_default, DATA_MNT_POINT)->fs_mgr_flags.wrapped_key =
                s_data_options.use_hw_wrapped_key = !s_data_options.use_hw_wrapped_key;
            retry = false;
            goto install;
        }'''
    if "if (retry && s_data_options.version != 1)" not in src:
        if old_retry not in src:
            raise SystemExit(f"expected wrapped-key retry block in {path}")
        src = src.replace(old_retry, new_retry, 1)
        print("patched v1/v2 wrapped-key retry")
    return src


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_vold_dynamic_fbe.py <path/to/FsCrypt.cpp>")

    path = Path(sys.argv[1])
    src = path.read_text()

    src = patch_includes(src, path)
    src = patch_parent_dirs(src, path)
    src = patch_fstab_selection(src, path)
    src = patch_policy_detection(src, path)
    src = patch_wrapped_key(src, path)
    src = patch_wrapped_key_retry(src, path)

    path.write_text(src)


if __name__ == "__main__":
    main()
