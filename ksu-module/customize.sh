#!/system/bin/sh
# KernelSU / Magisk install script for K60 ColorOS Fix v3.8
SKIPUNZIP=0

ui_print "===================================================="
ui_print "  K60 ColorOS Fix (SM8475 / ColorOS 17) v3.8"
ui_print "===================================================="

PL=$(getprop ro.board.platform 2>/dev/null)
DEV=$(getprop ro.product.device 2>/dev/null)
if [ "$PL" != "taro" ]; then
  abort "! 设备平台不匹配 (platform=$PL, 仅限 Redmi K60 / SM8475 taro)，已安全中止刷入！"
fi
ui_print "- 设备校验通过: platform=$PL device=$DEV"

# Preserve existing user config.sh & append newly added v3.8 defaults
OLD_MOD="/data/adb/modules/k60_coloros17_aio"
if [ -f "$OLD_MOD/config.sh" ]; then
  ui_print "- 保留已有 config.sh 用户配置并补齐 v3.8 新增项"
  cp -f "$OLD_MOD/config.sh" "$MODPATH/config.sh"
  grep -q '^PERF_PROFILE=' "$MODPATH/config.sh" 2>/dev/null || echo "PERF_PROFILE=auto" >> "$MODPATH/config.sh"
  grep -q '^CRISP_NOTIF_DUCK=' "$MODPATH/config.sh" 2>/dev/null || echo "CRISP_NOTIF_DUCK=0" >> "$MODPATH/config.sh"
  grep -q '^ASHLOOPER_MIN_TIMEOUT=' "$MODPATH/config.sh" 2>/dev/null || echo "ASHLOOPER_MIN_TIMEOUT=85" >> "$MODPATH/config.sh"
  grep -q '^KEEP_USB_ADB=' "$MODPATH/config.sh" 2>/dev/null || echo "KEEP_USB_ADB=0" >> "$MODPATH/config.sh"
fi
if [ -f "$OLD_MOD/adb_whitelist.pub" ]; then
  cp -f "$OLD_MOD/adb_whitelist.pub" "$MODPATH/adb_whitelist.pub"
elif [ -f "/data/adb/modules/k60_coloros_fix/adb_whitelist.pub" ]; then
  cp -f "/data/adb/modules/k60_coloros_fix/adb_whitelist.pub" "$MODPATH/adb_whitelist.pub"
fi

# On-device 1-byte systemless Dolby parallel-mixing patch (offset 0x330c: 0x14 -> 0x1f)
# Patches user's own /system_ext/lib64/libeffectextimpl.so inside $MODPATH with strict input+output SHA-256 verification.
# Zero OEM binary redistributed; zero writes to /system_ext.
EFF_ORIG="/system_ext/lib64/libeffectextimpl.so"
EFF_MOD="$MODPATH/system/system_ext/lib64/libeffectextimpl.so"
ORIG_SHA="ad43f7b0ab19487c33da45ff3a1becefed3a1d888a91f92d47f6906c7516ef12"
PATCH_SHA="04e70faa5808a9b0d2ea7b8b99867e158fe9e68e98f2658cc79c67c3f740769c"
if [ -f "$EFF_ORIG" ]; then
  CUR_SHA=$(sha256sum "$EFF_ORIG" 2>/dev/null | awk '{print $1}')
  if [ "$CUR_SHA" = "$ORIG_SHA" ]; then
    mkdir -p "$MODPATH/system/system_ext/lib64"
    cp -f "$EFF_ORIG" "$EFF_MOD"
    printf '\037' | dd of="$EFF_MOD" bs=1 seek=13068 count=1 conv=notrunc >/dev/null 2>&1
    NEW_SHA=$(sha256sum "$EFF_MOD" 2>/dev/null | awk '{print $1}')
    if [ "$NEW_SHA" = "$PATCH_SHA" ]; then
      ui_print "- [OK] 本机无痕生成 1 字节杜比并行混音补丁 (libeffectextimpl.so 校验通过)"
    else
      ui_print "- [SKIP] 补丁校验不匹配 ($NEW_SHA)，已自动回滚跳过"
      rm -f "$EFF_MOD"
      rmdir "$MODPATH/system/system_ext/lib64" "$MODPATH/system/system_ext" "$MODPATH/system" 2>/dev/null || true
    fi
  elif [ "$CUR_SHA" = "$PATCH_SHA" ]; then
    mkdir -p "$MODPATH/system/system_ext/lib64"
    cp -f "$EFF_ORIG" "$EFF_MOD"
    ui_print "- [OK] 检测到已挂载的杜比并行混音补丁，自动继承保留"
  else
    ui_print "- [SKIP] libeffectextimpl.so 版本与目标底包不同 ($CUR_SHA)，安全跳过"
  fi
fi

# Cleanly retire legacy split KSU modules so there are zero duplicate daemons/props
for legacy in k60_coloros_fix k60_panoramic_aod_fix; do
  if [ -d "/data/adb/modules/$legacy" ]; then
    ui_print "- 检测到旧分体模块 $legacy，标记停用（已整合进本单包）"
    touch "/data/adb/modules/$legacy/disable"
  fi
done

# Auto-install / upgrade bundled K60ColorOSFix v1.14 LSPosed APK (preserves existing LSPosed scopes)
APK_SRC="$MODPATH/assets/K60ColorOSFix.apk"
if [ -f "$APK_SRC" ] && [ "$(getprop sys.boot_completed)" = "1" ]; then
  CUR_VC=$(dumpsys package com.k60.colorosfix 2>/dev/null | grep -m1 'versionCode=' | sed 's/.*versionCode=\([0-9]*\).*/\1/')
  if [ -z "$CUR_VC" ] || [ "$CUR_VC" -lt 15 ] 2>/dev/null; then
    ui_print "- 安装/更新内嵌 LSPosed 模块 K60ColorOSFix v1.14 (vc=15)..."
    TMP_APK="/data/local/tmp/K60ColorOSFix_install.apk"
    cp -f "$APK_SRC" "$TMP_APK"
    chmod 0644 "$TMP_APK"
    if pm install -r "$TMP_APK" >/dev/null 2>&1; then
      ui_print "  [OK] K60ColorOSFix v1.14 安装完成（请确认在 LSPosed 中已勾选作用域：系统框架/系统界面/相机）"
    else
      ui_print "  [WARN] 自动安装失败，可手动安装 Release 提供的 K60ColorOSFix-LSPosed-v1.14.apk"
    fi
    rm -f "$TMP_APK"
  else
    ui_print "- K60ColorOSFix v1.14 (vc=$CUR_VC) 已为最新，保留现有 LSPosed 作用域不变"
  fi
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/post-fs-data.sh" 0 0 0755
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/daemon.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755
[ -f "$EFF_MOD" ] && chcon u:object_r:system_lib_file:s0 "$EFF_MOD" 2>/dev/null

ui_print "- 安装完成！请在 LSPosed 中确认已安装并勾选 K60 ColorOS Fix v1.14（系统框架/系统界面/相机），重启后生效。"
