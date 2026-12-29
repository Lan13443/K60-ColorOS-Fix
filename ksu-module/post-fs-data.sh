#!/system/bin/sh
# K60 ColorOS 17 All-in-One v3.7 - Early post-fs-data systemless audio mount
# Ensures the 1-byte Dolby parallel-mixing fix (libeffectextimpl.so) mounts cleanly
# before audioserver starts on KernelSU-Next 3.x (even without a metamodule) as well
# as on Magisk / KSU+metamodule (no-op if already mounted). Zero /system_ext writes.
MODDIR="${0%/*}"
[ -f "$MODDIR/disable" ] && exit 0
[ -f "$MODDIR/remove" ] && exit 0
[ "$(getprop ro.board.platform 2>/dev/null)" = "taro" ] || exit 0

SRC="$MODDIR/system/system_ext/lib64/libeffectextimpl.so"
DST="/system_ext/lib64/libeffectextimpl.so"
ORIG_SHA="ad43f7b0ab19487c33da45ff3a1becefed3a1d888a91f92d47f6906c7516ef12"
PATCH_SHA="04e70faa5808a9b0d2ea7b8b99867e158fe9e68e98f2658cc79c67c3f740769c"

[ -f "$SRC" ] && [ -f "$DST" ] || exit 0

SRC_SHA=$(sha256sum "$SRC" 2>/dev/null | awk '{print $1}')
[ "$SRC_SHA" = "$PATCH_SHA" ] || exit 0

DST_SHA=$(sha256sum "$DST" 2>/dev/null | awk '{print $1}')
# Already mounted by Magisk / KSU metamodule
[ "$DST_SHA" = "$PATCH_SHA" ] && exit 0
# Only bind-mount over exact matching stock binary
[ "$DST_SHA" = "$ORIG_SHA" ] || exit 0

chown 0:0 "$SRC" 2>/dev/null
chmod 0644 "$SRC" 2>/dev/null
chcon u:object_r:system_lib_file:s0 "$SRC" 2>/dev/null

if mount --bind "$SRC" "$DST" 2>/dev/null; then
  mount -o remount,ro,bind "$DST" 2>/dev/null || true
  if [ -x /data/adb/ksu/bin/ksu_susfs ]; then
    /data/adb/ksu/bin/ksu_susfs add_sus_mount "$DST" >/dev/null 2>&1 || true
  fi
fi
exit 0
