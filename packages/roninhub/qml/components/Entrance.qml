import QtQuick
import RoninHub

// A page's sections come in one after another when it opens: they fade in and rise a little.
// Nothing moves with the desktop's animations off.
Item {
    id: root
    required property Item page       // the page, for when it shows
    required property Item column     // its sections
    visible: false
    property real t: 1e6
    readonly property int step: 35
    readonly property int length: 320

    function ease(p) { return 1 - Math.pow(1 - Math.max(0, Math.min(1, p)), 4) }
    onTChanged: {
        const sections = column.children
        for (let i = 0, n = 0; i < sections.length; ++i) {
            if (sections[i].height <= 0 || !sections[i].visible)
                continue
            sections[i].opacity = ease((t - Math.min(n++, 8) * step) / length)
        }
        rise.y = 10 * (1 - ease(t / length))
    }
    function play() {
        run.stop()
        if (!Theme.motion || !page.visible) {
            t = 1e6
            return
        }
        t = 0
        run.start()
    }
    Translate { id: rise }
    Component.onCompleted: { column.transform = [rise]; play() }
    Connections { target: root.page; function onVisibleChanged() { root.play() } }
    NumberAnimation {
        id: run
        target: root; property: "t"
        from: 0; to: root.length + 8 * root.step; duration: to
        onFinished: root.t = 1e6
    }
}
