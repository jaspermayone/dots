// Hyprland workspaces. Click one to switch to it.
import QtQuick
import Quickshell.Hyprland
import ".."

Row {
    spacing: 4

    Repeater {
        model: Hyprland.workspaces

        Rectangle {
            id: ws
            required property HyprlandWorkspace modelData
            // Negative ids are special workspaces (scratchpads).
            visible: modelData.id > 0
            width: 24
            height: 20
            radius: 6
            color: modelData.focused ? Theme.base0D : (modelData.urgent ? Theme.base08 : Theme.base02)

            Label {
                anchors.centerIn: parent
                text: ws.modelData.name
                color: ws.modelData.focused ? Theme.base00 : Theme.base05
            }

            MouseArea {
                anchors.fill: parent
                onClicked: ws.modelData.activate()
            }
        }
    }
}
