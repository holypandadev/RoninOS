// lock-message-test.js <LockAuthWidget.qml>: what the lock screen says under the password
const src = require("fs").readFileSync(process.argv[2], "utf8");
const i = src.indexOf("    function currentAuthFeedbackText() {"), j = src.indexOf("\n    }\n", i);
if (i < 0 || j < 0) throw new Error("no currentAuthFeedbackText");
const say = (what, open, pamState, pam) => {
    const s = { dots: false, ring: false, pamState, SettingsData: { maxFprintTries: 3 }, I18n: { tr: t => t }, SessionService: { roninosStillOpen: open },
        pam: { u2fState: "", u2fPending: false, lockMessage: "", fprint: { status: "ready", tries: 1 }, fprintState: "", ...pam } };
    console.log(`${what}: ${new Function("s", `with (s) { ${src.slice(i, j + 6)}\n return currentAuthFeedbackText(); }`)(s)}`);
};
say("nothing", "", "");
say("an app stays open", "Writer", "");
say("wrong password", "", "fail");
say("wrong password, an app stays open", "Writer", "fail");
say("too many, an app stays open", "Writer", "max");
say("the account is locked, an app stays open", "Writer", "", { lockMessage: "The account is locked due to 3 failed logins." });
