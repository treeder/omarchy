#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

tmp_dir=$(mktemp -d)
cleanup_test() {
  if [[ -d ${tmp_dir:-} ]]; then
    rm -rf "$tmp_dir"
  fi
}
trap cleanup_test EXIT

export TZ="UTC"

make_case_dir() {
  local name=$1
  local dir="$tmp_dir/$name"
  mkdir -p "$dir/state" "$dir/config" "$dir/power/ACAD" "$dir/power/BAT1" "$dir/run" "$dir/bin"
  printf 'Mains\n' >"$dir/power/ACAD/type"
  printf '1\n' >"$dir/power/ACAD/online"
  printf 'Battery\n' >"$dir/power/BAT1/type"
  printf '1\n' >"$dir/power/BAT1/present"
  printf '80\n' >"$dir/power/BAT1/capacity"
  printf '%s\n' "$dir"
}

run_smart() {
  local dir=$1 now=$2
  shift 2
  OMARCHY_BATTERY_STATE_DIR="$dir/state" \
  OMARCHY_BATTERY_CONFIG_FILE="$dir/config/battery-smart.conf" \
  OMARCHY_POWER_SUPPLY_PATH="$dir/power" \
  OMARCHY_SMART_WAKE_RUN_DIR="$dir/run" \
  OMARCHY_SMART_NOW="$now" \
  OMARCHY_SMART_SKIP_TIMERS=1 \
  OMARCHY_SMART_SKIP_SHELL=1 \
  OMARCHY_SMART_SKIP_LIMIT_APPLY=1 \
  PATH="$dir/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" "$@"
}

add_unplug_row() {
  local hist=$1 iso=$2
  local ep ldate dow hh mm mod
  ep=$(date -d "$iso" +%s)
  read -r ldate dow hh mm < <(date -d "@$ep" '+%Y-%m-%d %w %H %M')
  mod=$(( 10#$hh * 60 + 10#$mm ))
  printf 'unplug\t%s\t%s\t%s\t%s\t28800\t10800\t80\t45\n' "$ep" "$ldate" "$dow" "$mod" >>"$hist"
}

add_stay_row() {
  local hist=$1 iso=$2
  local ep ldate dow hh mm mod
  ep=$(date -d "$iso" +%s)
  read -r ldate dow hh mm < <(date -d "@$ep" '+%Y-%m-%d %w %H %M')
  mod=$(( 10#$hh * 60 + 10#$mm ))
  printf 'stay\t%s\t%s\t%s\t%s\t86400\t0\t80\t80\n' "$ep" "$ldate" "$dow" "$mod" >>"$hist"
}

# --- 1. Cold start returns learning until 4 unplug days are recorded ---
c1=$(make_case_dir cold)
printf 'smart\n' >"$c1/state/mode"
add_unplug_row "$c1/state/smart-history.tsv" "2026-11-25 08:00:00"
add_unplug_row "$c1/state/smart-history.tsv" "2026-11-26 08:05:00"
now_mon=$(date -d "2026-11-30 01:00:00" +%s)
out=$(run_smart "$c1" "$now_mon" status --shell)
grep -Fx $'smart_status\tlearning' <<<"$out" >/dev/null || fail "cold start reports learning status" "$out"
grep -Fx $'smart_samples\t2' <<<"$out" >/dev/null || fail "cold start counts distinct unplug days" "$out"
grep -Fx $'smart_required\t4' <<<"$out" >/dev/null || fail "cold start reports required days" "$out"
pass "smart charging stays in learning mode during cold start"

# --- 2. Weekday vs weekend separation ---
c2=$(make_case_dir weekday-weekend)
printf 'smart\n' >"$c2/state/mode"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-23 08:00:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-24 08:05:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-25 08:00:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-26 08:10:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-27 08:00:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-21 10:30:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-22 10:35:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-28 10:30:00"
add_unplug_row "$c2/state/smart-history.tsv" "2026-11-29 10:25:00"

mon_out=$(run_smart "$c2" "$(date -d '2026-11-30 02:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tscheduled' <<<"$mon_out" >/dev/null || fail "weekday predicts scheduled" "$mon_out"
grep -Fx $'smart_target_time\t08:00' <<<"$mon_out" >/dev/null || fail "weekday predicts 08:00" "$mon_out"
grep -Fx $'smart_start_time\t07:00' <<<"$mon_out" >/dev/null || fail "weekday starts 60m before target" "$mon_out"

sat_out=$(run_smart "$c2" "$(date -d '2026-12-05 02:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tscheduled' <<<"$sat_out" >/dev/null || fail "weekend predicts scheduled" "$sat_out"
grep -Fx $'smart_target_time\t10:25' <<<"$sat_out" >/dev/null || fail "weekend predicts 30th-percentile 10:25" "$sat_out"
pass "smart charging separates weekday and weekend unplug routines"

# --- 3. Recency weighting adapts when schedule shifts ---
c3=$(make_case_dir recency)
printf 'smart\n' >"$c3/state/mode"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-04 07:00:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-05 07:00:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-06 07:00:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-24 09:00:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-25 09:05:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-26 09:00:00"
add_unplug_row "$c3/state/smart-history.tsv" "2026-11-27 09:00:00"
rec_out=$(run_smart "$c3" "$(date -d '2026-11-30 02:00:00' +%s)" status --shell)
grep -Fx $'smart_target_time\t09:00' <<<"$rec_out" >/dev/null || fail "recency weighting converges on recent 09:00 routine" "$rec_out"
pass "smart charging adapts to recent routine shifts"

# --- 4. Always-docked guard holds at 80% ---
c4=$(make_case_dir docked)
printf 'smart\n' >"$c4/state/mode"
add_unplug_row "$c4/state/smart-history.tsv" "2026-11-18 08:00:00"
add_unplug_row "$c4/state/smart-history.tsv" "2026-11-24 08:00:00"
for d in 19 20 23 25 26 27; do
  add_stay_row "$c4/state/smart-history.tsv" "2026-11-$d 08:00:00"
done
docked_out=$(run_smart "$c4" "$(date -d '2026-11-30 02:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tdocked' <<<"$docked_out" >/dev/null || fail "always-docked machine holds at 80%" "$docked_out"
pass "smart charging stays at 80% on always-docked laptops"

# --- 5. Irregular unplug guard holds at 80% ---
c5=$(make_case_dir irregular)
printf 'smart\n' >"$c5/state/mode"
add_unplug_row "$c5/state/smart-history.tsv" "2026-11-23 06:00:00"
add_unplug_row "$c5/state/smart-history.tsv" "2026-11-24 12:00:00"
add_unplug_row "$c5/state/smart-history.tsv" "2026-11-25 18:00:00"
add_unplug_row "$c5/state/smart-history.tsv" "2026-11-26 23:00:00"
add_unplug_row "$c5/state/smart-history.tsv" "2026-11-27 03:00:00"
irr_out=$(run_smart "$c5" "$(date -d '2026-11-30 02:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tirregular' <<<"$irr_out" >/dev/null || fail "irregular unplugs do not schedule false top-ups" "$irr_out"
pass "smart charging holds at 80% when unplug times are irregular"

# --- 6. Midnight wrap-around clustering ---
c6=$(make_case_dir midnight)
printf 'smart\n' >"$c6/state/mode"
add_unplug_row "$c6/state/smart-history.tsv" "2026-11-23 23:50:00"
add_unplug_row "$c6/state/smart-history.tsv" "2026-11-24 00:05:00"
add_unplug_row "$c6/state/smart-history.tsv" "2026-11-25 23:55:00"
add_unplug_row "$c6/state/smart-history.tsv" "2026-11-26 00:10:00"
add_unplug_row "$c6/state/smart-history.tsv" "2026-11-27 00:00:00"
mid_out=$(run_smart "$c6" "$(date -d '2026-11-30 20:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tscheduled' <<<"$mid_out" >/dev/null || fail "midnight cluster schedules cleanly" "$mid_out"
target_t=$(awk -F'\t' '$1 == "smart_target_time" { print $2 }' <<<"$mid_out")
[[ $target_t == 23:* || $target_t == 00:* ]] || fail "midnight cluster stays near 00:00 rather than averaging to 12:00" "$target_t"
pass "smart charging handles midnight wrap-around clustering"

# --- 7. Unplug noise filtering (brief unplug discarded; real unplug committed) ---
c7=$(make_case_dir noise)
printf 'smart\n' >"$c7/state/mode"
t0=$(date -d "2026-11-29 22:00:00" +%s)
t_unplug=$(( t0 + 10800 ))
run_smart "$c7" "$t0" record-plug
printf '0\n' >"$c7/power/ACAD/online"
run_smart "$c7" "$t_unplug" record-unplug
# Re-plug after 5 minutes and 1% drain -> must NOT commit.
printf '1\n' >"$c7/power/ACAD/online"
printf '79\n' >"$c7/power/BAT1/capacity"
run_smart "$c7" "$(( t_unplug + 300 ))" record-plug
[[ ! -f $c7/state/smart-history.tsv ]] || fail "brief 5m/1% unplug is discarded"

# Now plug for 3h, unplug, stay on battery 20m -> MUST commit.
# First simulate a brief 5m cable bump 1h before the real unplug to verify
# plugged_since is restored rather than resetting the 2h plugged minimum.
t_bump=$(( t_unplug + 300 + 10800 ))
printf '80\n' >"$c7/power/BAT1/capacity"
printf '0\n' >"$c7/power/ACAD/online"
run_smart "$c7" "$t_bump" record-unplug
printf '1\n' >"$c7/power/ACAD/online"
printf '79\n' >"$c7/power/BAT1/capacity"
run_smart "$c7" "$(( t_bump + 300 ))" record-plug
[[ ! -f $c7/state/smart-history.tsv ]] || fail "brief 5m bump after 3h plugged is discarded"

t_unplug2=$(( t_bump + 300 + 3600 ))
printf '80\n' >"$c7/power/BAT1/capacity"
printf '0\n' >"$c7/power/ACAD/online"
run_smart "$c7" "$t_unplug2" record-unplug
printf '1\n' >"$c7/power/ACAD/online"
printf '72\n' >"$c7/power/BAT1/capacity"
run_smart "$c7" "$(( t_unplug2 + 1200 ))" record-plug
[[ -r $c7/state/smart-history.tsv ]] || fail "meaningful 20m unplug after brief cable bump is committed to history"
grep -q '^unplug'$'\t' "$c7/state/smart-history.tsv" || fail "committed row has unplug type"
pass "smart charging filters brief cable bumps, preserves plugged_since, and records real unplugs"

# --- 8. Manual target override precedence + auto reset + EWMA charge duration ---
c8=$(make_case_dir manual)
printf 'smart\n' >"$c8/state/mode"
run_smart "$c8" "$(date -d '2026-11-30 01:00:00' +%s)" target 08:30 >/dev/null
run_smart "$c8" "$(date -d '2026-11-30 01:00:00' +%s)" target weekdays 07:45 >/dev/null
run_smart "$c8" "$(date -d '2026-11-30 01:00:00' +%s)" target mon 07:15 >/dev/null
run_smart "$c8" "$(date -d '2026-11-30 01:00:00' +%s)" target sat off >/dev/null

mon_m=$(run_smart "$c8" "$(date -d '2026-11-30 01:00:00' +%s)" status --shell)
grep -Fx $'smart_target_time\t07:15' <<<"$mon_m" >/dev/null || fail "specific weekday overrides weekdays group" "$mon_m"
grep -Fx $'smart_source\tmanual' <<<"$mon_m" >/dev/null || fail "manual override tags source=manual" "$mon_m"

tue_m=$(run_smart "$c8" "$(date -d '2026-12-01 01:00:00' +%s)" status --shell)
grep -Fx $'smart_target_time\t07:45' <<<"$tue_m" >/dev/null || fail "weekdays group overrides daily default" "$tue_m"

sun_m=$(run_smart "$c8" "$(date -d '2026-12-06 01:00:00' +%s)" status --shell)
grep -Fx $'smart_target_time\t08:30' <<<"$sun_m" >/dev/null || fail "daily default applies when no group/day override exists" "$sun_m"

# Saturday is off, so on Saturday 01:00 the next scheduled window is Sunday 08:30 (>24h away, so docked today).
sat_m=$(run_smart "$c8" "$(date -d '2026-12-05 01:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tdocked' <<<"$sat_m" >/dev/null || fail "explicit day off holds at limit" "$sat_m"

# Plugging in at 09:00 after today's 07:45 target schedules tomorrow's 07:45 (within 24h horizon).
morning_m=$(run_smart "$c8" "$(date -d '2026-12-01 09:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tscheduled' <<<"$morning_m" >/dev/null || fail "morning plug-in schedules next day within 24h" "$morning_m"
grep -Fx $'smart_target_time\t07:45' <<<"$morning_m" >/dev/null || fail "morning plug-in targets next weekday time" "$morning_m"

# EWMA charge duration updates lead time (default 50m -> slow 90m top-up nudges lead time up).
run_smart "$c8" "$(date -d '2026-12-01 01:00:00' +%s)" record-charge-duration 5400 80 100
ewma_out=$(run_smart "$c8" "$(date -d '2026-12-01 01:00:00' +%s)" status --shell)
grep -Fx $'smart_lead_minutes\t72' <<<"$ewma_out" >/dev/null || fail "EWMA adjusts top-up lead time from measured charge duration" "$ewma_out"

# Triggering inside the lead window creates smart top-up-once; completing window prevents duplicate re-trigger.
in_win=$(date -d "2026-12-01 07:00:00" +%s)
run_smart "$c8" "$in_win" sync
grep -q $'\tsmart\t2026-12-01T07:45\t' "$c8/state/top-up-once" || fail "entering lead window triggers smart top-up"
run_smart "$c8" "$(( in_win + 60 ))" complete-window "2026-12-01T07:45"
rm -f "$c8/state/top-up-once"
run_smart "$c8" "$(( in_win + 120 ))" sync
[[ ! -f $c8/state/top-up-once ]] || fail "completed window does not re-trigger on immediate replug"

run_smart "$c8" "$(date -d '2026-12-01 01:00:00' +%s)" target auto >/dev/null
auto_m=$(run_smart "$c8" "$(date -d '2026-12-01 01:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tlearning' <<<"$auto_m" >/dev/null || fail "target auto clears manual overrides back to automatic learning" "$auto_m"
pass "smart charging manual overrides, lead EWMA, and window deduplication work"

# --- 9. RTC wake helper security boundary & sleep hook ---
if /bin/bash "$ROOT/bin/omarchy-battery-smart-wake" clear >/dev/null 2>&1; then
  fail "omarchy-battery-smart-wake refuses launch without -p"
fi
if /bin/bash "$ROOT/bin/omarchy-battery-smart-wake" -p clear >/dev/null 2>&1; then
  fail "omarchy-battery-smart-wake refuses ordinary bash launch with decoy -p argument"
fi
pass "omarchy-battery-smart-wake enforces privileged bash -p startup"

c9=$(make_case_dir wake)
cat >"$c9/bin/busctl" <<STUB
#!/bin/bash
if [[ \$* == *"tree --list org.freedesktop.UPower"* ]]; then
  echo "/org/freedesktop/UPower/devices/battery_BAT1"
  exit 0
fi
if [[ \$1 == "get-property" ]]; then
  echo "b true"
  exit 0
fi
if [[ \$1 == "call" && \$5 == "EnableChargeThreshold" ]]; then
  printf 'lift:%s\n' "\$7" >>"$c9/wake.log"
  exit 0
fi
exit 1
STUB
cat >"$c9/bin/systemctl" <<STUB
#!/bin/bash
printf 'systemctl:%s\n' "\$*" >>"$c9/wake.log"
exit 0
STUB
cat >"$c9/bin/systemd-run" <<STUB
#!/bin/bash
printf 'systemd-run:%s\n' "\$*" >>"$c9/wake.log"
exit 0
STUB
chmod +x "$c9/bin/busctl" "$c9/bin/systemctl" "$c9/bin/systemd-run"

wake_now=1796000000
wake_env=(
  OMARCHY_SMART_WAKE_RUN_DIR="$c9/run"
  OMARCHY_POWER_SUPPLY_PATH="$c9/power"
  OMARCHY_SMART_WAKE_LID_STATE="$c9/lid.state"
  OMARCHY_SMART_NOW="$wake_now"
  OMARCHY_SMART_WAKE_RESUSPEND_DELAY=0
  PATH="$c9/bin:/usr/bin:/bin"
)

# Reject invalid / past / far-future epochs.
for bad_epoch in "abc" "$(( wake_now - 10 ))" "$(( wake_now + 100000 ))"; do
  if env "${wake_env[@]}" /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" arm "$bad_epoch" >/dev/null 2>&1; then
    fail "omarchy-battery-smart-wake rejects out-of-range epoch $bad_epoch"
  fi
done

# Arm valid future epoch -> invokes systemd-run with WakeSystem=yes.
env "${wake_env[@]}" /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" arm "$(( wake_now + 3600 ))"
grep -q 'WakeSystem=yes' "$c9/wake.log" || fail "arm schedules WakeSystem=yes timer"

# Sleep hook marks woke-from-sleep only when resuming near armed epoch.
OMARCHY_SMART_WAKE_RUN_DIR="$c9/run" OMARCHY_SMART_NOW="$(( wake_now + 100 ))" \
  "$ROOT/default/systemd/system-sleep/omarchy-battery-smart-sleep" pre suspend
OMARCHY_SMART_WAKE_RUN_DIR="$c9/run" OMARCHY_SMART_NOW="$(( wake_now + 3605 ))" \
  "$ROOT/default/systemd/system-sleep/omarchy-battery-smart-sleep" post suspend
[[ -r $c9/run/battery-smart-woke-from-sleep ]] || fail "sleep hook marks wake matching armed RTC epoch"

# Trigger with AC offline does NOT lift threshold.
: >"$c9/wake.log"
printf '0\n' >"$c9/power/ACAD/online"
env "${wake_env[@]}" OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" trigger
[[ ! -s $c9/wake.log ]] || fail "trigger skips threshold lift when AC is offline"

# Trigger with AC online + woke-from-sleep + lid closed lifts threshold AND re-suspends.
printf '1\n' >"$c9/power/ACAD/online"
printf 'state:      closed\n' >"$c9/lid.state"
printf '%s\n' "$(( wake_now + 3605 ))" >"$c9/run/battery-smart-woke-from-sleep"
env "${wake_env[@]}" OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" trigger
grep -Fx 'lift:false' "$c9/wake.log" >/dev/null || fail "trigger disables charge threshold via UPower"
grep -Fx 'systemctl:suspend' "$c9/wake.log" >/dev/null || fail "trigger re-suspends closed laptop woken solely for smart wake"
[[ -r $c9/run/battery-smart-triggered ]] || fail "trigger writes battery-smart-triggered marker"

# Trigger with lid open does NOT re-suspend.
: >"$c9/wake.log"
printf 'state:      open\n' >"$c9/lid.state"
printf '%s\n' "$(( wake_now + 3605 ))" >"$c9/run/battery-smart-woke-from-sleep"
env "${wake_env[@]}" OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" trigger
grep -Fx 'lift:false' "$c9/wake.log" >/dev/null || fail "trigger lifts threshold when lid is open"
! grep -Fx 'systemctl:suspend' "$c9/wake.log" >/dev/null || fail "trigger does not suspend when lid is open"

# Trigger when UPower fails does NOT mark triggered or delete epoch file.
rm -f "$c9/run/battery-smart-triggered"
printf '%s\n' "$(( wake_now + 3600 ))" >"$c9/run/battery-smart-wake.epoch"
cat >"$c9/bin/busctl" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$c9/bin/busctl"
if env "${wake_env[@]}" OMARCHY_SMART_WAKE_RETRY_DELAY=0 OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" trigger >/dev/null 2>&1; then
  fail "trigger fails when UPower charge threshold lift fails"
fi
[[ ! -e $c9/run/battery-smart-triggered ]] || fail "failed trigger does not write battery-smart-triggered"
[[ -e $c9/run/battery-smart-wake.epoch ]] || fail "failed trigger preserves battery-smart-wake.epoch"
pass "omarchy-battery-smart-wake validates epochs, lifts thresholds, and re-suspends only closed RTC wakes"

# --- 10. Wake reconciliation avoids re-trigger loops and stale >3h uncapped state ---
c10=$(make_case_dir wake-reconcile)
printf 'smart\n' >"$c10/state/mode"
printf 'daily=08:00\n' >"$c10/config/battery-smart.conf"
cat >"$c10/bin/omarchy-battery-limit" <<STUB
#!/bin/bash
printf 'limit:%s\n' "\$*" >>"$c10/limit.log"
if [[ \$1 == "rearm" ]]; then
  rm -f "$c10/state/top-up-once"
fi
STUB
chmod +x "$c10/bin/omarchy-battery-limit"

# Schedule Tuesday 08:00 window, then simulate root RTC wake at 07:00.
run_smart "$c10" "$(date -d '2026-12-01 01:00:00' +%s)" sync
trig_tue=$(date -d '2026-12-01 07:00:00' +%s)
printf '%s\n' "$trig_tue" >"$c10/run/battery-smart-triggered"
printf '88\n' >"$c10/power/BAT1/capacity"
run_smart "$c10" "$(date -d '2026-12-01 07:20:00' +%s)" sync
grep -q $'\tsmart\t2026-12-01T08:00\t' "$c10/state/top-up-once" || fail "RTC wake reconciliation creates smart top-up-once"

# Complete window and remove top-up-once while leaving root-owned marker behind:
# subsequent sync must NOT re-trigger top-up for the completed window.
run_smart "$c10" "$(date -d '2026-12-01 07:50:00' +%s)" complete-window "2026-12-01T08:00"
rm -f "$c10/state/top-up-once"
run_smart "$c10" "$(date -d '2026-12-01 07:55:00' +%s)" sync
[[ ! -f $c10/state/top-up-once ]] || fail "stale battery-smart-triggered does not re-trigger completed window"

# Waking >3h after an unhandled RTC wake must rearm the hardware cap instead of leaving it off.
rm -f "$c10/state/smart-last-completed" "$c10/state/smart-last-wake-handled" "$c10/state/top-up-once" "$c10/limit.log"
run_smart "$c10" "$(date -d '2026-12-02 01:00:00' +%s)" sync
trig_wed=$(date -d '2026-12-02 07:00:00' +%s)
printf '%s\n' "$trig_wed" >"$c10/run/battery-smart-triggered"
printf '100\n' >"$c10/power/BAT1/capacity"
OMARCHY_BATTERY_STATE_DIR="$c10/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c10/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c10/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c10/run" \
OMARCHY_SMART_NOW="$(date -d '2026-12-02 10:30:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
PATH="$c10/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync
grep -Fx 'limit:rearm' "$c10/limit.log" >/dev/null || fail "waking >3h after RTC wake rearms hardware charge limit"
pass "RTC wake reconciliation avoids re-trigger loops and rearms stale wakes"

# --- 11. Per-day docked guard, read-only status (no sudo), and DST gap ---
c11=$(make_case_dir day-docked-dst)
printf 'smart\n' >"$c11/state/mode"
# Unplug Mon-Thu at 08:00, stay docked every Friday (0 Friday unplugs).
for d in 2026-11-16 2026-11-17 2026-11-18 2026-11-19 2026-11-23 2026-11-24 2026-11-25 2026-11-26; do
  add_unplug_row "$c11/state/smart-history.tsv" "$d 08:00:00"
done
for d in 2026-11-13 2026-11-20 2026-11-27; do
  add_stay_row "$c11/state/smart-history.tsv" "$d 08:00:00"
done
fri_out=$(run_smart "$c11" "$(date -d '2026-12-04 01:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tdocked' <<<"$fri_out" >/dev/null || fail "per-day docked guard holds on always-docked Fridays" "$fri_out"
[[ ! -f $c11/state/smart-schedule ]] || fail "read-only status does not mutate smart-schedule"

# status and disabled sync must not call sudo when no wake timer is armed.
cat >"$c11/bin/sudo" <<STUB
#!/bin/bash
printf 'sudo:%s\n' "\$*" >>"$c11/sudo.log"
exit 0
STUB
cat >"$c11/bin/fake-wake" <<'STUB'
#!/bin/bash
exit 0
STUB
chmod +x "$c11/bin/sudo" "$c11/bin/fake-wake"
printf 'off\n' >"$c11/state/mode"
OMARCHY_BATTERY_STATE_DIR="$c11/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c11/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c11/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c11/run" \
OMARCHY_SMART_WAKE_HELPER="$c11/bin/fake-wake" \
OMARCHY_SMART_NOW="$(date -d '2026-12-04 01:00:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=0 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=1 \
PATH="$c11/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync
[[ ! -s $c11/sudo.log ]] || fail "disabled sync without armed wake timer does not invoke sudo" "$(<"$c11/sudo.log")"

# Spring-forward DST gap (2026-03-08 02:30 in America/Los_Angeles) does not crash sync.
printf 'smart\n' >"$c11/state/mode"
printf 'daily=02:30\n' >"$c11/config/battery-smart.conf"
dst_now=$(TZ="America/Los_Angeles" date -d "2026-03-08 00:30:00" +%s)
dst_out=$(TZ="America/Los_Angeles" run_smart "$c11" "$dst_now" status --shell)
grep -Fx $'smart_status\tscheduled' <<<"$dst_out" >/dev/null || fail "DST spring-forward gap resolves without crashing" "$dst_out"
pass "per-day docked guard, read-only status without sudo, and DST spring-forward work"

# --- 12. Review regressions: wake-unplug rearm, literal tabs, offline sync, multi-day resync, stay cursor, guards ---
c12=$(make_case_dir review-regressions)
printf 'smart\n' >"$c12/state/mode"
printf 'weekdays=08:00\nweekends=off\n' >"$c12/config/battery-smart.conf"
cat >"$c12/bin/omarchy-battery-limit" <<STUB
#!/bin/bash
printf 'limit:%s\n' "\$*" >>"$c12/limit.log"
if [[ \$1 == "rearm" ]]; then
  rm -f "$c12/state/top-up-once"
fi
STUB
cat >"$c12/bin/systemd-run" <<STUB
#!/bin/bash
printf 'systemd-run:%s\n' "\$*" >>"$c12/timer.log"
exit 0
STUB
chmod +x "$c12/bin/omarchy-battery-limit" "$c12/bin/systemd-run"

# Unplugging after an overnight RTC wake (before sync) must re-arm the hardware cap.
run_smart "$c12" "$(date -d '2026-12-01 01:00:00' +%s)" sync
printf '%s\n' "$(date -d '2026-12-01 07:00:00' +%s)" >"$c12/run/battery-smart-triggered"
printf '0\n' >"$c12/power/ACAD/online"
OMARCHY_BATTERY_STATE_DIR="$c12/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c12/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c12/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c12/run" \
OMARCHY_SMART_NOW="$(date -d '2026-12-01 08:00:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
PATH="$c12/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" record-unplug
grep -Fx 'limit:rearm' "$c12/limit.log" >/dev/null || fail "unplugging after RTC wake re-arms hardware cap"

# Empty-tab fields in top-up-once must not shift start_pct into o_target and prematurely rearm.
: >"$c12/limit.log"
printf '1\n' >"$c12/power/ACAD/online"
printf '85\n' >"$c12/power/BAT1/capacity"
t_tab=$(date -d '2026-12-02 07:10:00' +%s)
printf '%s\tsmart\t\t\t80\n' "$t_tab" >"$c12/state/top-up-once"
run_smart "$c12" "$(( t_tab + 60 ))" sync
[[ -f $c12/state/top-up-once ]] || fail "empty window/target tabs in top-up-once do not trigger premature overstay"

# Offline sync with active smart top-up-once must re-arm.
printf '0\n' >"$c12/power/ACAD/online"
OMARCHY_BATTERY_STATE_DIR="$c12/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c12/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c12/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c12/run" \
OMARCHY_SMART_NOW="$(( t_tab + 120 ))" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
PATH="$c12/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync
grep -Fx 'limit:rearm' "$c12/limit.log" >/dev/null || fail "offline sync with active smart top-up-once re-arms cap"

# Friday 09:00 with weekends=off must still schedule a resync user timer for Monday.
: >"$c12/timer.log"
printf '1\n' >"$c12/power/ACAD/online"
rm -f "$c12/state/top-up-once"
OMARCHY_BATTERY_STATE_DIR="$c12/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c12/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c12/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c12/run" \
OMARCHY_SMART_NOW="$(date -d '2026-12-04 09:00:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=0 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=1 \
PATH="$c12/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync
grep -q 'omarchy-battery-smart-topup' "$c12/timer.log" || fail "multi-day weekend off arms resync timer for Monday"

# overstay-rearm must not re-enable charge limit when mode was switched to off.
: >"$c12/limit.log"
printf 'off\n' >"$c12/state/mode"
printf '%s\tsmart\t2026-12-04T08:00\t%s\t80\n' "$t_tab" "$(( t_tab + 3600 ))" >"$c12/state/top-up-once"
OMARCHY_BATTERY_STATE_DIR="$c12/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c12/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c12/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c12/run" \
OMARCHY_SMART_NOW="$(( t_tab + 12000 ))" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
PATH="$c12/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" overstay-rearm "2026-12-04T08:00"
[[ ! -s $c12/limit.log ]] || fail "overstay-rearm ignores stale timer when mode is off"

# Stay check keeps plugged_since_file intact so unplugging 30m after 25h stay still records pending unplug.
printf 'smart\n' >"$c12/state/mode"
rm -f "$c12/state/top-up-once" "$c12/state/smart-plugged-since" "$c12/state/smart-stay-cursor" "$c12/state/smart-pending-unplug"
t_plug=$(date -d '2026-12-01 08:00:00' +%s)
run_smart "$c12" "$t_plug" record-plug
run_smart "$c12" "$(( t_plug + 90000 ))" sync
printf '0\n' >"$c12/power/ACAD/online"
run_smart "$c12" "$(( t_plug + 91800 ))" record-unplug
[[ -r $c12/state/smart-pending-unplug ]] || fail "stay check preserves plugged_since so unplugging 30m later records pending unplug"

# record-charge-duration ignores deep charges starting below 70%.
rm -f "$c12/state/smart-charge-rate"
run_smart "$c12" "$t_plug" record-charge-duration 7200 20 100
[[ ! -e $c12/state/smart-charge-rate ]] || fail "record-charge-duration ignores charges starting below 70%"

# omarchy-battery-smart-wake arm does not write epoch_file if systemd-run fails.
rm -f "$c9/run/battery-smart-wake.epoch"
cat >"$c9/bin/systemd-run" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$c9/bin/systemd-run"
if env "${wake_env[@]}" /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" arm "$(( wake_now + 3600 ))" >/dev/null 2>&1; then
  fail "arm fails when systemd-run fails"
fi
[[ ! -e $c9/run/battery-smart-wake.epoch ]] || fail "failed arm does not leave stale battery-smart-wake.epoch"

# Closed laptop woken by RTC timer while unplugged (e.g. in a bag) re-suspends immediately.
: >"$c9/wake.log"
printf '0\n' >"$c9/power/ACAD/online"
printf 'state:      closed\n' >"$c9/lid.state"
printf '%s\n' "$(( wake_now + 3605 ))" >"$c9/run/battery-smart-woke-from-sleep"
env "${wake_env[@]}" OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" trigger
grep -Fx 'systemctl:suspend' "$c9/wake.log" >/dev/null || fail "closed RTC wake on battery immediately re-suspends"

# clear preserves fresh woke_file / epoch_file while an RTC wake is actively in progress.
printf '%s\n' "$(( wake_now + 3600 ))" >"$c9/run/battery-smart-wake.epoch"
printf '%s\n' "$(( wake_now + 3605 ))" >"$c9/run/battery-smart-woke-from-sleep"
env "${wake_env[@]}" OMARCHY_SMART_NOW="$(( wake_now + 3610 ))" \
  /bin/bash -p "$ROOT/bin/omarchy-battery-smart-wake" clear
[[ -r $c9/run/battery-smart-woke-from-sleep && -r $c9/run/battery-smart-wake.epoch ]] || fail "clear preserves active RTC wake markers"

# Pending unplug plugged back in while powered off is committed on sync (record_stay_check).
c13=$(make_case_dir pass2-regressions)
printf 'smart\n' >"$c13/state/mode"
printf 'daily=08:00\n' >"$c13/config/battery-smart.conf"
t_base=$(date -d '2026-12-01 08:00:00' +%s)
run_smart "$c13" "$t_base" record-plug
printf '0\n' >"$c13/power/ACAD/online"
run_smart "$c13" "$(( t_base + 10800 ))" record-unplug
printf '1\n' >"$c13/power/ACAD/online"
printf '65\n' >"$c13/power/BAT1/capacity"
run_smart "$c13" "$(( t_base + 14400 ))" sync
grep -q '^unplug'$'\t' "$c13/state/smart-history.tsv" || fail "sync commits pending unplug after offline plug-in"

# Unplugging after 3+ continuous docked days flushes intermediate stay rows before unplugging.
rm -f "$c13/state/smart-history.tsv" "$c13/state/smart-plugged-since" "$c13/state/smart-stay-cursor" "$c13/state/smart-pending-unplug"
run_smart "$c13" "$t_base" record-plug
printf '0\n' >"$c13/power/ACAD/online"
run_smart "$c13" "$(( t_base + 3 * 86400 + 3600 ))" record-unplug
stay_rows=$(grep -c '^stay'$'\t' "$c13/state/smart-history.tsv" || true)
(( stay_rows == 2 )) || fail "record_unplug flushes 2 intermediate 24h stay rows after 3d+ docked" "got $stay_rows"

# Failed smart-lift does not write top-up-once or topping_up state; failed wake rearm preserves marker.
cat >"$c13/bin/omarchy-battery-limit" <<'STUB'
#!/bin/bash
exit 1
STUB
chmod +x "$c13/bin/omarchy-battery-limit"
printf '1\n' >"$c13/power/ACAD/online"
rm -f "$c13/state/top-up-once" "$c13/state/smart-last-wake-handled" "$c13/state/smart-last-completed"
OMARCHY_BATTERY_STATE_DIR="$c13/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c13/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c13/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c13/run" \
OMARCHY_SMART_NOW="$(date -d '2026-12-05 07:30:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
OMARCHY_SMART_LIFT_RETRY_DELAY=0 \
PATH="$c13/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync || true
[[ ! -f $c13/state/top-up-once ]] || fail "failed smart-lift does not create top-up-once"

printf '%s\n' "$(date -d '2026-12-05 07:00:00' +%s)" >"$c13/run/battery-smart-triggered"
printf '100\n' >"$c13/power/BAT1/capacity"
OMARCHY_BATTERY_STATE_DIR="$c13/state" \
OMARCHY_BATTERY_CONFIG_FILE="$c13/config/battery-smart.conf" \
OMARCHY_POWER_SUPPLY_PATH="$c13/power" \
OMARCHY_SMART_WAKE_RUN_DIR="$c13/run" \
OMARCHY_SMART_NOW="$(date -d '2026-12-05 10:30:00' +%s)" \
OMARCHY_SMART_SKIP_TIMERS=1 \
OMARCHY_SMART_SKIP_SHELL=1 \
OMARCHY_SMART_SKIP_LIMIT_APPLY=0 \
PATH="$c13/bin:$ROOT/bin:$PATH" \
  "$ROOT/bin/omarchy-battery-smart" sync || true
[[ ! -f $c13/state/smart-last-wake-handled ]] || fail "failed wake rearm rolls back smart-last-wake-handled"
[[ -r $c13/run/battery-smart-triggered ]] || fail "failed wake rearm keeps battery-smart-triggered for retry"
pass "wake-unplug rearm, literal-tab parsing, offline sync, multi-day resync, stay cursor, and guards work"
