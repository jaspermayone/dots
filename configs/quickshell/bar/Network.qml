// The connected Wi-Fi network's name, or "wired", or "offline".
import QtQuick
import Quickshell.Networking
import ".."

Label {
    readonly property var devices: Networking.devices.values
    readonly property var wifi: devices.find(d => d.type === DeviceType.Wifi && d.connected)
    readonly property var wired: devices.find(d => d.type === DeviceType.Wired && d.connected)
    readonly property var network: wifi ? wifi.networks.values.find(n => n.connected) : null

    text: network ? "󰖩 " + network.name : (wired ? "󰈀 wired" : "󰖪 offline")
    color: (network || wired) ? Theme.base05 : Theme.base03
}
