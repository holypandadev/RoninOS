.pragma library
// RoninOS: what the bar's updates icon shows, from RoninHub's updates.json (see roninos-SystemUpdate.qml).
// Kept apart from the widget so tests/dms.bats can run it under node.

// RoninHub checks at login, every 4 hours and right after the PC wakes up (roninhub-check.timer),
// and tries again soon after a failed check. A state older than a day while the PC has been awake
// longer than graceSeconds was refreshed by nothing (no system bus, a broken timer), so it no
// longer says "up to date". Just after login or a wake the check is still to come: pending, not
// a problem (audit 2026-12-16, sixth).
var staleSeconds = 24 * 60 * 60;
var graceSeconds = 30 * 60;
var driftSeconds = 5 * 60;
// offline with no good check for this long by the clock is a problem too, however short the times
// awake: a laptop that sleeps every night never reaches a day awake (review 2026-12-16)
var offlineLimitSeconds = 3 * 24 * 60 * 60;

// awakeSeconds: how long the session has been awake, since login or the last wake from sleep.
function barState(text, nowSeconds, awakeSeconds) {
    var s = {};
    try {
        s = JSON.parse(text) || {};
    } catch (e) {
        s = {};
    }
    var checked = parseInt(s.checked) || 0;
    // a check that failed for want of internet ("offline") is not a real failure: RoninHub tries
    // again soon (audit of main 2026-12-16)
    var offline = s.failed === true && s.offline === true;
    var failed = s.failed === true && !offline;
    // a check dated in the future (the clock was wrong before NTP set it) is unknown, like none;
    // a few minutes ahead is clock drift (independent audit 2026-12-16)
    var old = checked <= 0 || nowSeconds - checked > staleSeconds || checked - nowSeconds > driftSeconds;
    var settled = !(awakeSeconds < graceSeconds);
    // offline: the check can't run, so the 30 minutes for it to run don't apply; a problem once the
    // PC has been awake more than a day (since login or the last wake) with no good check
    // (second audit of main 2026-12-16)
    // or, settled, once the last good check is more than three days old by the clock, or when there
    // never was one (none, or one dated in the future): a PC switched off or put to sleep every
    // night is never a day awake, and is never left without a warning (audit of main 16d13ae)
    var unknown = checked <= 0 || checked - nowSeconds > driftSeconds;
    var longOffline = settled && (unknown || nowSeconds - checked > offlineLimitSeconds);
    var problem = failed || (old && (offline ? !(awakeSeconds < staleSeconds) || longOffline : settled));
    return {
        count: Math.max(0, parseInt(s.count) || 0),
        restart: s.restart === true,
        // a check that really failed: a problem at once; no good check for too long (or ever) once
        // the PC has been awake a while, with or without a network: a problem too, never a tick
        problem: problem,
        // still to come, or waiting for a network: neither a tick nor a problem
        pending: !problem && (old || offline)
    };
}

// Seconds the session has been awake, from "<graphical session start µs> <last wake µs> <now µs>",
// all on the system's monotonic clock. It stops while the PC sleeps, but keeps the time awake before
// a sleep, so the session counts from the later of its start and the last wake: systemd's
// graphical-session.target (entered at each login, also when the user manager outlives a logout)
// and sleep.target (left on each wake, 0 when the PC never slept). null when unknown.
function awakeSeconds(text) {
    var parts = String(text || "").trim().split(/\s+/);
    if (parts.length !== 3)
        return null;
    var start = parseInt(parts[0]), woke = parseInt(parts[1]) || 0, now = parseInt(parts[2]);
    if (!(start > 0) || !(now >= start))
        return null;
    if (woke > start && woke <= now)
        start = woke;
    return Math.floor((now - start) / 1000000);
}

// The widget's minute tick (now and the last tick, in seconds): one far later than a minute means
// the PC slept in between, and the session counts as awake since now.
var sleptSeconds = 5 * 60;
function awakeSinceAfterTick(awakeSince, lastTick, nowSeconds) {
    return nowSeconds - lastTick > sleptSeconds ? nowSeconds : awakeSince;
}

// What the widget runs to read the graphical session's start, the last wake and now, in µs on the
// monotonic clock: "<start> <wake> <now>", for awakeSeconds.
var sessionClockCommand = ["sh", "-c",
    "echo $(systemctl --user show -p ActiveEnterTimestampMonotonic --value graphical-session.target) " +
    "$(systemctl show -p ActiveExitTimestampMonotonic --value sleep.target) " +
    "$(python3 -c 'import time; print(time.monotonic_ns() // 1000)')"];

// "Hide when idle" hides only a known "up to date": a problem stays in sight.
function hidden(state, hideWhenIdle) {
    return hideWhenIdle && state.count === 0 && !state.restart && !state.problem;
}

function iconName(state) {
    if (state.restart)
        return "restart_alt";
    if (state.count > 0)
        return "system_update_alt";
    if (state.problem)
        return "sync_problem";
    return state.pending ? "sync" : "check_circle";
}
