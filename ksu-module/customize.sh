#!/system/bin/sh
# KernelSU / Magisk install script for K60 ColorOS Fix v3.5
SKIPUNZIP=0

ui_print "===================================================="
ui_print "  K60 ColorOS Fix (SM8475 / ColorOS 17) v3.5"
ui_print "===================================================="

PL=$(getprop ro.board.platform 2>/dev/null)
DEV=$(getprop ro.product.device 2>/dev/null)
if [ "$PL" != "taro" ]; then
  abort "! 设备平台不匹配 (platform=$PL, 仅限 Redmi K60 / SM8475 taro)，已安全中止刷入！"
fi
ui_print "- 设备校验通过: platform=$PL device=$DEV"

# Preserve existing user config.sh & adb_whitelist.pub on upgrade
OLD_MOD="/data/adb/modules/k60_coloros17_aio"
if [ -f "$OLD_MOD/config.sh" ]; then
  ui_print "- 保留已有 config.sh 用户配置"
  cp -f "$OLD_MOD/config.sh" "$MODPATH/config.sh"
fi
if [ -f "$OLD_MOD/adb_whitelist.pub" ]; then
  cp -f "$OLD_MOD/adb_whitelist.pub" "$MODPATH/adb_whitelist.pub"
elif [ -f "/data/adb/modules/k60_coloros_fix/adb_whitelist.pub" ]; then
  cp -f "/data/adb/modules/k60_coloros_fix/adb_whitelist.pub" "$MODPATH/adb_whitelist.pub"
fi

# Cleanly retire legacy split KSU modules so there are zero duplicate daemons/props
for legacy in k60_coloros_fix k60_panoramic_aod_fix; do
  if [ -d "/data/adb/modules/$legacy" ]; then
    ui_print "- 检测到旧分体模块 $legacy，标记停用（已整合进本单包）"
    touch "/data/adb/modules/$legacy/disable"
  fi
done

# Auto-install / upgrade bundled K60ColorOSFix v1.10 LSPosed APK (preserves existing LSPosed scopes)
APK_SRC="$MODPATH/assets/K60ColorOSFix.apk"
if [ -f "$APK_SRC" ] && [ "$(getprop sys.boot_completed)" = "1" ]; then
  CUR_VC=$(dumpsys package com.k60.colorosfix 2>/dev/null | grep -m1 'versionCode=' | sed 's/.*versionCode=\([0-9]*\).*/\1/')
  if [ -z "$CUR_VC" ] || [ "$CUR_VC" -lt 11 ] 2>/dev/null; then
    ui_print "- 安装/更新内嵌 LSPosed 模块 K60ColorOSFix v1.10 (vc=11)..."
    TMP_APK="/data/local/tmp/K60ColorOSFix_install.apk"
    cp -f "$APK_SRC" "$TMP_APK"
    chmod 0644 "$TMP_APK"
    if pm install -r "$TMP_APK" >/dev/null 2>&1; then
      ui_print "  [OK] K60ColorOSFix v1.10 安装完成（请确认在 LSPosed 中已勾选作用域：系统框架/系统界面/相机）"
    else
      ui_print "  [WARN] 自动安装失败，可手动安装模块内 assets/K60ColorOSFix.apk"
    fi
    rm -f "$TMP_APK"
  else
    ui_print "- K60ColorOSFix v1.10 (vc=$CUR_VC) 已为最新，保留现有 LSPosed 作用域不变"
  fi
fi

set_perm_recursive "$MODPATH" 0 0 0755 0644
set_perm "$MODPATH/service.sh" 0 0 0755
set_perm "$MODPATH/daemon.sh" 0 0 0755
set_perm "$MODPATH/action.sh" 0 0 0755
set_perm "$MODPATH/uninstall.sh" 0 0 0755

ui_print "- 安装完成！请在 LSPosed 中确认已安装并勾选 K60 ColorOS Fix v1.10（系统框架/系统界面/相机），重启后生效。"
