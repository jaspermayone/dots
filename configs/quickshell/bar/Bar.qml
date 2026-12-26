// The top bar, one per screen: workspaces | clock | audio, network, battery.
import QtQuick
import QtQuick.Layouts
import Quickshell
import ".."

Scope {
    Variants {
        model: Quickshell.screens

        PanelWindow {
            required property var modelData
            screen: modelData

            anchors {
                top: true
                left: true
                right: true
            }
            implicitHeight: 30
            color: Theme.base00

            Workspaces {
                anchors.left: parent.left
                anchors.leftMargin: 8
                anchors.verticalCenter: parent.verticalCenter
            }

            Clock {
                anchors.centerIn: parent
            }

            RowLayout {
                anchors.right: parent.right
                anchors.rightMargin: 10
                anchors.verticalCenter: parent.verticalCenter
                spacing: 14

                Audio {}
                Network {}
                Battery {}
            }
        }
    }
}
