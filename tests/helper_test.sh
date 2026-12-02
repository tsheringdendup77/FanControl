#!/bin/bash
# Real-hardware test of the installed helper. Fans end in Auto.
H="/Library/Application Support/FanControl/smcfan"
mode() { "$H" list | awk -v f="fan $1" '$0 ~ f {sub("mode=","",$NF); print $NF}'; }
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1 (got $2, want $3)"; fail=$((fail+1)); fi; }

"$H" auto all >/dev/null; check "auto when already auto succeeds" "$?" "0"
"$H" set 0 3500 >/dev/null; "$H" set 1 3500 >/dev/null; sleep 2
check "fan 0 manual" "$(mode 0)" "1"; check "fan 1 manual" "$(mode 1)" "1"
"$H" auto 1 >/dev/null; sleep 4
check "fan 1 back to system" "$( [ "$(mode 1)" != 1 ] && echo yes )" "yes"
check "fan 0 stays manual after fan 1 auto" "$(mode 0)" "1"
"$H" set 0 99999 | grep -q "ok 6800"; check "rpm clamped to max" "$?" "0"
"$H" set 5 3000 2>/dev/null; check "bad fan index rejected" "$?" "1"
"$H" auto all >/dev/null; sleep 4
check "all fans back to system" "$( [ "$(mode 0)" != 1 ] && [ "$(mode 1)" != 1 ] && echo yes )" "yes"

# --- Watchdog: a "fake app" holds the helper open, then dies with SIGKILL.
fifo=$(mktemp -u); mkfifo "$fifo"
"$H" serve < "$fifo" > /dev/null 2>&1 &
exec 3> "$fifo"                       # this shell is the "app"
echo "set 0 4000" >&3; sleep 7
check "serve: fan 0 manual" "$(mode 0)" "1"
exec 3>&-                             # app disappears (same as crash / force quit)
sleep 3
check "watchdog: app exit returns fan to system" "$( [ "$(mode 0)" != 1 ] && echo yes )" "yes"

"$H" serve < "$fifo" > /dev/null 2>&1 &
exec 3> "$fifo"
echo "set 0 4000" >&3; sleep 7
check "serve: fan 0 manual again" "$(mode 0)" "1"
sleep 12                              # no heartbeat for >10 s (app frozen)
check "watchdog: frozen app returns fan to system" "$( [ "$(mode 0)" != 1 ] && echo yes )" "yes"
exec 3>&-; rm -f "$fifo"; sleep 1

"$H" auto all >/dev/null
echo "$pass passed, $fail failed"
