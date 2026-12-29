// The shell's own code for a click on a notice: node notice-click-test.js <NotificationActions.qml> <NotificationPopup.qml> <NotificationService.qml> <NotificationKeyboardController.qml> <Center/NotificationCard.qml>
const fs = require("fs");
const [actionsQml, popupQml, serviceQml, keysQml, cardQml] = process.argv.slice(2).map(f => fs.readFileSync(f, "utf8"));
function block(src, start) {   // from the line that starts it to its closing brace
    const at = src.indexOf(start);
    if (at < 0) throw new Error("not found: " + start);
    let i = src.indexOf("{", at + start.length - 1), depth = 0, from = i;
    for (; i < src.length; i++) {
        if (src[i] === "{") depth++;
        if (src[i] === "}" && --depth === 0) return src.slice(from, i + 1);
    }
    throw new Error("no end: " + start);
}
function click(keys, canExpand) {
    const said = [];
    const NotificationService = { dismissNotification: () => said.push("gone") };
    const data = { actions: keys.map(k => ({ identifier: k, invoke: () => said.push(k) })) };
    const popupActions = { defaultAction: new Function("notification", block(actionsQml, "function defaultAction(notification) {")) };
    const win = { notificationData: data, exiting: false, bodyClickInvokesAction: false, descriptionExpanded: false, dismissPopupReliably: () => said.push("closed") };
    win.invokeDefaultAction = new Function("popupActions", "notificationData", "NotificationService", block(popupQml, "function invokeDefaultAction() {"))
        .bind(null, popupActions, data, NotificationService);
    new Function("win", "canExpand", "NotificationService", block(popupQml, "onBodyClicked: {"))(win, canExpand, NotificationService);
    if (win.descriptionExpanded) said.push("opened");
    return said.join(" ") || "nothing";
}
function last(keys) {
    const said = [];
    const notifications = [{ actions: keys.map(k => ({ identifier: k, invoke: () => said.push(k) })) }];
    new Function("notifications", "dismissNotification", block(serviceQml, "function invokeLastNotification() {"))(notifications, () => {});
    return said.join(" ") || "nothing";
}
function enter(keys) {   // in the notification centre
    const said = [];
    const NotificationService = { groupedNotifications: [{ latestNotification: { actions: keys.map(k => ({ identifier: k })) } }] };
    new Function("targetItem", "NotificationService", "executeAction", block(keysQml, "function handleEnterKey() {"))(
        () => ({ type: "group", groupIndex: 0 }), NotificationService, i => said.push(keys[i]));
    return said.join(" ") || "nothing";
}
function centre(keys) {   // a click on one in the notification centre
    const said = [];
    const defaultAction = new Function("notification", block(actionsQml, "function defaultAction(notification) {"));
    new Function("groupCount", "root", "contextActions", "notificationData", block(cardQml, "onBodyClicked: {"))(
        1, { invokeAction: a => a && said.push(a.identifier) }, { defaultAction }, { actions: keys.map(k => ({ identifier: k })) });
    return said.join(" ") || "nothing";
}
console.log("log out anyway, stay: " + click(["go", "stay"], false));
console.log("one button: " + click(["restart"], false));
console.log("its own answer to a click: " + click(["other", "default"], false));
console.log("no buttons: " + click([], false));
console.log("a cut text: " + click(["go", "stay"], true));
console.log("by keyboard, log out anyway, stay: " + last(["go", "stay"]));
console.log("by keyboard, its own answer: " + last(["other", "default"]));
console.log("Enter, log out anyway, stay: " + enter(["go", "stay"]));
console.log("Enter, its own answer: " + enter(["other", "default"]));
console.log("in the centre, log out anyway, stay: " + centre(["go", "stay"]));
console.log("in the centre, its own answer: " + centre(["other", "default"]));
