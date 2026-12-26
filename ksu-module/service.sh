#!/system/bin/sh
MODDIR="${0%/*}"

# Wait strictly until Android finishes booting (+6s so /system_ext/bin/tk_aodbridge.sh at boot+5s completes first)
i=0
while [ "$(getprop sys.boot_completed)" != "1" ] && [ "$i" -lt 120 ]; do
  sleep 1
  i=$((i + 1))
done
sleep 6

[ -f "$MODDIR/disable" ] && exit 0
sh "$MODDIR/daemon.sh" </dev/null >/dev/null 2>&1 &
