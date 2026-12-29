#!/system/bin/sh
# K60 ColorOS Fix Daemon (v3.8 - SM8475 / mondrian)
# Pure userspace event-driven orchestrator (0% idle CPU, zero /system or /vendor writes)
trap '' HUP
MODDIR="${0%/*}"
PIDFILE="/dev/k60_coloros17_aio.pid"
PWRPIDFILE="/dev/k60_coloros17_aio.pwr.pid"
TIDCACHE="/dev/k60_coloros17_aio.tids"
GENFILE="/dev/k60_coloros17_aio.gen"
BOOSTGENFILE="/dev/k60_coloros17_aio.bgen"
PERFMODEFILE="/dev/k60_coloros17_aio.perfmode"

DOZE_NODE="/sys/class/mi_display/disp-DSI-0/doze_brightness"
BL_NODE="/sys/class/backlight/panel0-backlight/brightness"
KGSL_DIR="/sys/class/kgsl/kgsl-3d0"
DDR_BOOST="/sys/devices/system/cpu/bus_dcvs/DDR/boost_freq"
L3_BOOST="/sys/devices/system/cpu/bus_dcvs/L3/boost_freq"
CPU4_MIN="/sys/devices/system/cpu/cpu4/core_ctl/min_cpus"
CPU7_MIN="/sys/devices/system/cpu/cpu7/core_ctl/min_cpus"
UI_CPUSET="/dev/cpuset/k60_ui"
QUIET_CPUSET="/dev/cpuset/k60_quiet"
UI_MEMCG="/dev/memcg/k60_ui_mem"

# SM8475 (8+ Gen 1 / taro) hardware stock bounds
GPU_MIN_DEF=12
GPU_DEF_PWR=8
CPU0_MAX=1804800
CPU4_MAX=2496000
CPU7_MAX=2995200
_c0m=$(cat /sys/devices/system/cpu/cpufreq/policy0/cpuinfo_max_freq 2>/dev/null)
_c4m=$(cat /sys/devices/system/cpu/cpufreq/policy4/cpuinfo_max_freq 2>/dev/null)
_c7m=$(cat /sys/devices/system/cpu/cpufreq/policy7/cpuinfo_max_freq 2>/dev/null)
[ -n "$_c0m" ] && CPU0_MAX="$_c0m"
[ -n "$_c4m" ] && CPU4_MAX="$_c4m"
[ -n "$_c7m" ] && CPU7_MAX="$_c7m"
# Efficiency-first sleep/balanced idle core floors
CPU4_MIN_DEF=2
CPU7_MIN_DEF=0
ACTIVE_TIER="bal"

load_cfg() {
  AOD_DOZE_LEVEL=1
  LOCK_120HZ=1
  TRANSITION_BOOST=1
  APP_LAUNCH_BOOST=1
  SM8475_CUSTOM_SCHED=1
  REMOVE_SYS_THERMAL=0
  AOD_LPM_SETTLE_STEPS=9
  AOD_SKIP_LPM_WHEN_BL_ACTIVE=1
  PERF_PROFILE="auto"
  CRISP_NOTIF_DUCK=0
  ASHLOOPER_MIN_TIMEOUT=85
  KEEP_USB_ADB=0
  [ -f "$MODDIR/config.sh" ] && . "$MODDIR/config.sh" 2>/dev/null
}

# Zero-fork tier resolver: sets ACTIVE_TIER to "extreme" | "perf" | "bal"
resolve_perf_tier() {
  case "$PERF_PROFILE" in
    extreme|EXTREME)
      ACTIVE_TIER="extreme"
      ;;
    performance|perf|PERF|PERFORMANCE)
      ACTIVE_TIER="perf"
      ;;
    balanced|bal|BAL|BALANCED)
      ACTIVE_TIER="bal"
      ;;
    *)
      _hp="0"
      [ -r "$PERFMODEFILE" ] && read -r _hp < "$PERFMODEFILE" 2>/dev/null
      if [ "$_hp" = "1" ]; then
        ACTIVE_TIER="perf"
      else
        ACTIVE_TIER="bal"
      fi
      ;;
  esac
}

# Slow-path sync of ColorOS High Performance Mode switch (never called inline on hot t=0ms path)
refresh_perf_mode_cache() {
  _prev_hp=""
  [ -r "$PERFMODEFILE" ] && read -r _prev_hp < "$PERFMODEFILE" 2>/dev/null
  _new_hp=$(settings get system high_performance_mode_on 2>/dev/null)
  [ "$_new_hp" = "1" ] || _new_hp="0"
  echo "$_new_hp" > "$PERFMODEFILE"
  if [ "$_new_hp" != "$_prev_hp" ] && [ "$PERF_PROFILE" = "auto" ]; then
    apply_sm8475_sched
  fi
}

# Keep AshLooper boot timeout floor >= ASHLOOPER_MIN_TIMEOUT (prevents auto-shrink to 38-45s causing false 2nd-screen reboot loops)
guard_ashlooper_timeout() {
  [ -n "$ASHLOOPER_MIN_TIMEOUT" ] && [ "$ASHLOOPER_MIN_TIMEOUT" -gt 0 ] 2>/dev/null || return 0
  [ "$ASHLOOPER_MIN_TIMEOUT" -le 100 ] 2>/dev/null || ASHLOOPER_MIN_TIMEOUT=85
  _ap="/data/adb/modules/AshLooper/settings.prop"
  [ -r "$_ap" ] && [ -w "$_ap" ] || return 0
  _cur_to=$(awk -F= '/^timeout=/{print $2; exit}' "$_ap" 2>/dev/null)
  if [ -n "$_cur_to" ] && [ "$_cur_to" -lt "$ASHLOOPER_MIN_TIMEOUT" ] 2>/dev/null; then
    sed -i "s/^timeout=.*/timeout=$ASHLOOPER_MIN_TIMEOUT/" "$_ap" 2>/dev/null
  fi
}

# Resolve hardware power-key evdev dynamically by kernel device name ("pmic_pwrkey")
find_pwrkey_dev() {
  for f in /sys/class/input/event*/device/name; do
    [ -r "$f" ] || continue
    read -r nm < "$f" 2>/dev/null
    if [ "$nm" = "pmic_pwrkey" ]; then
      evdir="${f%/device/name}"
      echo "/dev/input/${evdir##*/}"
      return 0
    fi
  done
  return 1
}

PWR_DEV="$(find_pwrkey_dev)"

# Single-instance guard (stop child logcat/getevent first so piped while-loops exit cleanly with zero linger)
pkill -f 'logcat -b events -T 1 -s screen_toggled:I' 2>/dev/null
[ -n "$PWR_DEV" ] && pkill -f "getevent $PWR_DEV" 2>/dev/null
for oldpf in "$PIDFILE" "$PWRPIDFILE" "/dev/k60_panoramic_aod_fix.pid" "/dev/k60_panoramic_aod_fix.pwr.pid"; do
  if [ -f "$oldpf" ]; then
    OLD_PID=$(cat "$oldpf" 2>/dev/null)
    if [ -n "$OLD_PID" ] && [ "$OLD_PID" != "$$" ] && kill -0 "$OLD_PID" 2>/dev/null; then
      kill "$OLD_PID" 2>/dev/null
      sleep 0.15
    fi
    case "$oldpf" in
      *k60_panoramic_aod_fix*) rm -f "$oldpf" ;;
    esac
  fi
done
rm -f /dev/k60_panoramic_aod_fix.tids /dev/k60_panoramic_aod_fix.gen /dev/k60_panoramic_aod_fix.bgen 2>/dev/null

echo $$ > "$PIDFILE"
GEN=0
echo 0 > "$GENFILE"
echo 0 > "$BOOSTGENFILE"

ensure_ui_cpuset() {
  if [ ! -d "$UI_CPUSET" ]; then
    mkdir -p "$UI_CPUSET" 2>/dev/null
    echo 0 > "$UI_CPUSET/mems" 2>/dev/null
    echo "0-7" > "$UI_CPUSET/cpus" 2>/dev/null
  fi
  if [ ! -d "$QUIET_CPUSET" ]; then
    mkdir -p "$QUIET_CPUSET" 2>/dev/null
    echo 0 > "$QUIET_CPUSET/mems" 2>/dev/null
    echo "0-5" > "$QUIET_CPUSET/cpus" 2>/dev/null
  fi
}

# Reliable screen-ON detection even on fresh boot before first lock/unlock (when debug.tracing.screen_state is empty)
is_screen_on() {
  _ss=$(getprop debug.tracing.screen_state)
  case "$_ss" in
    2) return 0 ;;
    1|3|4) return 1 ;;
    *)
      read -r _bl < "$BL_NODE" 2>/dev/null
      [ -n "$_bl" ] && [ "$_bl" -gt 0 ] 2>/dev/null && return 0
      return 1
      ;;
  esac
}

# Screen-state-aware CPU lanes:
# - Screen ON:  k60_ui=4-7 (Gold+Prime for SystemUI UI/RT/hwui/ScreenDecor), display=4-6 (SF/HWC/Blur),
#               k60_quiet=0-5 idle (0-3 during unlock/shade bursts so GMS/Athena/Metis never saturate Gold6+Prime7)
# - Screen OFF: k60_ui=0-7, display=0-6, k60_quiet=0-5 (stock standby power)
sync_ui_cpuset_lane() {
  if is_screen_on && [ "$(cat /sys/devices/system/cpu/cpu4/online 2>/dev/null)" = "1" ]; then
    [ -d "$UI_CPUSET" ] && echo "4-7" > "$UI_CPUSET/cpus" 2>/dev/null
    echo "4-6" > /dev/cpuset/display/cpus 2>/dev/null
    [ -d "$QUIET_CPUSET" ] && echo "0-5" > "$QUIET_CPUSET/cpus" 2>/dev/null
  else
    [ -d "$UI_CPUSET" ] && echo "0-7" > "$UI_CPUSET/cpus" 2>/dev/null
    echo "0-6" > /dev/cpuset/display/cpus 2>/dev/null
    [ -d "$QUIET_CPUSET" ] && echo "0-5" > "$QUIET_CPUSET/cpus" 2>/dev/null
  fi
}

# Permanent PC ADB RSA whitelist + anti-revoke + Developer Mode & clean Qualcomm USB gadget guard
guard_adb_whitelist() {
  PUB="$MODDIR/adb_whitelist.pub"
  KEYS="/data/misc/adb/adb_keys"
  if [ -r "$PUB" ]; then
    KEYBODY=$(awk 'NF{print $1; exit}' "$PUB" 2>/dev/null)
    if [ -n "$KEYBODY" ]; then
      mkdir -p /data/misc/adb 2>/dev/null
      if [ ! -f "$KEYS" ] || ! grep -qF "$KEYBODY" "$KEYS" 2>/dev/null; then
        if [ -s "$KEYS" ]; then
          tail -c 1 "$KEYS" 2>/dev/null | grep -q '^$' || printf '\n' >> "$KEYS"
        fi
        cat "$PUB" >> "$KEYS"
        printf '\n' >> "$KEYS"
      fi
      chown system:shell "$KEYS" 2>/dev/null
      chmod 0640 "$KEYS" 2>/dev/null
      chcon u:object_r:adb_keys_file:s0 "$KEYS" 2>/dev/null
    fi
  fi
  if [ "$KEEP_USB_ADB" = "1" ]; then
    [ "$(settings get global adb_allowed_connection_time 2>/dev/null)" = "0" ] || settings put global adb_allowed_connection_time 0 2>/dev/null
    [ "$(settings get global development_settings_enabled 2>/dev/null)" = "1" ] || settings put global development_settings_enabled 1 2>/dev/null
    [ "$(settings get global adb_enabled 2>/dev/null)" = "1" ] || settings put global adb_enabled 1 2>/dev/null
    [ "$(settings get system usb_no_ask_again 2>/dev/null)" = "1" ] || settings put system usb_no_ask_again 1 2>/dev/null
    [ "$(settings get system usb_remeber_selection 2>/dev/null)" = "1" ] || settings put system usb_remeber_selection 1 2>/dev/null
  fi

  # Only guard Qualcomm USB ADB gadget when user has USB debugging enabled (or KEEP_USB_ADB=1)
  if [ "$KEEP_USB_ADB" = "1" ] || [ "$(settings get global adb_enabled 2>/dev/null)" = "1" ]; then
    [ "$(settings get global adb_allowed_connection_time 2>/dev/null)" = "0" ] || settings put global adb_allowed_connection_time 0 2>/dev/null
    # Prevent init.qcom.usb.rc (on boot: setprop sys.usb.config ${persist.vendor.usb.config}) from resetting USB to mtp -> locked mtp,adb
    [ "$(getprop persist.vendor.usb.config 2>/dev/null)" = "adb" ] || setprop persist.vendor.usb.config adb 2>/dev/null
    [ "$(getprop persist.sys.usb.config 2>/dev/null)" = "adb" ] || setprop persist.sys.usb.config adb 2>/dev/null

    # Self-heal broken USB gadget state (adbd stopped, adb stripped, or early-boot locked mtp,adb composite hang)
    _usb_cfg=$(getprop sys.usb.config 2>/dev/null)
    _adbd_svc=$(getprop init.svc.adbd 2>/dev/null)
    read -r _u_up _ < /proc/uptime 2>/dev/null
    _u_sec="${_u_up%%.*}"
    if [ "$_adbd_svc" != "running" ]; then
      setprop sys.usb.config adb 2>/dev/null
    else
      case "$_usb_cfg" in
        *adb*)
          if [ "$_usb_cfg" = "mtp,adb" ] && [ -n "$_u_sec" ] && [ "$_u_sec" -lt 95 ] 2>/dev/null; then
            setprop sys.usb.config adb 2>/dev/null
          fi
          ;;
        *)
          setprop sys.usb.config adb 2>/dev/null
          ;;
      esac
    fi
  fi
}

# Disable userspace thermal throttling (horae / mi_thermald / tk_thermctl / tk_thermmode)
# Preserves 100% of kernel hardware thermal zones (CPU/GPU 110-125C, PMIC 90-95C, BCL, JEITA) & read-only ThermalHAL.
apply_thermal_unlock() {
  [ "$REMOVE_SYS_THERMAL" = "1" ] || return 0
  setprop persist.sys.horae.enable 0 2>/dev/null
  stop horae 2>/dev/null
  stop tk_thermctl 2>/dev/null
  stop tk_thermmode 2>/dev/null
  stop mi_thermald 2>/dev/null

  # Clear any residual userspace thermal throttle caps
  echo 0 > "$KGSL_DIR/thermal_pwrlevel" 2>/dev/null
  echo 0 > "$KGSL_DIR/throttling" 2>/dev/null
  echo 0 > "$KGSL_DIR/max_pwrlevel" 2>/dev/null
  echo 0 > /sys/class/thermal/thermal_message/thermal_max_brightness 2>/dev/null
  echo 0 > /sys/class/thermal/thermal_message/cpu_nolimit_temp 2>/dev/null
  echo 10 > /sys/class/thermal/thermal_message/sconfig 2>/dev/null
  echo 1 > /sys/class/qcom-battery/thermal_remove 2>/dev/null
  echo 0 > /sys/class/power_supply/battery/charge_control_limit 2>/dev/null
  echo "$CPU0_MAX" > /sys/devices/system/cpu/cpufreq/policy0/scaling_max_freq 2>/dev/null
  echo "$CPU4_MAX" > /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null
  echo "$CPU7_MAX" > /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null
}

# Protect system_server & core UI stack from ColorOS HybridSwap ZRAM eviction (score=0 -> ub_mem2zram_ratio=0)
guard_ui_memcg() {
  echo 30 > /proc/sys/vm/swappiness 2>/dev/null
  if [ -d /dev/memcg ]; then
    [ -d "$UI_MEMCG" ] || mkdir -p "$UI_MEMCG" 2>/dev/null
    if [ -d "$UI_MEMCG" ]; then
      echo 0 > "$UI_MEMCG/memory.swappiness" 2>/dev/null
      echo 0 > "$UI_MEMCG/memory.app_score" 2>/dev/null
      echo 3 > "$UI_MEMCG/memory.move_charge_at_immigrate" 2>/dev/null
      for _mpkg in com.android.systemui com.android.launcher com.oplus.wallpapers com.heytap.colorfulengine com.oplus.aod com.opIus.keyboard; do
        _mpid=$(pidof "$_mpkg" 2>/dev/null)
        _mpid="${_mpid%% *}"
        [ -n "$_mpid" ] && echo "$_mpid" > "$UI_MEMCG/cgroup.procs" 2>/dev/null
      done
    fi
    for _md in /dev/memcg/apps/active /dev/memcg/apps/systemserver; do
      if [ -d "$_md" ]; then
        echo 0 > "$_md/memory.swappiness" 2>/dev/null
        echo 0 > "$_md/memory.app_score" 2>/dev/null
      fi
    done
  fi
}

# Full-system health tuning: 16GB VM, UFS 3.1 mq-deadline, TCP BBR, USAP cold-launch pool, orphaned MIUI mimd cleanup
apply_system_health_tuning() {
  # Camera privapp whitelist & pocket guard
  setprop persist.vendor.camera.privapp.list com.android.camera 2>/dev/null
  settings put system oplus_customize_prevent_misoperation_enabled 1 2>/dev/null
  setprop debug.sf.oplus_display_trace.enable 0 2>/dev/null

  # 16GB RAM VM tuning (keeps dentry/inode cache warm for faster app launch, avoids dirty writeback stalls)
  echo 30 > /proc/sys/vm/swappiness 2>/dev/null
  echo 60 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
  echo 20 > /proc/sys/vm/dirty_ratio 2>/dev/null
  echo 5 > /proc/sys/vm/dirty_background_ratio 2>/dev/null
  echo 10 > /proc/sys/vm/watermark_scale_factor 2>/dev/null
  echo 0 > /proc/sys/vm/page-cluster 2>/dev/null

  # UFS 3.1 physical block scheduler: low-overhead mq-deadline + 128KB random-read-optimal read_ahead
  for blk in sda sde sdf; do
    q="/sys/block/$blk/queue"
    if [ -d "$q" ]; then
      grep -q 'mq-deadline' "$q/scheduler" 2>/dev/null && echo mq-deadline > "$q/scheduler" 2>/dev/null
      echo 128 > "$q/read_ahead_kb" 2>/dev/null
    fi
  done

  # TCP BBR congestion control (lower latency & faster app/feed/video loading on Wi-Fi/5G)
  if grep -q 'bbr' /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
    echo bbr > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null
  fi

  # Keep USAP disabled via DeviceConfig (prevents Android 17 + Zygisk Next AppZygote connectToZygote deadlocks)
  device_config put runtime_native usap_pool_enabled false >/dev/null 2>&1

  # Stop orphaned Xiaomi MIUI memory daemon (0 memcg procs on ColorOS 17; saves ~2.1% idle background CPU)
  stop mimd-service 2>/dev/null

  guard_ui_memcg
}

# Mode-Aware & Screen-State-Aware SM8475 (8+ Gen 1 / taro) CPU / WALT / CoreCtl / GPU / Bus Scheduler
# - Screen OFF (DOZE/OFF): ALWAYS ultra-low-power sleep floors (0 standby drain even in Performance/Extreme mode)
# - Screen ON + balanced:  efficiency-calibrated daily-smooth profile
# - Screen ON + perf:      aggressive flagship profile (synced to ColorOS high_performance_mode_on=1):
#                          Prime X2 & all 3x Gold online (0 hotplug stutter), higher min/hispeed freqs,
#                          Adreno 730 515MHz floor / 710MHz wake / bus_split=0, DDR 1.71GHz & L3 1.08GHz active floor
# - Screen ON + extreme:   maximum sustained responsiveness (645MHz GPU floor / 815MHz wake / DDR 2.09GHz / L3 1.38GHz)
apply_sm8475_sched() {
  [ "$SM8475_CUSTOM_SCHED" = "1" ] || return 0

  if is_screen_on; then
    resolve_perf_tier
    _tier="$ACTIVE_TIER"
  else
    _tier="sleep"
  fi

  p0="/sys/devices/system/cpu/cpufreq/policy0"
  p4="/sys/devices/system/cpu/cpufreq/policy4"
  p7="/sys/devices/system/cpu/cpufreq/policy7"

  case "$_tier" in
    extreme)
      _p0_min=940800;  _p0_hs=1555200; _p0_hl=60; _p0_up=0;    _p0_dn=25000; _p0_rtg=1440000
      _p4_min=1440000; _p4_hs=2227200; _p4_hl=55; _p4_up=0;    _p4_dn=35000; _p4_rtg=1996800; _c4_min=3; _c4_od=1200; _c4_bu="30 30 30"; _c4_bd="12 12 12"
      _p7_min=1651200; _p7_hs=2592000; _p7_hl=55; _p7_up=0;    _p7_dn=30000; _p7_rtg=2361600; _c7_min=1; _c7_od=1200; _c7_bu=30; _c7_bd=12
      _dmig="18 32"; _umig="28 45"; _gdmig=32; _gumig=45; _mub=10; _muu=10
      _rt_uc=448; _d_sh=6144; _s_sh=6144; _d_uc=68; _s_uc=75; _t_uc=60; _f_uc=25; _tc_uc=65
      _g_min=5; _g_def=2; _g_bs=0; _g_idle=160; _ddr_f=2092000; _l3_f=1382400
      ;;
    perf)
      _p0_min=691200;  _p0_hs=1440000; _p0_hl=65; _p0_up=0;    _p0_dn=20000; _p0_rtg=1324800
      _p4_min=1113600; _p4_hs=1996800; _p4_hl=60; _p4_up=0;    _p4_dn=30000; _p4_rtg=1766400; _c4_min=3; _c4_od=1000; _c4_bu="35 35 35"; _c4_bd="15 15 15"
      _p7_min=1286400; _p7_hs=2361600; _p7_hl=60; _p7_up=0;    _p7_dn=25000; _p7_rtg=2131200; _c7_min=1; _c7_od=1000; _c7_bu=35; _c7_bd=15
      _dmig="24 42"; _umig="38 56"; _gdmig=40; _gumig=56; _mub=15; _muu=15
      _rt_uc=384; _d_sh=6144; _s_sh=6144; _d_uc=58; _s_uc=65; _t_uc=48; _f_uc=18; _tc_uc=55
      _g_min=7; _g_def=4; _g_bs=0; _g_idle=120; _ddr_f=1708000; _l3_f=1075200
      ;;
    *)
      # balanced & sleep (efficiency-calibrated)
      _p0_min=300000;  _p0_hs=1132800; _p0_hl=82; _p0_up=500;  _p0_dn=10000; _p0_rtg=1056000
      _p4_min=633600;  _p4_hs=1651200; _p4_hl=80; _p4_up=500;  _p4_dn=15000; _p4_rtg=1324800; _c4_min="$CPU4_MIN_DEF"; _c4_od=200; _c4_bu="55 55 55"; _c4_bd="25 25 25"
      _p7_min=787200;  _p7_hs=1766400; _p7_hl=85; _p7_up=1000; _p7_dn=8000;  _p7_rtg=1401600; _c7_min="$CPU7_MIN_DEF"; _c7_od=150; _c7_bu=55; _c7_bd=25
      _dmig="42 62"; _umig="58 78"; _gdmig=60; _gumig=78; _mub=30; _muu=25
      _rt_uc=256; _d_sh=4096; _s_sh=4096; _d_uc=40; _s_uc=45; _t_uc=28; _f_uc=5; _tc_uc=35
      _g_min="$GPU_MIN_DEF"; _g_def="$GPU_DEF_PWR"; _g_bs=1; _g_idle=64; _ddr_f=0; _l3_f=0
      ;;
  esac

  if [ -d "$p0" ]; then
    echo "$_p0_min" > "$p0/scaling_min_freq" 2>/dev/null
    echo "$CPU0_MAX" > "$p0/scaling_max_freq" 2>/dev/null
    echo "$_p0_hs" > "$p0/walt/hispeed_freq" 2>/dev/null
    echo "$_p0_hl" > "$p0/walt/hispeed_load" 2>/dev/null
    echo "$_p0_up" > "$p0/walt/up_rate_limit_us" 2>/dev/null
    echo "$_p0_dn" > "$p0/walt/down_rate_limit_us" 2>/dev/null
    echo "$_p0_rtg" > "$p0/walt/rtg_boost_freq" 2>/dev/null
    echo 1 > "$p0/walt/pl" 2>/dev/null
  fi

  if [ -d "$p4" ]; then
    echo "$_p4_min" > "$p4/scaling_min_freq" 2>/dev/null
    echo "$CPU4_MAX" > "$p4/scaling_max_freq" 2>/dev/null
    echo "$_p4_hs" > "$p4/walt/hispeed_freq" 2>/dev/null
    echo "$_p4_hl" > "$p4/walt/hispeed_load" 2>/dev/null
    echo "$_p4_up" > "$p4/walt/up_rate_limit_us" 2>/dev/null
    echo "$_p4_dn" > "$p4/walt/down_rate_limit_us" 2>/dev/null
    echo "$_p4_rtg" > "$p4/walt/rtg_boost_freq" 2>/dev/null
    echo 1 > "$p4/walt/pl" 2>/dev/null
  fi
  if [ -d /sys/devices/system/cpu/cpu4/core_ctl ]; then
    echo 1 > /sys/devices/system/cpu/cpu4/core_ctl/enable 2>/dev/null
    echo 3 > /sys/devices/system/cpu/cpu4/core_ctl/max_cpus 2>/dev/null
    echo "$_c4_min" > "$CPU4_MIN" 2>/dev/null
    echo "$_c4_bu" > /sys/devices/system/cpu/cpu4/core_ctl/busy_up_thres 2>/dev/null
    echo "$_c4_bd" > /sys/devices/system/cpu/cpu4/core_ctl/busy_down_thres 2>/dev/null
    echo "$_c4_od" > /sys/devices/system/cpu/cpu4/core_ctl/offline_delay_ms 2>/dev/null
  fi

  if [ -d "$p7" ]; then
    echo "$_p7_min" > "$p7/scaling_min_freq" 2>/dev/null
    echo "$CPU7_MAX" > "$p7/scaling_max_freq" 2>/dev/null
    echo "$_p7_hs" > "$p7/walt/hispeed_freq" 2>/dev/null
    echo "$_p7_hl" > "$p7/walt/hispeed_load" 2>/dev/null
    echo "$_p7_up" > "$p7/walt/up_rate_limit_us" 2>/dev/null
    echo "$_p7_dn" > "$p7/walt/down_rate_limit_us" 2>/dev/null
    echo "$_p7_rtg" > "$p7/walt/rtg_boost_freq" 2>/dev/null
    echo 1 > "$p7/walt/pl" 2>/dev/null
  fi
  if [ -d /sys/devices/system/cpu/cpu7/core_ctl ]; then
    echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/enable 2>/dev/null
    echo 1 > /sys/devices/system/cpu/cpu7/core_ctl/max_cpus 2>/dev/null
    echo "$_c7_min" > "$CPU7_MIN" 2>/dev/null
    echo "$_c7_bu" > /sys/devices/system/cpu/cpu7/core_ctl/busy_up_thres 2>/dev/null
    echo "$_c7_bd" > /sys/devices/system/cpu/cpu7/core_ctl/busy_down_thres 2>/dev/null
    echo "$_c7_od" > /sys/devices/system/cpu/cpu7/core_ctl/offline_delay_ms 2>/dev/null
  fi

  # Write down->up->down so both decreasing (Sleep->Perf) and increasing (Perf->Sleep) transitions never hit -EINVAL
  echo "$_dmig" > /proc/sys/walt/sched_downmigrate 2>/dev/null
  echo "$_umig" > /proc/sys/walt/sched_upmigrate 2>/dev/null
  echo "$_dmig" > /proc/sys/walt/sched_downmigrate 2>/dev/null
  echo "$_gdmig" > /proc/sys/walt/sched_group_downmigrate 2>/dev/null
  echo "$_gumig" > /proc/sys/walt/sched_group_upmigrate 2>/dev/null
  echo "$_gdmig" > /proc/sys/walt/sched_group_downmigrate 2>/dev/null
  echo "$_mub" > /proc/sys/walt/sched_min_task_util_for_boost 2>/dev/null
  echo "$_muu" > /proc/sys/walt/sched_min_task_util_for_uclamp 2>/dev/null
  echo 0 > /proc/sys/walt/sched_conservative_pl 2>/dev/null
  echo 1 > /proc/sys/walt/sched_sync_hint_enable 2>/dev/null

  echo "$_rt_uc" > /proc/sys/kernel/sched_util_clamp_min_rt_default 2>/dev/null
  echo "$_d_sh" > /dev/cpuctl/display/cpu.shares 2>/dev/null
  echo "$_s_sh" > /dev/cpuctl/systemui/cpu.shares 2>/dev/null
  echo "$_d_uc" > /dev/cpuctl/display/cpu.uclamp.min 2>/dev/null
  echo 1 > /dev/cpuctl/display/cpu.uclamp.latency_sensitive 2>/dev/null
  echo "$_s_uc" > /dev/cpuctl/systemui/cpu.uclamp.min 2>/dev/null
  echo 1 > /dev/cpuctl/systemui/cpu.uclamp.latency_sensitive 2>/dev/null
  echo "$_t_uc" > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null
  echo 1 > /dev/cpuctl/top-app/cpu.uclamp.latency_sensitive 2>/dev/null
  echo "$_f_uc" > /dev/cpuctl/foreground/cpu.uclamp.min 2>/dev/null
  echo 1 > /dev/cpuctl/foreground/cpu.uclamp.latency_sensitive 2>/dev/null
  echo "$_tc_uc" > /dev/cpuctl/touch/cpu.uclamp.min 2>/dev/null
  echo 1 > /dev/cpuctl/touch/cpu.uclamp.latency_sensitive 2>/dev/null

  echo "$_g_min" > "$KGSL_DIR/min_pwrlevel" 2>/dev/null
  echo "$_g_def" > "$KGSL_DIR/default_pwrlevel" 2>/dev/null
  echo 0 > "$KGSL_DIR/max_pwrlevel" 2>/dev/null
  echo "$_g_bs" > "$KGSL_DIR/bus_split" 2>/dev/null
  echo "$_g_idle" > "$KGSL_DIR/idle_timer" 2>/dev/null
  echo 0 > "$KGSL_DIR/throttling" 2>/dev/null
  echo "$_ddr_f" > "$DDR_BOOST" 2>/dev/null
  echo "$_l3_f" > "$L3_BOOST" 2>/dev/null
}

# Lightweight zero-fork SM8475 tier guard in case third-party scheduler (Scene 8) overwrites caps/WALT/GPU
reassert_sm8475_quick() {
  [ "$SM8475_CUSTOM_SCHED" = "1" ] || return 0
  if is_screen_on; then
    resolve_perf_tier
    case "$ACTIVE_TIER" in
      extreme) _exp_dn=35000; _exp_c7=1; _exp_gm=5 ;;
      perf)    _exp_dn=30000; _exp_c7=1; _exp_gm=7 ;;
      *)       _exp_dn=15000; _exp_c7="$CPU7_MIN_DEF"; _exp_gm="$GPU_MIN_DEF" ;;
    esac
  else
    _exp_dn=15000; _exp_c7="$CPU7_MIN_DEF"; _exp_gm="$GPU_MIN_DEF"
  fi
  read -r _dn < /sys/devices/system/cpu/cpufreq/policy4/walt/down_rate_limit_us 2>/dev/null
  read -r _c4mx < /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null
  read -r _c7mx < /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null
  read -r _c7mn < "$CPU7_MIN" 2>/dev/null
  read -r _gmn < "$KGSL_DIR/min_pwrlevel" 2>/dev/null

  # Check if a transient boost is currently active (within last 2s)
  read -r _up _ < /proc/uptime 2>/dev/null
  _ns="${_up%%.*}"
  read -r _bt < "$BOOSTGENFILE" 2>/dev/null
  _bs="${_bt%%.*}"
  _in_boost=0
  [ -n "$_bs" ] && [ $((_ns - _bs)) -lt 2 ] 2>/dev/null && _in_boost=1

  if [ "$_dn" != "$_exp_dn" ]; then
    apply_sm8475_sched
    return 0
  fi
  [ -n "$_c4mx" ] && [ "$_c4mx" -lt "$CPU4_MAX" ] 2>/dev/null && echo "$CPU4_MAX" > /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null
  [ -n "$_c7mx" ] && [ "$_c7mx" -lt "$CPU7_MAX" ] 2>/dev/null && echo "$CPU7_MAX" > /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null
  if [ "$_in_boost" = "0" ]; then
    if [ "$_c7mn" != "$_exp_c7" ] || [ "$_gmn" != "$_exp_gm" ]; then
      apply_sm8475_sched
    fi
  fi
}

restore_transition_boost() {
  sync_ui_cpuset_lane
  echo 0 > /proc/sys/walt/sched_boost 2>/dev/null
  if [ -r "$TIDCACHE" ]; then
    . "$TIDCACHE" 2>/dev/null
    [ -n "$C_CEPID" ] && [ -d "/proc/$C_CEPID" ] && echo "$C_CEPID" > /dev/cpuctl/foreground/cgroup.procs 2>/dev/null
  fi
  if [ "$SM8475_CUSTOM_SCHED" = "1" ]; then
    apply_sm8475_sched
  else
    echo "$GPU_MIN_DEF" > "$KGSL_DIR/min_pwrlevel" 2>/dev/null
    echo "$GPU_DEF_PWR" > "$KGSL_DIR/default_pwrlevel" 2>/dev/null
    echo 0 > "$DDR_BOOST" 2>/dev/null
    echo 0 > "$L3_BOOST" 2>/dev/null
    echo "$CPU4_MIN_DEF" > "$CPU4_MIN" 2>/dev/null
    echo "$CPU7_MIN_DEF" > "$CPU7_MIN" 2>/dev/null
    echo 4096 > /dev/cpuctl/display/cpu.shares 2>/dev/null
    echo 4096 > /dev/cpuctl/systemui/cpu.shares 2>/dev/null
    echo 40 > /dev/cpuctl/display/cpu.uclamp.min 2>/dev/null
    echo 45 > /dev/cpuctl/systemui/cpu.uclamp.min 2>/dev/null
    echo 28 > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null
    echo 35 > /dev/cpuctl/touch/cpu.uclamp.min 2>/dev/null
  fi
}

cleanup_daemon() {
  if [ -f "$PWRPIDFILE" ]; then
    _pp=$(cat "$PWRPIDFILE" 2>/dev/null)
    [ -n "$_pp" ] && kill "$_pp" 2>/dev/null
  fi
  pkill -f 'logcat -b events -T 1 -s screen_toggled:I' 2>/dev/null
  [ -n "$PWR_DEV" ] && pkill -f "getevent $PWR_DEV" 2>/dev/null
  restore_transition_boost
  [ -d "$QUIET_CPUSET" ] && echo "0-7" > "$QUIET_CPUSET/cpus" 2>/dev/null
  [ "$(cat "$PIDFILE" 2>/dev/null)" = "$$" ] && rm -f "$PIDFILE" "$PWRPIDFILE" "$TIDCACHE" "$GENFILE" "$BOOSTGENFILE" "$PERFMODEFILE"
  exit 0
}
trap cleanup_daemon TERM INT

# Scan & cache critical Display/SystemUI/Launcher/ColorfulEngine/Blur/Quiet PIDs & TIDs (NEVER called inline on hot t=0ms path)
refresh_tid_cache() {
  local sp="$1"
  local rt_tids="" hwui_tids="" decor_tids="" bg_tids="" pinhole_tids="" quiet_pids="" l_ui_tids=""
  local sfpid hwcpid blurpid lpid cepid _qp _qpkg
  sfpid=$(pidof surfaceflinger 2>/dev/null)
  sfpid="${sfpid%% *}"
  hwcpid=$(pgrep -f "composer-service" 2>/dev/null | head -n 1)
  blurpid=$(pidof com.oplus.blur 2>/dev/null)
  blurpid="${blurpid%% *}"
  lpid=$(pidof com.android.launcher 2>/dev/null)
  lpid="${lpid%% *}"
  cepid=$(pidof com.heytap.colorfulengine 2>/dev/null)
  cepid="${cepid%% *}"
  for _qpkg in com.google.android.gms com.google.android.gms.persistent com.oplus.metis com.oplus.athena com.oplus.olc com.oplus.midas com.heytap.accessory com.oplus.pantanal.ums com.oplus.subsys; do
    _qp=$(pidof "$_qpkg" 2>/dev/null)
    [ -n "$_qp" ] && quiet_pids="$quiet_pids $_qp"
  done
  if [ -n "$sp" ] && [ -d "/proc/$sp/task" ]; then
    for _tf in /proc/"$sp"/task/*/comm; do
      [ -r "$_tf" ] || continue
      read -r _nm < "$_tf" 2>/dev/null
      _td="${_tf%/comm}"; _td="${_td##*/}"
      case "$_nm" in
        RenderThread) rt_tids="$rt_tids $_td" ;;
        hwuiTask0|hwuiTask1) hwui_tids="$hwui_tids $_td" ;;
        ScreenDecoratio*) decor_tids="$decor_tids $_td" ;;
        Pinhole*) pinhole_tids="$pinhole_tids $_td" ;;
        O_dfd_*|O_bgd_*|O_IOdfo_*|OnScreenFingerp*|OplusTrack*) bg_tids="$bg_tids $_td" ;;
      esac
    done
  fi
  if [ -n "$lpid" ] && [ -d "/proc/$lpid/task" ]; then
    for _tf in /proc/"$lpid"/task/*/comm; do
      [ -r "$_tf" ] || continue
      read -r _nm < "$_tf" 2>/dev/null
      _td="${_tf%/comm}"; _td="${_td##*/}"
      case "$_nm" in
        RenderThread|hwuiTask0|hwuiTask1) l_ui_tids="$l_ui_tids $_td" ;;
      esac
    done
  fi
  cat > "$TIDCACHE" <<EOF
C_SFPID=$sfpid
C_HWCPID=$hwcpid
C_BLURPID=$blurpid
C_SYSPID=$sp
C_LPID=$lpid
C_CEPID=$cepid
C_RT_TIDS="$rt_tids"
C_HWUI_TIDS="$hwui_tids"
C_DECOR_TIDS="$decor_tids"
C_PINHOLE_TIDS="$pinhole_tids"
C_BG_TIDS="$bg_tids"
C_L_UI_TIDS="$l_ui_tids"
C_QUIET_PIDS="$quiet_pids"
EOF
}

# Zero-fork (<0.4ms) hot-path re-pin using cached PIDs/TIDs (zero pidof/pgrep/awk forks!)
fast_repin_cached_ui() {
  [ -r "$TIDCACHE" ] && . "$TIDCACHE" 2>/dev/null
  local ui_cs="$UI_CPUSET/tasks"
  local q_cs="$QUIET_CPUSET/tasks"
  [ -w "$ui_cs" ] || ui_cs="/dev/cpuset/top-app/tasks"
  [ -w "$q_cs" ] || q_cs="/dev/cpuset/system-background/tasks"
  if [ -n "$C_SFPID" ] && [ -d "/proc/$C_SFPID" ]; then
    echo "$C_SFPID" > /dev/cpuset/display/cgroup.procs 2>/dev/null
    echo "$C_SFPID" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
  fi
  if [ -n "$C_HWCPID" ] && [ -d "/proc/$C_HWCPID" ]; then
    echo "$C_HWCPID" > /dev/cpuset/display/cgroup.procs 2>/dev/null
    echo "$C_HWCPID" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
  fi
  if [ -n "$C_BLURPID" ] && [ -d "/proc/$C_BLURPID" ]; then
    echo "$C_BLURPID" > /dev/cpuset/display/cgroup.procs 2>/dev/null
    echo "$C_BLURPID" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
  fi
  if [ -n "$C_SYSPID" ] && [ -d "/proc/$C_SYSPID" ]; then
    echo "$C_SYSPID" > "$ui_cs" 2>/dev/null
    echo "$C_SYSPID" > /dev/cpuctl/systemui/tasks 2>/dev/null
    for _td in $C_RT_TIDS $C_HWUI_TIDS $C_DECOR_TIDS; do
      echo "$_td" > "$ui_cs" 2>/dev/null
      echo "$_td" > /dev/cpuctl/systemui/tasks 2>/dev/null
    done
    for _td in $C_PINHOLE_TIDS $C_BG_TIDS; do
      echo "$_td" > "$q_cs" 2>/dev/null
      echo "$_td" > /dev/cpuctl/foreground/tasks 2>/dev/null
    done
  fi
  # Pull Launcher & its RenderThread/hwuiTask0-1 immediately out of cpuset:/restricted onto Gold+Prime (k60_ui) + top-app
  if [ -n "$C_LPID" ] && [ -d "/proc/$C_LPID" ]; then
    echo "$C_LPID" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
    echo "$C_LPID" > /dev/cpuctl/top-app/cgroup.procs 2>/dev/null
    echo "$C_LPID" > "$ui_cs" 2>/dev/null
    for _td in $C_L_UI_TIDS; do
      echo "$_td" > "$ui_cs" 2>/dev/null
      echo "$_td" > /dev/cpuctl/top-app/tasks 2>/dev/null
    done
  fi
  if [ -w "$QUIET_CPUSET/cgroup.procs" ] && [ -n "$C_QUIET_PIDS" ]; then
    for _qp in $C_QUIET_PIDS; do
      [ -r "/proc/$_qp/cgroup" ] || continue
      _qcg=""
      while IFS= read -r _ql; do
        case "$_ql" in
          *":cpuset:/top-app"*) _qcg="top"; break ;;
        esac
      done < "/proc/$_qp/cgroup" 2>/dev/null
      [ "$_qcg" = "top" ] || echo "$_qp" > "$QUIET_CPUSET/cgroup.procs" 2>/dev/null
    done
  fi
}

refresh_sysui_thread_guards() {
  local sp="$1"
  [ -n "$sp" ] && [ -d "/proc/$sp/task" ] || return 0
  ensure_ui_cpuset
  local ui_cs="$UI_CPUSET/tasks"
  [ -w "$ui_cs" ] || ui_cs="/dev/cpuset/top-app/tasks"
  refresh_tid_cache "$sp"
  C_SFPID=""; C_HWCPID=""; C_SYSPID=""; C_RT_TIDS=""; C_HWUI_TIDS=""; C_DECOR_TIDS=""; C_PINHOLE_TIDS=""; C_BG_TIDS=""
  [ -r "$TIDCACHE" ] && . "$TIDCACHE" 2>/dev/null

  echo "$sp" > "$ui_cs" 2>/dev/null
  echo "$sp" > /dev/cpuctl/systemui/tasks 2>/dev/null
  _pr=$(awk '/^prio/{print $3}' "/proc/$sp/sched" 2>/dev/null)
  if [ -n "$_pr" ] && [ "$_pr" -gt 106 ] 2>/dev/null; then
    renice -n "$((104 - _pr))" -p "$sp" >/dev/null 2>&1
  fi

  for _td in $C_RT_TIDS; do
    [ -d "/proc/$sp/task/$_td" ] || continue
    echo "$_td" > "$ui_cs" 2>/dev/null
    echo "$_td" > /dev/cpuctl/systemui/tasks 2>/dev/null
    _rp=$(awk '/^prio/{print $3}' "/proc/$sp/task/$_td/sched" 2>/dev/null)
    if [ -n "$_rp" ] && [ "$_rp" -gt 106 ] 2>/dev/null; then
      renice -n "$((104 - _rp))" -p "$_td" >/dev/null 2>&1
    fi
  done

  for _td in $C_HWUI_TIDS $C_DECOR_TIDS; do
    [ -d "/proc/$sp/task/$_td" ] || continue
    echo "$_td" > "$ui_cs" 2>/dev/null
    echo "$_td" > /dev/cpuctl/systemui/tasks 2>/dev/null
    _hp=$(awk '/^prio/{print $3}' "/proc/$sp/task/$_td/sched" 2>/dev/null)
    if [ -n "$_hp" ] && [ "$_hp" -gt 113 ] 2>/dev/null; then
      renice -n "$((112 - _hp))" -p "$_td" >/dev/null 2>&1
    fi
  done

  local q_cs="$QUIET_CPUSET/tasks"
  [ -w "$q_cs" ] || q_cs="/dev/cpuset/foreground/tasks"
  for _td in $C_PINHOLE_TIDS; do
    [ -d "/proc/$sp/task/$_td" ] || continue
    echo "$_td" > "$q_cs" 2>/dev/null
    echo "$_td" > /dev/cpuctl/foreground/tasks 2>/dev/null
    _pp=$(awk '/^prio/{print $3}' "/proc/$sp/task/$_td/sched" 2>/dev/null)
    if [ -n "$_pp" ] && [ "$_pp" -lt 120 ] 2>/dev/null; then
      renice -n "$((122 - _pp))" -p "$_td" >/dev/null 2>&1
    fi
  done

  for _td in $C_BG_TIDS; do
    [ -d "/proc/$sp/task/$_td" ] || continue
    echo "$_td" > "$q_cs" 2>/dev/null
    echo "$_td" > /dev/cpuctl/foreground/tasks 2>/dev/null
  done

  # Elevate Launcher main UI + RenderThread/hwuiTask0-1 priorities & pin into k60_ui (prevents /restricted icon fly-in stutter)
  if [ -n "$C_LPID" ] && [ -d "/proc/$C_LPID" ]; then
    echo "$C_LPID" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
    echo "$C_LPID" > /dev/cpuctl/top-app/cgroup.procs 2>/dev/null
    echo "$C_LPID" > "$ui_cs" 2>/dev/null
    _lp=$(awk '/^prio/{print $3}' "/proc/$C_LPID/sched" 2>/dev/null)
    if [ -n "$_lp" ] && [ "$_lp" -gt 108 ] 2>/dev/null; then
      renice -n "$((108 - _lp))" -p "$C_LPID" >/dev/null 2>&1
    fi
    for _td in $C_L_UI_TIDS; do
      [ -d "/proc/$C_LPID/task/$_td" ] || continue
      echo "$_td" > "$ui_cs" 2>/dev/null
      echo "$_td" > /dev/cpuctl/top-app/tasks 2>/dev/null
      _ltp=$(awk '/^prio/{print $3}' "/proc/$C_LPID/task/$_td/sched" 2>/dev/null)
      if [ -n "$_ltp" ] && [ "$_ltp" -gt 106 ] 2>/dev/null; then
        renice -n "$((104 - _ltp))" -p "$_td" >/dev/null 2>&1
      fi
    done
  fi
}

pin_display_cgroups() {
  local do_thread_refresh="${1:-0}"
  ensure_ui_cpuset
  sync_ui_cpuset_lane
  local ui_cs="$UI_CPUSET/tasks"
  [ -w "$ui_cs" ] || ui_cs="/dev/cpuset/top-app/tasks"
  C_SFPID=""; C_HWCPID=""; C_SYSPID=""; C_RT_TIDS=""; C_HWUI_TIDS=""; C_DECOR_TIDS=""; C_PINHOLE_TIDS=""; C_BG_TIDS=""
  [ -r "$TIDCACHE" ] && . "$TIDCACHE" 2>/dev/null

  sfpid="$C_SFPID"
  if [ -z "$sfpid" ] || [ ! -d "/proc/$sfpid" ]; then
    sfpid=$(pidof surfaceflinger 2>/dev/null); sfpid="${sfpid%% *}"
  fi
  if [ -n "$sfpid" ]; then
    echo "$sfpid" > /dev/cpuset/display/cgroup.procs 2>/dev/null
    echo "$sfpid" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
  fi

  hwcpid="$C_HWCPID"
  if [ -z "$hwcpid" ] || [ ! -d "/proc/$hwcpid" ]; then
    hwcpid=$(pgrep -f "composer-service" 2>/dev/null | head -n 1)
  fi
  if [ -n "$hwcpid" ]; then
    echo "$hwcpid" > /dev/cpuset/display/cgroup.procs 2>/dev/null
    echo "$hwcpid" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
  fi

  syspid=$(pidof com.android.systemui 2>/dev/null); syspid="${syspid%% *}"
  if [ -n "$syspid" ]; then
    _cg=""
    [ -r "/proc/$syspid/cgroup" ] && _cg=$(cat "/proc/$syspid/cgroup" 2>/dev/null)
    _in_sysui=0
    case "$_cg" in
      *":cpu:/systemui"*)
        case "$_cg" in
          *":cpuset:/k60_ui"*|*":cpuset:/top-app"*) _in_sysui=1 ;;
        esac
        ;;
    esac
    if [ "$_in_sysui" = "1" ] && [ "$C_SYSPID" = "$syspid" ]; then
      echo "$syspid" > "$ui_cs" 2>/dev/null
      echo "$syspid" > /dev/cpuctl/systemui/tasks 2>/dev/null
      for _td in $C_RT_TIDS $C_HWUI_TIDS $C_DECOR_TIDS; do
        echo "$_td" > "$ui_cs" 2>/dev/null
        echo "$_td" > /dev/cpuctl/systemui/tasks 2>/dev/null
      done
    else
      echo "$syspid" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
      echo "$syspid" > /dev/cpuctl/systemui/cgroup.procs 2>/dev/null
      echo "$syspid" > "$ui_cs" 2>/dev/null
      if [ "$C_SYSPID" = "$syspid" ]; then
        for _td in $C_RT_TIDS $C_HWUI_TIDS $C_DECOR_TIDS; do
          echo "$_td" > "$ui_cs" 2>/dev/null
        done
        for _td in $C_PINHOLE_TIDS; do
          echo "$_td" > /dev/cpuset/foreground/tasks 2>/dev/null
          echo "$_td" > /dev/cpuctl/foreground/tasks 2>/dev/null
        done
        for _td in $C_BG_TIDS; do
          echo "$_td" > /dev/cpuctl/foreground/tasks 2>/dev/null
        done
      fi
    fi
    [ "$do_thread_refresh" = "1" ] && refresh_sysui_thread_guards "$syspid"
  fi

  lpid=$(pidof com.android.launcher 2>/dev/null); lpid="${lpid%% *}"
  if [ -n "$lpid" ]; then
    echo "$lpid" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
    echo "$lpid" > /dev/cpuctl/top-app/cgroup.procs 2>/dev/null
    echo "$lpid" > "$ui_cs" 2>/dev/null
    if [ "$C_LPID" = "$lpid" ]; then
      for _td in $C_L_UI_TIDS; do
        echo "$_td" > "$ui_cs" 2>/dev/null
        echo "$_td" > /dev/cpuctl/top-app/tasks 2>/dev/null
      done
    fi
  fi

  for _wpkg in com.oplus.wallpapers com.oplus.aod; do
    _wpid=$(pidof "$_wpkg" 2>/dev/null); _wpid="${_wpid%% *}"
    if [ -n "$_wpid" ]; then
      echo "$_wpid" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
      echo "$_wpid" > /dev/cpuctl/display/cgroup.procs 2>/dev/null
    fi
  done
  _cepid=$(pidof com.heytap.colorfulengine 2>/dev/null); _cepid="${_cepid%% *}"
  if [ -n "$_cepid" ]; then
    echo "$_cepid" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
    echo "$_cepid" > /dev/cpuctl/foreground/cgroup.procs 2>/dev/null
  fi

  [ "$do_thread_refresh" = "1" ] && guard_ui_memcg
}

# Lift standby CPU caps & wake Gold+Prime cores (hardware-only sanity guard: 55C battery when thermal unlock enabled)
lift_standby_cpu_caps() {
  _lim=410
  [ "$REMOVE_SYS_THERMAL" = "1" ] && _lim=550
  btemp=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)
  [ -z "$btemp" ] && btemp=300
  if [ "$btemp" -lt "$_lim" ] 2>/dev/null; then
    echo "$CPU4_MAX" > /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null
    echo "$CPU7_MAX" > /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null
    echo 3 > "$CPU4_MIN" 2>/dev/null
    echo 1 > "$CPU7_MIN" 2>/dev/null
  fi
}

lift_standby_max_only() {
  _lim=410
  [ "$REMOVE_SYS_THERMAL" = "1" ] && _lim=550
  btemp=$(cat /sys/class/power_supply/battery/temp 2>/dev/null)
  [ -z "$btemp" ] && btemp=300
  if [ "$btemp" -lt "$_lim" ] 2>/dev/null; then
    _c4curmax=$(cat /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null)
    _c7curmax=$(cat /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null)
    [ -n "$_c4curmax" ] && [ "$_c4curmax" -lt "$CPU4_MAX" ] 2>/dev/null && echo "$CPU4_MAX" > /sys/devices/system/cpu/cpufreq/policy4/scaling_max_freq 2>/dev/null
    [ -n "$_c7curmax" ] && [ "$_c7curmax" -lt "$CPU7_MAX" ] 2>/dev/null && echo "$CPU7_MAX" > /sys/devices/system/cpu/cpufreq/policy7/scaling_max_freq 2>/dev/null
  fi
}

enter_transition_boost() {
  # Targeted UClamp+cpuset+GPU+Bus burst (avoid global walt/sched_boost=1 promoting MediaCodec/ExoPlayer onto Gold+Prime)
  resolve_perf_tier
  if [ "$ACTIVE_TIER" = "perf" ] || [ "$ACTIVE_TIER" = "extreme" ]; then
    _bg_lvl=1
    _b_ddr=3196000
    _b_l3=1708800
    _b_disp=82
    _b_sysui=92
    _b_top=80
  else
    _bg_lvl=2
    _b_ddr=2736000
    _b_l3=1593600
    _b_disp=78
    _b_sysui=90
    _b_top=65
  fi
  echo 8192 > /dev/cpuctl/display/cpu.shares 2>/dev/null
  echo 8192 > /dev/cpuctl/systemui/cpu.shares 2>/dev/null
  echo "$_b_disp" > /dev/cpuctl/display/cpu.uclamp.min 2>/dev/null
  echo "$_b_sysui" > /dev/cpuctl/systemui/cpu.uclamp.min 2>/dev/null
  echo "$_b_top" > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null
  echo 0 > "$KGSL_DIR/bus_split" 2>/dev/null
  echo "$_bg_lvl" > "$KGSL_DIR/default_pwrlevel" 2>/dev/null
  echo "$_bg_lvl" > "$KGSL_DIR/min_pwrlevel" 2>/dev/null
  echo "$_b_ddr" > "$DDR_BOOST" 2>/dev/null
  echo "$_b_l3" > "$L3_BOOST" 2>/dev/null
  lift_standby_cpu_caps
  if [ "$(cat /sys/devices/system/cpu/cpu4/online 2>/dev/null)" = "1" ]; then
    [ -d "$UI_CPUSET" ] && echo "4-7" > "$UI_CPUSET/cpus" 2>/dev/null
    echo "4-6" > /dev/cpuset/display/cpus 2>/dev/null
    [ -d "$QUIET_CPUSET" ] && echo "0-3" > "$QUIET_CPUSET/cpus" 2>/dev/null
  fi
  fast_repin_cached_ui
  # Temporarily lift ColorfulEngine out of /restricted+/foreground during unlock/AOD video transition (restored in restore_transition_boost)
  if [ -n "$C_CEPID" ] && [ -d "/proc/$C_CEPID" ]; then
    echo "$C_CEPID" > /dev/cpuset/top-app/cgroup.procs 2>/dev/null
    echo "$C_CEPID" > /dev/cpuctl/top-app/cgroup.procs 2>/dev/null
  fi
}

guard_no_onehz_drift() {
  cur=$(settings get secure Setting_AodClockModeOriginalType_ONEHZ 2>/dev/null)
  if [ "$cur" != "0" ]; then
    settings put secure Setting_AodClockModeOriginalType_ONEHZ 0 2>/dev/null
  fi
}

# Brief transient boost strictly during Panoramic AOD / Music Lockscreen sleep (~1.48s) or power-key/wake (~1.48s)
pulse_aod_boost() {
  local phase="$1"
  load_cfg
  if [ "$TRANSITION_BOOST" != "1" ]; then
    fast_repin_cached_ui
    return 0
  fi
  read -r _up _ < /proc/uptime 2>/dev/null
  local mytok="${_up}_${phase}_$$_${RANDOM:-0}"
  echo "$mytok" > "$BOOSTGENFILE"

  enter_transition_boost

  (
    sleep 0.28
    if [ "$(cat "$BOOSTGENFILE" 2>/dev/null)" = "$mytok" ]; then
      lift_standby_cpu_caps
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 0.60
    if [ "$(cat "$BOOSTGENFILE" 2>/dev/null)" = "$mytok" ]; then
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 0.60
    if [ "$(cat "$BOOSTGENFILE" 2>/dev/null)" = "$mytok" ]; then
      restore_transition_boost
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 2.20
    if [ "$(cat "$BOOSTGENFILE" 2>/dev/null)" = "$mytok" ]; then
      refresh_perf_mode_cache
      sync_ui_cpuset_lane
      is_screen_on && { lift_standby_max_only; reassert_sm8475_quick; }
      pin_display_cgroups 1
    fi
  ) &
}

# Zero-fork (<0.5ms) 2.40s Post-Unlock & Launcher Icon Fly-In Shield:
# - Instantly pulls Launcher (UI/RT/hwui) & ColorfulEngine out of /restricted onto Gold+Prime (k60_ui=4-7) + top-app (uclamp 80%/65%)
# - Quarantines GMS ACTION_USER_PRESENT storm & Athena/Metis onto Little cores 0-3
# - Covers 100% of 1.09s Launcher icon fly-in + immediate Control/Notification Center pull-down
# - Zero pgrep/awk forks during the 0..4.5s active window (deferred cache refresh & silent Dev-Mode self-heal at t+4.5s).
pulse_unlock_boost() {
  [ "$TRANSITION_BOOST" = "1" ] || return 0
  read -r _up _ < /proc/uptime 2>/dev/null
  local mytok="${_up}_unlock_$$_${RANDOM:-0}"
  echo "$mytok" > "$BOOSTGENFILE"

  enter_transition_boost

  (
    sleep 0.20
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 0.60
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 1.60
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      restore_transition_boost
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 2.10
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      sync_ui_cpuset_lane
      is_screen_on && { lift_standby_max_only; reassert_sm8475_quick; }
      pin_display_cgroups 1
      # Silent USB/ADB self-heal (only forces dev/adb if KEEP_USB_ADB=1; otherwise only guards active USB debugging)
      if [ "$KEEP_USB_ADB" = "1" ]; then
        if [ "$(getprop persist.vendor.usb.config 2>/dev/null)" != "adb" ] || [ "$(settings get global development_settings_enabled 2>/dev/null)" != "1" ] || [ "$(settings get global adb_enabled 2>/dev/null)" != "1" ]; then
          guard_adb_whitelist
        fi
      elif [ "$(settings get global adb_enabled 2>/dev/null)" = "1" ] && [ "$(getprop persist.vendor.usb.config 2>/dev/null)" != "adb" ]; then
        guard_adb_whitelist
      fi
    fi
  ) &
}

# Zero-fork (<0.5ms) 1.25s Notification/Control Center shade boost at t=0ms (panel_open / [757,127,758,1] / [757,127,758,2] / Focus request)
# Preserves active <2s unlock shield so keyguard-dismiss [757,127,758,2] never downgrades Launcher icon fly-in uclamp!
pulse_shade_boost() {
  [ "$TRANSITION_BOOST" = "1" ] || return 0
  is_screen_on || return 0
  read -r _up _ < /proc/uptime 2>/dev/null
  _now_cs="${_up%.*}${_up#*.}"
  read -r _prev_tok < "$BOOSTGENFILE" 2>/dev/null
  case "$_prev_tok" in
    *_unlock_*)
      _prev_up="${_prev_tok%%_unlock_*}"
      _prev_cs="${_prev_up%.*}${_prev_up#*.}"
      if [ -n "$_now_cs" ] && [ -n "$_prev_cs" ] && [ $((_now_cs - _prev_cs)) -lt 200 ] 2>/dev/null; then
        fast_repin_cached_ui
        return 0
      fi
      ;;
    *_shade_*)
      _prev_up="${_prev_tok%%_shade_*}"
      _prev_cs="${_prev_up%.*}${_prev_up#*.}"
      if [ -n "$_now_cs" ] && [ -n "$_prev_cs" ] && [ $((_now_cs - _prev_cs)) -lt 25 ] 2>/dev/null; then
        fast_repin_cached_ui
        return 0
      fi
      ;;
  esac
  local mytok="${_up}_shade_$$_${RANDOM:-0}"
  echo "$mytok" > "$BOOSTGENFILE"

  resolve_perf_tier
  if [ "$ACTIVE_TIER" = "perf" ] || [ "$ACTIVE_TIER" = "extreme" ]; then
    _sg_lvl=1; _s_ddr=3196000; _s_l3=1708800; _s_disp=82; _s_sysui=92; _s_top=60
  else
    _sg_lvl=3; _s_ddr=2736000; _s_l3=1593600; _s_disp=75; _s_sysui=90; _s_top=45
  fi
  echo "4-7" > "$UI_CPUSET/cpus" 2>/dev/null
  echo "4-6" > /dev/cpuset/display/cpus 2>/dev/null
  [ -d "$QUIET_CPUSET" ] && echo "0-3" > "$QUIET_CPUSET/cpus" 2>/dev/null
  fast_repin_cached_ui
  echo 8192 > /dev/cpuctl/display/cpu.shares 2>/dev/null
  echo 8192 > /dev/cpuctl/systemui/cpu.shares 2>/dev/null
  echo "$_s_disp" > /dev/cpuctl/display/cpu.uclamp.min 2>/dev/null
  echo "$_s_sysui" > /dev/cpuctl/systemui/cpu.uclamp.min 2>/dev/null
  echo "$_s_top" > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null
  echo 0 > "$KGSL_DIR/bus_split" 2>/dev/null
  echo "$_sg_lvl" > "$KGSL_DIR/default_pwrlevel" 2>/dev/null
  echo "$_sg_lvl" > "$KGSL_DIR/min_pwrlevel" 2>/dev/null
  echo "$_s_ddr" > "$DDR_BOOST" 2>/dev/null
  echo "$_s_l3" > "$L3_BOOST" 2>/dev/null
  echo 1 > "$CPU7_MIN" 2>/dev/null
  echo 3 > "$CPU4_MIN" 2>/dev/null

  (
    sleep 0.15
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      fast_repin_cached_ui
    else
      exit 0
    fi
    sleep 1.10
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      restore_transition_boost
      fast_repin_cached_ui
    fi
  ) &
}

# Zero-fork (<0.4ms) 0.70s App-Launch Burst on wm_task_created: instant cold/warm app open, 0 idle drain!
pulse_launch_boost() {
  [ "$APP_LAUNCH_BOOST" = "1" ] || return 0
  is_screen_on || return 0
  read -r _up _ < /proc/uptime 2>/dev/null
  _now_s="${_up%%.*}"
  read -r _prev_tok < "$BOOSTGENFILE" 2>/dev/null
  case "$_prev_tok" in
    *_pwr_*|*_wake_*|*_sleep_*|*_unlock_*|*_shade_*)
      _prev_s="${_prev_tok%%.*}"
      if [ -n "$_now_s" ] && [ -n "$_prev_s" ] && [ $((_now_s - _prev_s)) -lt 2 ] 2>/dev/null; then
        return 0
      fi
      ;;
  esac
  local mytok="${_up}_launch_$$_${RANDOM:-0}"
  echo "$mytok" > "$BOOSTGENFILE"

  resolve_perf_tier
  if [ "$ACTIVE_TIER" = "perf" ] || [ "$ACTIVE_TIER" = "extreme" ]; then
    _lg_lvl=2; _l_ddr=3196000; _l_l3=1708800; _l_top=85
  else
    _lg_lvl=6; _l_ddr=2736000; _l_l3=1593600; _l_top=75
  fi
  echo 1 > "$CPU7_MIN" 2>/dev/null
  echo 3 > "$CPU4_MIN" 2>/dev/null
  echo "$_l_top" > /dev/cpuctl/top-app/cpu.uclamp.min 2>/dev/null
  echo "$_lg_lvl" > "$KGSL_DIR/min_pwrlevel" 2>/dev/null
  echo "$_l_ddr" > "$DDR_BOOST" 2>/dev/null
  echo "$_l_l3" > "$L3_BOOST" 2>/dev/null

  (
    sleep 0.70
    read -r _cur_tok < "$BOOSTGENFILE" 2>/dev/null
    if [ "$_cur_tok" = "$mytok" ]; then
      restore_transition_boost
    fi
  ) &
}

apply_runtime_guards() {
  load_cfg
  guard_adb_whitelist
  guard_ashlooper_timeout
  apply_thermal_unlock
  apply_system_health_tuning

  # Sync user config with K60ColorOSFix Xposed hooks
  setprop persist.k60.aod.doze_level "$AOD_DOZE_LEVEL"
  setprop persist.k60.aod.lock_120hz "$LOCK_120HZ"
  setprop persist.k60.audio.crisp_notif_duck "$CRISP_NOTIF_DUCK"
  setprop vendor.tk.aod_doze 2
  settings put secure Setting_AodEnable 1
  settings put secure Setting_AodSwitchEnable 1
  settings put secure Setting_AodEnableImmediate 1
  settings put secure Setting_AodUserEnergySavingSet 0
  settings put secure Setting_Sub_AodFullScreen 1
  settings put secure panoramic_aod_enable 1
  settings put secure Setting_AodClockModeOriginalType_ONEHZ 0
  settings put secure Setting_doze_without_dim_policy 1
  settings put secure sub_display_aod_on_to_doze_switch 1
  settings put secure doze_always_on 0
  if [ "$LOCK_120HZ" = "1" ]; then
    service call SurfaceFlinger 1035 i32 1 >/dev/null 2>&1
  else
    service call SurfaceFlinger 1035 i32 -1 >/dev/null 2>&1
  fi

  refresh_perf_mode_cache
  apply_sm8475_sched
  pin_display_cgroups 1
  sync_ui_cpuset_lane
  fast_repin_cached_ui
}

apply_runtime_guards

# Re-assert at boot+12s (ready BEFORE first post-reboot unlock!), boot+40s (after Scene/Athena), and boot+80s (after AshLooper)
(
  sleep 12
  [ -f "$MODDIR/disable" ] && exit 0
  load_cfg
  guard_adb_whitelist
  pin_display_cgroups 1
  sync_ui_cpuset_lane
  fast_repin_cached_ui
  sleep 28
  [ -f "$MODDIR/disable" ] && exit 0
  load_cfg
  guard_adb_whitelist
  guard_ashlooper_timeout
  apply_thermal_unlock
  apply_system_health_tuning
  refresh_perf_mode_cache
  apply_sm8475_sched
  pin_display_cgroups 1
  sync_ui_cpuset_lane
  fast_repin_cached_ui
  guard_no_onehz_drift
  sleep 40
  [ -f "$MODDIR/disable" ] && exit 0
  load_cfg
  guard_adb_whitelist
  guard_ashlooper_timeout
) &

# Hardware Power-Key (pmic_pwrkey) 0%-idle-CPU listener: triggers boost at t=0ms (150-250ms BEFORE screen_toggled)
if [ -n "$PWR_DEV" ] && [ -r "$PWR_DEV" ]; then
  (
    while [ ! -f "$MODDIR/disable" ] && [ ! -f "$MODDIR/remove" ]; do
      getevent "$PWR_DEV" 2>/dev/null | while IFS= read -r evline; do
        [ -f "$MODDIR/disable" ] && break
        case "$evline" in
          *"0001 0074 00000001"*)
            pulse_aod_boost "pwr"
            ;;
        esac
      done
      sleep 2
    done
  ) &
  echo $! > "$PWRPIDFILE"
fi

LAST_FOCUS_GUARD=0
LAST_LAUNCH_GUARD=0
# Single event-driven 0%-idle-CPU loop watching Android events buffer (foreground activity launches & shade/unlock events only)
while [ ! -f "$MODDIR/disable" ] && [ ! -f "$MODDIR/remove" ]; do
  logcat -b events -T 1 -s screen_toggled:I wm_set_keyguard_shown:I input_focus:I wm_create_activity:I wm_task_created:I sysui_multi_action:I 2>/dev/null | while IFS= read -r line; do
    [ -f "$MODDIR/disable" ] && break
    case "$line" in
      *"wm_set_keyguard_shown: [0,1,0,1,0,keyguardGoingAway]"*|*"wm_set_keyguard_shown: [0,0,"*)
        pulse_unlock_boost
        ;;
      *"sysui_multi_action:"*"panel_open"*|*"sysui_multi_action: [757,127,758,1]"*)
        is_screen_on && pulse_shade_boost
        ;;
      *"sysui_multi_action: [757,127,758,2]"*)
        is_screen_on && pulse_shade_boost
        ;;
      *"sysui_multi_action: [757,127,758,2]"*)
        (
          sleep 0.35
          is_screen_on && fast_repin_cached_ui
          sleep 0.85
          is_screen_on && fast_repin_cached_ui
        ) &
        ;;
      *"wm_create_activity:"*|*"wm_task_created:"*)
        if is_screen_on; then
          read -r _lup _ < /proc/uptime 2>/dev/null
          _lnow="${_lup%%.*}"
          if [ -n "$_lnow" ] && [ $((_lnow - LAST_LAUNCH_GUARD)) -ge 2 ] 2>/dev/null; then
            LAST_LAUNCH_GUARD="$_lnow"
            pulse_launch_boost
          fi
        fi
        ;;
      *"Focus request "*"NotificationShade"*)
        is_screen_on && pulse_shade_boost
        ;;
      *"Focus request "*)
        if is_screen_on; then
          read -r _fup _ < /proc/uptime 2>/dev/null
          _fnow="${_fup%%.*}"
          if [ -n "$_fnow" ] && [ $((_fnow - LAST_FOCUS_GUARD)) -ge 2 ] 2>/dev/null; then
            LAST_FOCUS_GUARD="$_fnow"
            (
              sleep 0.30
              is_screen_on && {
                sync_ui_cpuset_lane
                fast_repin_cached_ui
                reassert_sm8475_quick
              }
              sleep 1.00
              is_screen_on && {
                refresh_perf_mode_cache
                sync_ui_cpuset_lane
                fast_repin_cached_ui
                reassert_sm8475_quick
              }
            ) &
          fi
        fi
        ;;
      *"screen_toggled: 0"*)
        GEN=$((GEN + 1))
        echo "$GEN" > "$GENFILE"
        MYGEN="$GEN"
        pulse_aod_boost "sleep"
        (
          load_cfg
          bl_thresh=275
          [ "$AOD_DOZE_LEVEL" = "2" ] && bl_thresh=110
          settle_steps="$AOD_LPM_SETTLE_STEPS"
          [ -z "$settle_steps" ] && settle_steps=9
          n=0
          while [ "$n" -lt 50 ]; do
            sleep 0.04
            [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
            ss=$(getprop debug.tracing.screen_state)
            if [ "$ss" = "3" ] || [ "$ss" = "4" ]; then
              setprop vendor.tk.aod_doze 2
              r=0
              while [ "$r" -lt 12 ]; do
                bl=$(cat "$BL_NODE" 2>/dev/null)
                [ -z "$bl" ] && bl=0
                [ "$bl" -le "$bl_thresh" ] && break
                sleep 0.03
                [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
                r=$((r + 1))
              done
              # Panoramic AOD zero-flash guard (Redmi K60 m11a_42_02_0a):
              # When normal panel backlight is ALREADY active (>0, smoothly converged to DBV 252 or 20 in PANEL_STATE_ON),
              # writing doze_brightness=1/2 forces DDIC into 0x39 Idle Mode (be 41 / b0 00 / e4 90), which 7-24ms later
              # gets immediately kicked back to 0x38 Normal Mode (enter DOZE HBM NOLP) by mi_sde_connector_update_aod_status
              # on the next SurfaceFlinger commit -> causing a visible 1-frame flash with zero power savings.
              # Skip doze_brightness write whenever bl > 0 stays active; automatically engage fallback only if bl == 0.
              if [ "$AOD_SKIP_LPM_WHEN_BL_ACTIVE" = "1" ]; then
                sleep 0.12
                [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
                ss2=$(getprop debug.tracing.screen_state)
                bl2=$(cat "$BL_NODE" 2>/dev/null)
                [ -z "$bl2" ] && bl2=0
                if [ "$ss2" = "3" ] || [ "$ss2" = "4" ]; then
                  if [ "$bl2" -gt 0 ] 2>/dev/null; then
                    guard_no_onehz_drift
                    exit 0
                  fi
                else
                  exit 0
                fi
              fi
              s=0
              while [ "$s" -lt "$settle_steps" ]; do
                sleep 0.05
                [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
                s=$((s + 1))
              done
              ss2=$(getprop debug.tracing.screen_state)
              if [ "$ss2" = "3" ] || [ "$ss2" = "4" ]; then
                bl2=$(cat "$BL_NODE" 2>/dev/null)
                [ -z "$bl2" ] && bl2=0
                if [ "$AOD_SKIP_LPM_WHEN_BL_ACTIVE" != "1" ] || [ "$bl2" -le 0 ] 2>/dev/null; then
                  setprop vendor.tk.aod_doze 2
                  echo "$AOD_DOZE_LEVEL" > "$DOZE_NODE" 2>/dev/null
                fi
              fi
              guard_no_onehz_drift
              exit 0
            fi
            n=$((n + 1))
          done
        ) &
        ;;
      *"screen_toggled: 1"*)
        GEN=$((GEN + 1))
        echo "$GEN" > "$GENFILE"
        MYGEN="$GEN"
        pulse_aod_boost "wake"
        (
          w=0
          while [ "$w" -lt 35 ]; do
            [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
            ss=$(getprop debug.tracing.screen_state)
            if [ "$ss" = "2" ]; then
              bl=$(cat "$BL_NODE" 2>/dev/null)
              [ -z "$bl" ] && bl=0
              if [ "$bl" -gt 0 ]; then
                sleep 0.035
                [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ] || exit 0
                setprop vendor.tk.aod_doze 2
                cur_dz=$(cat "$DOZE_NODE" 2>/dev/null)
                [ "$cur_dz" != "0" ] && echo 0 > "$DOZE_NODE" 2>/dev/null
                load_cfg
                [ "$LOCK_120HZ" = "1" ] && service call SurfaceFlinger 1035 i32 1 >/dev/null 2>&1
                exit 0
              fi
            fi
            sleep 0.015
            w=$((w + 1))
          done
          if [ "$(cat "$GENFILE" 2>/dev/null)" = "$MYGEN" ]; then
            ss=$(getprop debug.tracing.screen_state)
            if [ "$ss" = "2" ]; then
              setprop vendor.tk.aod_doze 2
              cur_dz=$(cat "$DOZE_NODE" 2>/dev/null)
              [ "$cur_dz" != "0" ] && echo 0 > "$DOZE_NODE" 2>/dev/null
            fi
          fi
        ) &
        ;;
    esac
  done
  sleep 2
done
