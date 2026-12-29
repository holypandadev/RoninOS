// The button of Plasma's application menu shows RoninOS's logo. Plasma runs each file of this folder once for each
// person, and here an icon somebody chose is left alone, and so is a button somebody left with none (it reads as "").
// Kubuntu puts its own the same way.
const menus = ["org.kde.plasma.kickoff", "org.kde.plasma.kicker", "org.kde.plasma.kickerdash"];
for (const place of panels().concat(desktops())) {
    for (const widget of place.widgets()) {
        if (!menus.includes(widget.type))
            continue;
        widget.currentConfigGroup = ["General"];
        if (["not chosen", "start-here-kde", "start-here-kde-symbolic"].includes(String(widget.readConfig("icon", "not chosen"))))
            widget.writeConfig("icon", "roninos-logo");
    }
}
