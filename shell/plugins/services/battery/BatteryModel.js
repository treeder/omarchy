function batteryPercentage(device) {
  if (!device || !device.isPresent) return -1
  return Math.round(Number(device.percentage || 0) * 100)
}

// Read the battery's own state, not UPower.onBattery: a dock or charger that supplies less than
// the machine draws keeps onBattery false while the battery drains.
function isDischarging(device, dischargingState) {
  return !!(device && device.isPresent && device.state === dischargingState)
}

function shouldWarnLowBattery(device, dischargingState, threshold, alreadyNotified) {
  var level = batteryPercentage(device)
  if (level < 0) return { level: level, notify: false, notifiedLowBattery: !!alreadyNotified }

  var low = isDischarging(device, dischargingState) && level <= threshold
  return {
    level: level,
    notify: low && !alreadyNotified,
    notifiedLowBattery: level <= threshold && !!(alreadyNotified || low)
  }
}

function parseActiveProfile(text) {
  // busctl --json=short prints {"type":"s","data":"balanced"}; an empty or
  // malformed reply (daemon not running) reads as no active profile.
  try {
    return String(JSON.parse(text).data || "").trim()
  } catch (e) {
    return ""
  }
}

function profileAfterRead(current, replyText, signalsAtStart, signalsNow) {
  // A change signal that arrived during the read is newer than its reply.
  return signalsAtStart === signalsNow ? parseActiveProfile(replyText) : current
}

function parseTopUpState(text) {
  var raw = String(text || "").trim()
  if (!raw) {
    return { active: false, startedAt: 0, reason: "", windowId: "", targetEpoch: 0, startPct: -1 }
  }
  var parts = raw.split("\t")
  var startedAt = parseInt(parts[0], 10)
  var targetEpoch = parseInt(parts[3], 10)
  var startPct = parseInt(parts[4], 10)
  return {
    active: true,
    startedAt: isNaN(startedAt) ? 0 : startedAt,
    reason: (parts[1] || "manual").trim() || "manual",
    windowId: (parts[2] || "").trim(),
    targetEpoch: isNaN(targetEpoch) ? 0 : targetEpoch,
    startPct: isNaN(startPct) ? -1 : startPct
  }
}

// Re-arm the hardware charge limit after a one-time or smart top-up to 100%
// once the battery finishes charging, external power is unplugged, or a smart
// top-up stays docked more than 2 hours past its target unplug time.
function shouldRearmChargeLimit(topUpOnce, device, onBattery, wasOnBattery, fullyChargedState, nowEpoch, targetEpoch) {
  var active = typeof topUpOnce === "object" && topUpOnce !== null ? !!topUpOnce.active : !!topUpOnce
  if (!active) return false
  if (wasOnBattery === false && onBattery === true) return true
  var target = Number(targetEpoch || (typeof topUpOnce === "object" && topUpOnce ? topUpOnce.targetEpoch : 0) || 0)
  var now = Number(nowEpoch || 0)
  if (target > 0 && now > 0 && now >= target + 7200) return true
  if (onBattery || !device || !device.isPresent) return false
  return device.state === fullyChargedState || batteryPercentage(device) >= 100
}

// Usage history for the power panel: one tally per hour the shell saw, keyed
// by the hour's start in epoch seconds (hours of UTC, so a zone offset by half
// an hour sees them run 14:30 to 15:30), holding the seconds the screen was
// on, the seconds on external power, the battery used (every drop between
// records, so a dip that is charged back within the hour still counts), and
// the last battery level.
function parseUsage(text) {
  try {
    var parsed = JSON.parse(text)
    return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {}
  } catch (e) {
    return {}
  }
}

// `held` is what has been true since the last record and `now` what is true at
// this one: { at, plugged, screenOn, level }, at in epoch seconds.
// Records further apart than maxGap span a suspend: the screen was off for
// it, and it was on external power only if it was at both ends.
function recordUsage(hours, held, now, maxGap) {
  var current = now.at - now.at % 3600
  var oldest = current - 23 * 3600
  var next = {}
  for (var key in hours) if (Number(key) >= oldest && Number(key) <= current) next[key] = hours[key]

  var slept = held && now.at - held.at > maxGap
  var plugged = held && held.plugged && (!slept || now.plugged)
  var screenOn = held && held.screenOn && !slept
  if (plugged || screenOn) {
    var end
    for (var t = Math.max(held.at, oldest); t < now.at; t = end) {
      var start = t - t % 3600
      end = Math.min(start + 3600, now.at)
      var hour = next[start] || { screen: 0, plugged: 0 }
      next[start] = {
        screen: hour.screen + (screenOn ? end - t : 0),
        plugged: hour.plugged + (plugged ? end - t : 0),
        used: hour.used,
        level: hour.level
      }
    }
  }

  var last = next[current] || { screen: 0, plugged: 0 }
  next[current] = {
    screen: last.screen,
    plugged: last.plugged,
    // A drop since a record older than the window is mostly older drain.
    used: (last.used || 0) + (held && held.at >= oldest ? Math.max(0, held.level - now.level) : 0),
    level: now.level
  }
  return next
}

if (typeof module !== "undefined") {
  module.exports = {
    batteryPercentage: batteryPercentage,
    isDischarging: isDischarging,
    shouldWarnLowBattery: shouldWarnLowBattery,
    parseActiveProfile: parseActiveProfile,
    profileAfterRead: profileAfterRead,
    parseTopUpState: parseTopUpState,
    shouldRearmChargeLimit: shouldRearmChargeLimit,
    parseUsage: parseUsage,
    recordUsage: recordUsage
  }
}
