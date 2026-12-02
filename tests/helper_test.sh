#!/bin/bash
# Real-hardware test of the installed helper (~60 s). Fans end in Auto.
# Quit FanControl before running, or it will fight the test.
H="/Library/Application Support/FanControl/smcfan"
mode() { "$H" list | awk -v f="fan $1" '$0 ~ f {sub("mode=","",$NF); print $NF}'; }
pass=0; fail=0
check() { if [ "$2" = "$3" ]; then echo "PASS $1"; pass=$((pass+1)); else echo "FAIL $1 (got $2, want $3)"; fail=$((fail+1)); fi; }
not_manual() { [ "$(mode "$1")" != 1 ] && echo yes; }

# A "fake app": a serve process fed from a FIFO on fd 3, replies in $LOG.
LOG=$(mktemp); FIFO=$(mktemp -u)
start_serve() { mkfifo "$FIFO"; "$H" serve < "$FIFO" > "$LOG" 2>&1 & exec 3> "$FIFO"; }
stop_serve()  { exec 3>&-; rm -f "$FIFO"; sleep 3; }
send() { echo "$*" >&3; }
replies() { grep -cE "^(ok|err)" "$LOG"; }
# Send a command and wait (up to 15 s) for its reply; prints the reply.
ask() { local n; n=$(replies); send "$@"; for _ in $(seq 1 150); do [ "$(replies)" -gt "$n" ] && break; sleep 0.1; done; grep -E "^(ok|err)" "$LOG" | tail -1; }

pgrep -x FanControl >/dev/null && { echo "Quit FanControl first."; exit 1; }

"$H" auto all >/dev/null; check "auto when already auto succeeds" "$?" "0"
"$H" set 0 3000 >/dev/null 2>&1; check "one-shot set refused without sudo" "$?" "1"

start_serve
send set 0 3500; send set 1 3500; sleep 8
check "fan 0 manual" "$(mode 0)" "1"; check "fan 1 manual" "$(mode 1)" "1"
send auto 1; sleep 4
check "fan 1 back to system" "$(not_manual 1)" "yes"
check "fan 0 stays manual after fan 1 auto" "$(mode 0)" "1"
check "rpm clamped to max" "$(ask set 0 99999)" "ok set 0 6800"
check "nan rejected" "$(ask set 0 nan | cut -d' ' -f1)" "err"
check "bad fan index rejected" "$(ask set 5 3000 | cut -d' ' -f1)" "err"
stop_serve
check "watchdog: app exit returns fan to system" "$(not_manual 0)" "yes"

start_serve
send set 0 4000; sleep 7
check "serve: fan 0 manual again" "$(mode 0)" "1"
sleep 12                               # no heartbeat for >10 s (app frozen)
check "watchdog: frozen app returns fan to system" "$(not_manual 0)" "yes"
stop_serve

"$H" auto all >/dev/null; rm -f "$LOG"
echo "$pass passed, $fail failed"
[ "$fail" = 0 ]
