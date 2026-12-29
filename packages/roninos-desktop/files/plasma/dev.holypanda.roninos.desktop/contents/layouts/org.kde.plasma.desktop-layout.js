// Plasma's own panel, as in Debian's look
loadTemplate("org.kde.plasma.desktop.defaultPanel")

for (const desktop of desktopsForActivity(currentActivity()))
    desktop.wallpaperPlugin = "org.kde.image";
