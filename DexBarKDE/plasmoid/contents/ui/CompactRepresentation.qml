import QtQuick
import QtQuick.Layouts
import org.kde.plasma.components 3.0 as PlasmaComponents3
import org.kde.plasma.plasmoid
import "../code/dexcom.js" as Dexcom
import org.kde.kirigami 2.20 as Kirigami

// Compact view: shown in the panel. Displays "94 → +3" in glucose color,
// or a spinner while loading, or "--" on error/disconnect.
MouseArea {
    id: root

    required property PlasmoidItem plasmoidItem

    // Provided by main.qml via compactRepresentation binding
    property var reading: null          // { value, trend, trendRate, timestampMs }
    property string delta: ""           // pre-formatted delta string e.g. "+3"
    property bool loading: false
    property bool hasError: false
    property bool useMmol: false

    property int _staleTick: 0
    readonly property bool isStale: _staleTick >= 0 && reading !== null && Dexcom.isStale(reading.timestampMs)

    Timer {
        interval: 30000
        repeat: true
        running: root.reading !== null
        onTriggered: root._staleTick++
    }

    Layout.minimumWidth: label.implicitWidth + Kirigami.Units.largeSpacing * 2
    Layout.preferredWidth: Layout.minimumWidth

    property bool wasExpanded: false
    onPressed: wasExpanded = plasmoidItem.expanded
    onClicked: plasmoidItem.expanded = !wasExpanded

    PlasmaComponents3.BusyIndicator {
        id: busyIndicator
        anchors.centerIn: parent
        running: root.loading && root.reading === null
        visible: running
        width: Math.min(parent.width, parent.height) * 0.8
        height: width
    }

    PlasmaComponents3.Label {
        id: label
        anchors.centerIn: parent
        visible: !busyIndicator.visible
        text: {
            if (root.reading === null) return root.hasError ? "⚠ --" : "--"
            var val = root.useMmol
                ? (root.reading.value / 18.0).toFixed(1)
                : String(root.reading.value)
            var arrow = _trendArrow(root.reading.trend)
            var parts = val + " " + arrow
            if (root.delta !== "") parts += " " + root.delta
            if (root.isStale || root.hasError) parts = "⚠ " + parts
            return parts
        }
        color: (root.reading !== null && !root.isStale && !root.hasError) ? _glucoseColor(root.reading.value) : Kirigami.Theme.disabledTextColor
        font.bold: true
        font.pointSize: Math.max(8, Kirigami.Theme.defaultFont.pointSize)
    }

    // ── Inline helpers ──

    function _trendArrow(trend) {
        var map = {
            "DoubleUp": "⇈", "SingleUp": "↑", "FortyFiveUp": "↗",
            "Flat": "→", "FortyFiveDown": "↘", "SingleDown": "↓",
            "DoubleDown": "⇊"
        }
        return map[trend] || "?"
    }

    function _glucoseColor(mgdl) {
        return Dexcom.glucoseColor(mgdl, {
            urgentLow:  Plasmoid.configuration.alertUrgentLowMgdl,
            low:        Plasmoid.configuration.alertLowMgdl,
            high:       Plasmoid.configuration.alertHighMgdl,
            urgentHigh: Plasmoid.configuration.alertUrgentHighMgdl
        })
    }
}
