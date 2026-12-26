// luna's Quickshell config. Entry point: `qs` reads this file.
//
// The colors come from Stylix: home-manager writes the palette to
// ~/.config/quickshell-theme/colors.json on every rebuild, and Theme.qml
// watches that file. This directory is linked straight from the infra
// checkout, so edits here reload live without a rebuild.
//
// Grow it piece by piece. When the bar covers what waybar does, set
// jsp.desktop.bar = "quickshell" in nix/hosts/luna/configuration.nix.
import Quickshell
import "bar"

ShellRoot {
    Bar {}
}
