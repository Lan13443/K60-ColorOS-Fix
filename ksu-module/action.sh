#!/system/bin/sh
MODDIR="${0%/*}"
CFG="$MODDIR/config.sh"
AOD_DOZE_LEVEL=1
LOCK_120HZ=1
TRANSITION_BOOST=1
APP_LAUNCH_BOOST=1
SM8475_CUSTOM_SCHED=1
REMOVE_SYS_THERMAL=1
AOD_LPM_SETTLE_STEPS=9
[ -f "$CFG" ] && . "$CFG" 2>/dev/null

if [ "$AOD_DOZE_LEVEL" = "1" ]; then
  NEW_LVL=2
  LABEL="低亮护眼(2)"
else
  NEW_LVL=1
  LABEL="明亮清晰(1)"
fi

if grep -q '^AOD_DOZE_LEVEL=' "$CFG" 2>/dev/null; then
  sed -i "s/^AOD_DOZE_LEVEL=.*/AOD_DOZE_LEVEL=$NEW_LVL/" "$CFG"
else
  echo "AOD_DOZE_LEVEL=$NEW_LVL" >> "$CFG"
fi
setprop persist.k60.aod.doze_level "$NEW_LVL" 2>/dev/null
echo "已切换全屏 AOD 亮度档位为: $LABEL（其余 SM8475 调度/去温控配置保持不变）"
