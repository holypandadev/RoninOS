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

// awakeSeconds: how long the session has been awake, since login or the last wake from sleep.
function barState(text, nowSeconds, awakeSeconds) {
    var s = {};
    try {
        s = JSON.parse(text) || {};
    } catch (e) {
        s = {};
    }
    var checked = parseInt(s.checked) || 0;
    var failed = s.failed === true;
    var old = checked <= 0 || nowSeconds - checked > staleSeconds;
    var settled = !(awakeSeconds < graceSeconds);
    return {
        count: Math.max(0, parseInt(s.count) || 0),
        restart: s.restart === true,
        // a check that failed: a problem at once; none for too long (or ever) once the PC has
        // been awake a while: a problem too, never a tick
        problem: failed || (old && settled),
        pending: old && !settled && !failed
    };
}

// Seconds the session has been awake, from "<session start µs> <now µs>", both on the system's
// monotonic clock (it stops while the PC sleeps): systemd's UserspaceTimestampMonotonic for the
// user's session, and now. null when unknown.
function awakeSeconds(text) {
    var parts = String(text || "").trim().split(/\s+/);
    var start = parseInt(parts[0]), now = parseInt(parts[1]);
    if (!(start > 0) || !(now >= start))
        return null;
    return Math.floor((now - start) / 1000000);
}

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
