// Stylix palette as a singleton: Theme.base00 ... Theme.base0F, plus fonts.
// Base16 roles: base00 background, base05 text, base0D accent, base08 alert.
pragma Singleton

import QtQuick
import Quickshell
import Quickshell.Io

Singleton {
    id: root

    readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || (Quickshell.env("HOME") + "/.config")
    property var palette: ({})

    // Fallbacks are Darkmoss, luna's dark scheme, so the shell still draws
    // if the file is missing.
    readonly property color base00: palette.base00 ?? "#171e1f"
    readonly property color base01: palette.base01 ?? "#252c2d"
    readonly property color base02: palette.base02 ?? "#373c3d"
    readonly property color base03: palette.base03 ?? "#555e5f"
    readonly property color base04: palette.base04 ?? "#818f80"
    readonly property color base05: palette.base05 ?? "#c7c7a5"
    readonly property color base06: palette.base06 ?? "#e3e3c8"
    readonly property color base07: palette.base07 ?? "#e1eaef"
    readonly property color base08: palette.base08 ?? "#ff4658"
    readonly property color base09: palette.base09 ?? "#e6db74"
    readonly property color base0A: palette.base0A ?? "#fdb11f"
    readonly property color base0B: palette.base0B ?? "#499180"
    readonly property color base0C: palette.base0C ?? "#66d9ef"
    readonly property color base0D: palette.base0D ?? "#498091"
    readonly property color base0E: palette.base0E ?? "#9bc0c8"
    readonly property color base0F: palette.base0F ?? "#d27b53"

    readonly property string fontSans: palette.fontSans ?? "Inter"
    readonly property string fontMono: palette.fontMono ?? "JetBrainsMono Nerd Font"
    readonly property int fontSize: palette.fontSize ?? 11

    FileView {
        path: root.configHome + "/quickshell-theme/colors.json"
        watchChanges: true
        onFileChanged: reload()
        onLoaded: root.palette = JSON.parse(text())
    }
}
