// Default output volume. Scroll to change it, click to mute.
import QtQuick
import Quickshell.Services.Pipewire
import ".."

Label {
    id: root
    readonly property var sink: Pipewire.defaultAudioSink
    readonly property bool ready: sink !== null && sink.audio !== null

    // Pipewire only fills in node properties for objects that are tracked.
    PwObjectTracker {
        objects: [Pipewire.defaultAudioSink]
    }

    text: !ready ? "󰝟" : (sink.audio.muted ? "󰝟 muted" : "󰕾 " + Math.round(sink.audio.volume * 100) + "%")

    MouseArea {
        anchors.fill: parent
        onClicked: if (root.ready) root.sink.audio.muted = !root.sink.audio.muted
        onWheel: wheel => {
            if (!root.ready)
                return;
            const step = wheel.angleDelta.y > 0 ? 0.05 : -0.05;
            root.sink.audio.volume = Math.max(0, Math.min(1.5, root.sink.audio.volume + step));
        }
    }
}
