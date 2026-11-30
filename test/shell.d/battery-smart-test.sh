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
t_unplug2=$(( t_unplug + 300 + 10800 ))
printf '80\n' >"$c7/power/BAT1/capacity"
printf '0\n' >"$c7/power/ACAD/online"
run_smart "$c7" "$t_unplug2" record-unplug
printf '1\n' >"$c7/power/ACAD/online"
printf '72\n' >"$c7/power/BAT1/capacity"
run_smart "$c7" "$(( t_unplug2 + 1200 ))" record-plug
[[ -r $c7/state/smart-history.tsv ]] || fail "meaningful 20m unplug is committed to history"
grep -q '^unplug'$'\t' "$c7/state/smart-history.tsv" || fail "committed row has unplug type"
pass "smart charging filters brief cable bumps and records real unplugs"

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

# Saturday is off, so on Saturday 01:00 the next scheduled window is Sunday 08:30 (>20h away, so docked today).
sat_m=$(run_smart "$c8" "$(date -d '2026-12-05 01:00:00' +%s)" status --shell)
grep -Fx $'smart_status\tdocked' <<<"$sat_m" >/dev/null || fail "explicit day off holds at limit" "$sat_m"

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
pass "omarchy-battery-smart-wake validates epochs, lifts thresholds, and re-suspends only closed RTC wakes"
