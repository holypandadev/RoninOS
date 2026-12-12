pragma Singleton
import QtQuick

// RoninHub's palette and type, from the approved mockups.
QtObject {
    readonly property color side: "#0c0c0c"
    readonly property color bg: "#111111"
    readonly property color card: "#171717"
    readonly property color inner: "#1d1d1d"
    readonly property color hover: "#242424"
    readonly property color line: "#262626"
    readonly property color line2: "#2e2e2e"
    readonly property color text: "#f5f5f5"
    readonly property color muted: "#a1a1a1"
    readonly property color meta: "#8f8f8f"
    readonly property color accent: "#e6121a"
    readonly property color accentText: "#ff8a8f"
    readonly property color accentTint: "#3a1214"
    readonly property color ok: "#4ade80"
    readonly property color okTint: "#13301f"
    readonly property color warn: "#fbbf24"
    readonly property color warnTint: "#33280f"
    readonly property string font: "Inter"
    readonly property int radius: 16
    readonly property int sidebarWidth: 248
    readonly property int railWidth: 72  // the sidebar below 960 px: icons only

    // Letter tiles for apps without an icon: a steady colour per app.
    readonly property var tileColors: ["#c3381f", "#2a4b7c", "#4f5bd5", "#6a3fa0", "#2f8a7a", "#b8621b", "#3d7a3a", "#8a2f5a", "#46607a", "#7a5a2f"]
    function tileColor(id) {
        let h = 0
        for (let i = 0; i < id.length; ++i)
            h = (h * 31 + id.charCodeAt(i)) % 9973
        return tileColors[h % tileColors.length]
    }
    function size(bytes) {
        if (bytes <= 0) return ""
        if (bytes >= 1e9) return (bytes / 1e9).toFixed(1) + " GB"
        if (bytes >= 1e6) return Math.round(bytes / 1e6) + " MB"
        return Math.max(1, Math.round(bytes / 1e3)) + " KB"
    }
}
