pragma Singleton
import QtQuick
import RoninHub.Core

// RoninHub's palette and type, from the approved mockups: dark, or light when the desktop is in
// light mode (DesktopSettings.mode, followed live). Every colour the pages use is here.
// Contrast, both palettes: body and small text >= 4.5:1 on bg, card and inner; the red accent
// >= 3:1 on them; white on the accent (a primary button) >= 4.5:1 (tst_ui checks it).
QtObject {
    readonly property bool light: DesktopSettings.mode === "light"

    readonly property color side: light ? "#efeff1" : "#0c0c0c"
    readonly property color bg: light ? "#f7f7f8" : "#111111"
    readonly property color card: light ? "#ffffff" : "#171717"
    readonly property color inner: light ? "#f0f0f2" : "#1d1d1d"
    readonly property color hover: light ? "#e9e9ec" : "#242424"
    readonly property color line: light ? "#e4e4e7" : "#262626"
    readonly property color line2: light ? "#d6d6db" : "#2e2e2e"
    readonly property color text: light ? "#141414" : "#f5f5f5"
    readonly property color muted: light ? "#595959" : "#a1a1a1"
    readonly property color meta: light ? "#666666" : "#8f8f8f"
    readonly property color accent: light ? "#d0101a" : "#e6121a"
    readonly property color accentDown: light ? "#a80c13" : "#c50f16"   // a pressed red button
    readonly property color accentText: light ? "#b50d15" : "#ff8a8f"
    readonly property color accentTint: light ? "#fbe4e5" : "#3a1214"
    readonly property color textOnAccent: "#ffffff"                        // on the accent and on letter tiles
    readonly property color ok: light ? "#137a3a" : "#4ade80"
    readonly property color okTint: light ? "#dcf3e3" : "#13301f"
    readonly property color warn: light ? "#8a5a00" : "#fbbf24"
    readonly property color warnTint: light ? "#fbf0d2" : "#33280f"
    readonly property color warnLine: light ? "#e3c26b" : "#5a4512"    // a card's border that asks for a restart

    // hovered and pressed surfaces
    readonly property color pressed: light ? "#ececef" : "#1b1b1b"
    readonly property color cardHover: light ? "#f4f4f6" : "#1b1b1b"
    readonly property color rowHover: light ? "#f2f2f4" : "#1c1c1c"
    readonly property color navHover: light ? "#e9e9ec" : "#181818"
    readonly property color controlHover: light ? "#e9e9ec" : "#202020"
    readonly property color buttonHover: light ? "#dedee2" : "#2a2a2a"
    readonly property color lineHover: light ? "#c6c6cb" : "#3a3a3a"
    readonly property color toggleOff: light ? "#d0d0d5" : "#2f2f2f"
    readonly property color toggleOffHover: light ? "#c2c2c8" : "#3a3a3a"
    readonly property color knobOff: light ? "#ffffff" : "#cfcfcf"

    // the Discover banner
    readonly property color heroFrom: light ? "#fbe9ea" : "#1c0c0e"
    readonly property color heroMid: light ? "#f6f6f8" : "#141416"
    readonly property color heroTo: light ? "#f0f0f3" : "#0e0e10"

    // graphics card makers' tiles (Drivers)
    readonly property color nvidiaTint: light ? "#e6f3d3" : "#13230f"
    readonly property color nvidiaText: light ? "#3f6b00" : "#76b900"
    readonly property color amdTint: light ? "#fde7e8" : "#2a1012"
    readonly property color amdText: light ? "#c4161c" : "#ff5a5f"
    readonly property color intelTint: light ? "#e1eefb" : "#0f1c2a"
    readonly property color intelText: light ? "#1d63b0" : "#4aa8ff"

    // the light and dark mode cards (Desktop) show those modes, whatever RoninHub's own
    readonly property color previewDark: "#0b0b0b"
    readonly property color previewDarkWindow: "#262626"
    readonly property color previewLight: "#e9e9e9"
    readonly property color previewLightWindow: "#ffffff"

    // screenshots, and the full-size viewer over them: dark in both modes
    readonly property color shotBg: "#000000"
    readonly property color scrim: "#99000000"
    readonly property color viewerButton: "#b30a0a0b"
    readonly property color viewerButtonHover: "#d90a0a0b"
    readonly property color viewerLine: "#26ffffff"
    readonly property color viewerText: "#ffffff"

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
