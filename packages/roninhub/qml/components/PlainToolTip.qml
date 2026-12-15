import QtQuick
import QtQuick.Controls.Basic

// A tooltip whose text is never read as markup: it can hold names from outside (an app's own name).
ToolTip {
    id: tip
    contentItem: Text {
        text: tip.text
        textFormat: Text.PlainText
        wrapMode: Text.Wrap
        font: tip.font
        color: tip.palette.toolTipText
    }
}
