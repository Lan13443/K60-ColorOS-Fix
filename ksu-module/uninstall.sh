#!/system/bin/sh
# Cleanly restore stock system state on module uninstall
PIDFILE="/dev/k60_coloros17_aio.pid"
PWRPIDFILE="/dev/k60_coloros17_aio.pwr.pid"
TIDCACHE="/dev/k60_coloros17_aio.tids"
GENFILE="/dev/k60_coloros17_aio.gen"
BOOSTGENFILE="/dev/k60_coloros17_aio.bgen"

for pf in "$PIDFILE" "$PWRPIDFILE"; do
  if [ -f "$pf" ]; then
    kill "$(cat "$pf" 2>/dev/null)" 2>/dev/null
    rm -f "$pf"
  fi
done
rm -f "$TIDCACHE" "$GENFILE" "$BOOSTGENFILE" "/dev/k60_coloros17_aio.perfmode"
pkill -f 'logcat -b events -T 1 -s screen_toggled:I' 2>/dev/null
pkill -f 'getevent /dev/input/event' 2>/dev/null

# Restore AOD, display, camera, pocket, audio settings
setprop vendor.tk.aod_doze 0
setprop persist.k60.aod.doze_level ""
setprop persist.k60.aod.lock_120hz ""
setprop persist.k60.audio.crisp_notif_duck ""
setprop persist.vendor.camera.privapp.list ""
setprop debug.sf.oplus_display_trace.enable 1
setprop persist.systemui.trim.memory.value ""
setprop persist.systemui.trim.cache.value ""
setprop persist.systemui.unlock.clean.max.count ""
setprop persist.sys.oplus.blur.max_active_windows ""
echo 0 > /sys/class/mi_display/disp-DSI-0/doze_brightness 2>/dev/null
service call SurfaceFlinger 1035 i32 -1 >/dev/null 2>&1
settings put system oplus_customize_prevent_misoperation_enabled 0 2>/dev/null

# Restore stock WALT / UClamp / CPU / GPU / IO / VM / TCP
echo 0 > /proc/sys/walt/sched_boost 2>/dev/null
echo "85 85" > /proc/sys/walt/sched_downmigrate 2>/dev/null
echo "95 95" > /proc/sys/walt/sched_upmigrate 2>/dev/null
echo 85 > /proc/sys/walt/sched_group_downmigrate 2>/dev/null
echo 100 > /proc/sys/walt/sched_group_upmigrate 2>/dev/null
echo 0 > /proc/sys/kernel/sched_util_clamp_min_rt_default 2>/dev/null
[ -d /dev/cpuset/k60_quiet ] && echo "0-7" > /dev/cpuset/k60_quiet/cpus 2>/dev/null
[ -d /dev/cpuset/k60_ui ] && echo "0-7" > /dev/cpuset/k60_ui/cpus 2>/dev/null
for g in display systemui top-app foreground touch; do
  echo 0 > /dev/cpuctl/$g/cpu.uclamp.min 2>/dev/null
  echo 0 > /dev/cpuctl/$g/cpu.uclamp.latency_sensitive 2>/dev/null
done
echo 300000 > /sys/devices/system/cpu/cpufreq/policy0/scaling_min_freq 2>/dev/null
echo 633600 > /sys/devices/system/cpu/cpufreq/policy4/scaling_min_freq 2>/dev/null
echo 787200 > /sys/devices/system/cpu/cpufreq/policy7/scaling_min_freq 2>/dev/null
echo 2 > /sys/devices/system/cpu/cpu4/core_ctl/min_cpus 2>/dev/null
echo 0 > /sys/devices/system/cpu/cpu7/core_ctl/min_cpus 2>/dev/null
echo 12 > /sys/class/kgsl/kgsl-3d0/min_pwrlevel 2>/dev/null
echo 11 > /sys/class/kgsl/kgsl-3d0/default_pwrlevel 2>/dev/null
echo 1 > /sys/class/kgsl/kgsl-3d0/bus_split 2>/dev/null
echo 80 > /sys/class/kgsl/kgsl-3d0/idle_timer 2>/dev/null
echo 0 > /sys/devices/system/cpu/bus_dcvs/DDR/boost_freq 2>/dev/null
echo 0 > /sys/devices/system/cpu/bus_dcvs/L3/boost_freq 2>/dev/null
echo 100 > /proc/sys/vm/swappiness 2>/dev/null
echo 100 > /proc/sys/vm/vfs_cache_pressure 2>/dev/null
echo 50 > /proc/sys/vm/dirty_ratio 2>/dev/null
echo 1 > /proc/sys/vm/watermark_scale_factor 2>/dev/null
echo westwood > /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null
for blk in sda sde sdf; do
  q="/sys/block/$blk/queue"
  [ -d "$q" ] && { echo bfq > "$q/scheduler" 2>/dev/null; echo 512 > "$q/read_ahead_kb" 2>/dev/null; }
done

# Restore userspace thermal & vendor daemons
setprop persist.sys.horae.enable 1 2>/dev/null
start mi_thermald 2>/dev/null
start tk_thermmode 2>/dev/null
start tk_thermctl 2>/dev/null
start horae 2>/dev/null
start mimd-service 2>/dev/null
