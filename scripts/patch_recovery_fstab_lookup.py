#!/usr/bin/env python3
"""Make recovery find the installed ROM's fstab when bootconfig is absent.

TWRP/OrangeFox's GetFstabPath() only asks fs_mgr_get_boot_config() for
fstab_suffix / hardware / hardware.platform.  That function reads the device
tree, ro.boot.* properties, bootconfig and androidboot.* cmdline, but recovery
on begonia has none of those (the kernel command line carries no
androidboot.hardware, and system.prop sets ro.hardware=mt6785 instead of
ro.boot.hardware).  GetFstabPath() therefore returns an empty string and
Process_Fstab logs "Unable to parse vendor fstab", leaving /data on the
recovery fallback fstab (FBE v2 + metadata + wrapped key on a ROM that uses
FBE v1).

This patch keeps the bootconfig lookup first, then falls back to ordinary
Android properties (including ro.hardware and lower-cased
ro.mediatek.platform) and finally scans /odm/etc, /vendor/etc, /system/etc and
/ for fstab.* files containing a /data entry.  It is applied to
bootable/recovery/twrp-functions.cpp before building.
"""

import sys
from pathlib import Path


OLD = r'''std::string GetFstabPath() {
	for (const char* prop : {"fstab_suffix", "hardware", "hardware.platform"}) {
		std::string suffix;

		if (!fs_mgr_get_boot_config(prop, &suffix)) continue;

		for (const char* prefix : {// late-boot/post-boot locations
			"/odm/etc/fstab.", "/vendor/etc/fstab.",
			// early boot locations
			"/system/etc/fstab.", "/first_stage_ramdisk/system/etc/fstab.",
			"/fstab.", "/first_stage_ramdisk/fstab."}) {
				std::string fstab_path = prefix + suffix;
				LOGINFO("%s: %s\n", __func__, fstab_path.c_str());
				if (access(fstab_path.c_str(), F_OK) == 0) return fstab_path;
		}
	}

	return "";
}
'''

NEW = r'''static bool FstabHasDataEntry(const std::string &path) {
	FILE *fp = fopen(path.c_str(), "rt");
	if (fp == nullptr) return false;
	char line[512];
	bool found = false;
	while (fgets(line, sizeof(line), fp) != nullptr) {
		char *save = nullptr;
		char *first = strtok_r(line, " \t\r\n", &save);
		if (first == nullptr || first[0] == '#') continue;
		char *second = strtok_r(nullptr, " \t\r\n", &save);
		if (strcmp(first, "/data") == 0 ||
		    (second != nullptr && strcmp(second, "/data") == 0)) {
			found = true;
			break;
		}
	}
	fclose(fp);
	return found;
}

static std::string FindFstabBySuffix(const std::string &suffix) {
	if (suffix.empty()) return "";
	for (const char* prefix : {// late-boot/post-boot locations
		"/odm/etc/fstab.", "/vendor/etc/fstab.",
		// early boot locations
		"/system/etc/fstab.", "/first_stage_ramdisk/system/etc/fstab.",
		"/fstab.", "/first_stage_ramdisk/fstab."}) {
			std::string fstab_path = prefix + suffix;
			LOGINFO("%s: %s\n", __func__, fstab_path.c_str());
			if (access(fstab_path.c_str(), F_OK) == 0) return fstab_path;
	}
	return "";
}

std::string GetFstabPath() {
	// Keep the AOSP lookup first: device tree, ro.boot.*, bootconfig and
	// androidboot.* in /proc/cmdline.
	for (const char* prop : {"fstab_suffix", "hardware", "hardware.platform"}) {
		std::string suffix;

		if (!fs_mgr_get_boot_config(prop, &suffix)) continue;

		std::string fstab_path = FindFstabBySuffix(suffix);
		if (!fstab_path.empty()) return fstab_path;
	}

	// Recovery on this device exposes ro.hardware=mt6785 /
	// ro.mediatek.platform=MT6785 rather than androidboot.hardware, so the
	// AOSP lookup above finds nothing.  Try the normal properties too.
	for (const char* prop : {"ro.boot.hardware", "ro.hardware",
			"ro.boot.hardware.platform", "ro.board.platform",
			"ro.product.board", "ro.boot.product.hardware.sku",
			"ro.mediatek.platform"}) {
		std::string suffix = android::base::GetProperty(prop, "");
		if (suffix.empty()) continue;
		std::transform(suffix.begin(), suffix.end(), suffix.begin(),
			[](unsigned char c) { return static_cast<char>(std::tolower(c)); });
		std::string fstab_path = FindFstabBySuffix(suffix);
		if (!fstab_path.empty()) {
			LOGINFO("%s: matched %s=%s\n", __func__, prop, suffix.c_str());
			return fstab_path;
		}
	}

	// Last resort: inspect the mounted ROM directories instead of assuming
	// any property exists.  Require a /data entry so unrelated fstab.* files
	// (for example fstab.gsi) are skipped.
	for (const char* dir : {"/odm/etc", "/vendor/etc", "/system/etc", "/"}) {
		DIR *d = opendir(dir);
		if (d == nullptr) continue;
		std::vector<std::string> names;
		struct dirent *de;
		while ((de = readdir(d)) != nullptr) {
			std::string name = de->d_name;
			if (name.rfind("fstab.", 0) == 0 && name != "fstab.gsi")
				names.push_back(name);
		}
		closedir(d);
		std::sort(names.begin(), names.end());
		for (const std::string &name : names) {
			std::string fstab_path = std::string(dir) + "/" + name;
			if (FstabHasDataEntry(fstab_path)) {
				LOGINFO("%s: scanned fallback %s\n", __func__, fstab_path.c_str());
				return fstab_path;
			}
		}
	}

	LOGINFO("%s: no matching fstab found\n", __func__);
	return "";
}
'''


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit("usage: patch_recovery_fstab_lookup.py <path/to/twrp-functions.cpp>")

    path = Path(sys.argv[1])
    if not path.is_file():
        raise SystemExit(f"{path}: not a file")
    src = path.read_text()

    if "FstabHasDataEntry" in src and "scanned fallback" in src:
        print(f"{path}: recovery fstab lookup patch already applied")
        return
    if OLD not in src:
        raise SystemExit(f"{path}: expected GetFstabPath() block not found")
    src = src.replace(OLD, NEW, 1)
    path.write_text(src)
    print(f"patched {path}: fallback fstab lookup by properties and directory scan")


if __name__ == "__main__":
    main()
