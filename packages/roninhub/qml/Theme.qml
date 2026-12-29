pragma Singleton
import QtQuick
import RoninHub.Core

// RoninHub's palette and type, from the approved mockups (frames, 2026-12-23): dark, or light when the desktop is in
// light mode (DesktopSettings.mode, or what another desktop says; followed live). Every colour the pages use is here.
// Contrast, both palettes: body and small text >= 4.5:1 on bg, card and inner; the red accent
// >= 3:1 on them; white on the accent, and a main button's label, >= 4.5:1 (tst_ui checks it).
QtObject {
    readonly property bool light: DesktopSettings.here ? DesktopSettings.mode === "light"
                                                        : Application.styleHints.colorScheme === Qt.ColorScheme.Light

    readonly property color side: light ? "#efeff1" : "#0c0c0c"
    readonly property color bg: light ? "#f7f7f8" : "#111111"
    readonly property color card: light ? "#ececef" : "#1c1c1c"    // a frame's tray: titles, menus, dialogs
    readonly property color inner: light ? "#ffffff" : "#131313"   // the panel inside it: rows
    readonly property color hover: light ? "#e4e4e8" : "#242424"
    readonly property color line: light ? "#dcdce0" : "#2a2a2a"
    readonly property color line2: light ? "#cfcfd5" : "#363636"
    readonly property color text: light ? "#141414" : "#f5f5f5"
    readonly property color muted: light ? "#595959" : "#a1a1a1"
    readonly property color meta: light ? "#666666" : "#8f8f8f"
    readonly property color accent: light ? "#d0101a" : "#e6121a"
    readonly property color accentText: light ? "#b50d15" : "#ff8a8f"
    readonly property color accentTint: light ? "#fbe4e5" : "#3a1214"
    readonly property color textOnAccent: "#ffffff"                        // on the accent and on letter tiles
    readonly property color ok: light ? "#137a3a" : "#4ade80"
    readonly property color okTint: light ? "#dcf3e3" : "#13301f"
    readonly property color warn: light ? "#8a5a00" : "#fbbf24"
    readonly property color warnTint: light ? "#fbf0d2" : "#33280f"
    readonly property color warnLine: light ? "#e3c26b" : "#5a4512"    // a card's border that asks for a restart

    // hovered and pressed surfaces
    readonly property color rowHover: light ? "#f4f4f6" : "#1c1c1c"
    readonly property color toggleOff: light ? "#cfcfd5" : "#333333"
    readonly property color toggleOffHover: light ? "#c2c2c8" : "#3e3e3e"
    readonly property color knobOff: light ? "#ffffff" : "#cfcfcf"

    // buttons: the main one is white on dark and black on light; red stays for switches, choices and progress
    readonly property color main: light ? "#141414" : "#f5f5f5"
    readonly property color mainHover: light ? "#333333" : "#dcdcdc"
    readonly property color textOnMain: light ? "#ffffff" : "#141414"
    readonly property color control: light ? "#e6e6ea" : "#262626"
    readonly property color controlHover: light ? "#dadadf" : "#303030"

    // With Animations off (Desktop) nothing slides or fades in RoninHub either.
    readonly property bool motion: DesktopSettings.animations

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

    // the full-size viewer of screenshots: dark in both modes
    readonly property color scrim: "#99000000"
    readonly property color viewerButton: "#b30a0a0b"
    readonly property color viewerButtonHover: "#d90a0a0b"
    readonly property color viewerLine: "#26ffffff"
    readonly property color viewerText: "#ffffff"

    readonly property string font: "Inter"
    readonly property int radius: 16        // a frame
    readonly property int innerRadius: 12   // the panel in it
    readonly property int controlRadius: 9  // buttons, boxes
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
