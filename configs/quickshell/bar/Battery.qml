// Laptop battery from UPower. Hidden on machines without one.
import QtQuick
import Quickshell.Services.UPower
import ".."

Label {
    readonly property var dev: UPower.displayDevice
    readonly property int pct: Math.round(dev.percentage * 100)
    readonly property bool charging: dev.state === UPowerDeviceState.Charging

    visible: dev.isLaptopBattery
    text: (charging ? "󰂄 " : "󰁹 ") + pct + "%"
    color: (!charging && pct <= 10) ? Theme.base08 : Theme.base05
}
