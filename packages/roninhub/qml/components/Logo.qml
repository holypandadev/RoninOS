import QtQuick

// The RoninOS logo (the 3D one; logo-3d-large.png is the same at the size roninos-branding has it), fitted in a size x size square.
Item {
    id: root
    property real size: 26
    width: size
    height: size
    Image {
        anchors.fill: parent
        source: root.size > 60 ? "logo-3d-large.png" : "logo-3d.png"
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
    }
}
