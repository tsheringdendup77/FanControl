#!/bin/bash
# End-to-end: the real app holds fan 0 at 4000 RPM, then is killed with
# SIGKILL (like a crash). The watchdog helper must return the fan to macOS.
# Your saved fan settings are restored afterwards.
APP="${1:-$(dirname "$0")/../build/FanControl.app}"
H="/Library/Application Support/FanControl/smcfan"
mode() { "$H" list | awk -v f="fan $1" '$0 ~ f {sub("mode=","",$NF); print $NF}'; }
osascript -e 'quit app "FanControl"' 2>/dev/null; sleep 2

saved=$(defaults export local.fancontrol - 2>/dev/null)
cfg='{"0":{"mode":"fixed","rpm":4000,"sensorID":"cpu","startTemp":50,"maxTemp":85}}'
defaults write local.fancontrol fanConfigs -data "$(printf '%s' "$cfg" | xxd -p | tr -d '\n')"

open "$APP"; sleep 10
m1=$(mode 0); echo "app running: fan 0 mode=$m1 ($("$H" list | sed -n 2p))"
pkill -9 -x FanControl; echo "app killed with SIGKILL"; sleep 3
m2=$(mode 0); alive=$(pgrep -f "smcfan serve" >/dev/null && echo yes || echo no)
echo "after crash: fan 0 mode=$m2, helper still running=$alive"

if [ -n "$saved" ]; then printf '%s' "$saved" | defaults import local.fancontrol -; else defaults delete local.fancontrol 2>/dev/null; fi
"$H" auto all >/dev/null
[ "$m1" = 1 ] && [ "$m2" != 1 ] && [ "$alive" = no ] && echo "PASS app crash returns fans to macOS" || { echo "FAIL"; exit 1; }
