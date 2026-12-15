.pragma library
// RoninOS: what the bar's updates icon shows, from RoninHub's updates.json (see roninos-SystemUpdate.qml).
// Kept apart from the widget so tests/dms.bats can run it under node.

// RoninHub checks at login and every 4 hours; a state older than a day was refreshed by nothing
// (no internet, or no system bus), so it no longer says "up to date".
var staleSeconds = 24 * 60 * 60;

function barState(text, nowSeconds) {
    var s = {};
    try {
        s = JSON.parse(text) || {};
    } catch (e) {
        s = {};
    }
    var checked = parseInt(s.checked) || 0;
    var failed = s.failed === true;
    var old = checked <= 0 || nowSeconds - checked > staleSeconds;
    return {
        count: Math.max(0, parseInt(s.count) || 0),
        restart: s.restart === true,
        // a check that failed, or none for too long (or ever): a problem, never a tick
        problem: failed || old
    };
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
    return state.problem ? "sync_problem" : "check_circle";
}
