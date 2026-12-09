import QtQuick

// The RoninOS logo (the 3D one, components/logo-3d.png), fitted in a size x size square.
Item {
    id: root
    property real size: 26
    width: size
    height: size
    Image {
        anchors.fill: parent
        source: "logo-3d.png"
        fillMode: Image.PreserveAspectFit
        smooth: true
        mipmap: true
    }
}
