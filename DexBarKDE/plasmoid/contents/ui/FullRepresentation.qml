import QtQuick
import QtQuick.Layouts
import QtQuick.Controls as QQC2
import org.kde.plasma.components 3.0 as PlasmaComponents3
import org.kde.plasma.extras 2.0 as PlasmaExtras
import org.kde.kirigami 2.20 as Kirigami
import org.kde.plasma.plasmoid
import "../code/dexcom.js" as Dexcom

PlasmaExtras.Representation {
    id: root

    property var reading: null
    property var history: []
    property string errorMessage: ""
    property bool isLoading: false
    property bool isConnected: false
    property bool useMmol: Plasmoid.configuration.useMmol
    property var lastRefreshMs: 0
    property var nextRefreshMs: 0
    property string updateState: "idle"
    property string updateVersion: ""
    property string updateMessage: ""
    property bool popupShown: false

    // Catch up at once on opening; the tick timer is stopped while hidden
    onPopupShownChanged: {
        if (!popupShown) return
        _tick++
        chartNowMs = Date.now()
    }

    signal loginRequested(string username, string password, string region)
    signal refreshRequested()
    signal disconnectRequested()
    signal installUpdateRequested()
    signal restartPlasmaRequested()

    // Don't leave a password typed in the popup behind once it has been used
    onIsConnectedChanged: {
        if (isConnected) passwordInput.text = Qt.binding(function() { return Plasmoid.configuration.password })
    }

    // Back to the saved configuration, which is empty if nothing was saved
    function _resetLoginFields() {
        usernameInput.text = Qt.binding(function() { return Plasmoid.configuration.username })
        passwordInput.text = Qt.binding(function() { return Plasmoid.configuration.password })
    }

    implicitWidth: Kirigami.Units.gridUnit * 16
    implicitHeight: contentColumn.implicitHeight + Kirigami.Units.largeSpacing * 2

    // Selected chart range in hours
    property int chartRangeHours: 3
    property int _tick: 0  // incremented by tickTimer to force countdown re-evaluation
    property int statsRangeDays: 7  // selected day range for TIR/GMI stats
    property double chartNowMs: Date.now()  // right-hand edge of the chart's time window

    header: PlasmaExtras.PlasmoidHeading {
        RowLayout {
            anchors.fill: parent
            PlasmaComponents3.Label {
                text: "DexBar"
                font.bold: true
            }
            Item { Layout.fillWidth: true }
            // Refresh countdown
            PlasmaComponents3.Label {
                visible: root.isConnected && root.nextRefreshMs > 0
                font.pointSize: Kirigami.Theme.smallFont.pointSize
                opacity: 0.6
                text: {
                    void root._tick  // reference to force re-evaluation each second
                    if (root.nextRefreshMs <= 0) return ""
                    var secs = Math.max(0, Math.round((root.nextRefreshMs - Date.now()) / 1000))
                    if (secs > 60) return "Next: " + Math.floor(secs / 60) + "m " + (secs % 60) + "s"
                    return "Next: " + secs + "s"
                }
            }
        }
    }

    // Tick timer to update countdown every second
    Timer {
        id: tickTimer
        interval: 1000
        repeat: true
        running: root.popupShown && (root.isConnected || root.reading !== null)
        onTriggered: {
            root._tick++
            // Keep the chart window moving even when no new readings arrive
            if (root._tick % 60 === 0) root.chartNowMs = Date.now()
        }
    }

    ColumnLayout {
        id: contentColumn
        anchors {
            left: parent.left; right: parent.right
            top: parent.top
            margins: Kirigami.Units.smallSpacing
        }
        spacing: Kirigami.Units.smallSpacing

        // ── Update banner
        RowLayout {
            visible: root.updateState !== "idle"
            Layout.fillWidth: true
            spacing: Kirigami.Units.smallSpacing

            Kirigami.Icon {
                source: root.updateState === "failed" ? "dialog-warning" : "system-software-update"
                Layout.preferredWidth: Kirigami.Units.iconSizes.small
                Layout.preferredHeight: Kirigami.Units.iconSizes.small
            }

            PlasmaComponents3.Label {
                Layout.fillWidth: true
                wrapMode: Text.WordWrap
                font.pointSize: Kirigami.Theme.smallFont.pointSize
                color: root.updateState === "failed" ? Kirigami.Theme.negativeTextColor : Kirigami.Theme.textColor
                text: {
                    switch (root.updateState) {
                    case "available":  return "DexBar " + root.updateVersion + " is available"
                    case "installing": return "Installing " + root.updateVersion + "…"
                    case "installed":  return "Updated to " + root.updateVersion + ". Restart Plasma to use it."
                    case "failed":     return "Update failed: " + root.updateMessage
                    }
                    return ""
                }
            }

            PlasmaComponents3.Button {
                visible: root.updateState === "available" || root.updateState === "failed"
                text: root.updateState === "failed" ? "Retry" : "Install"
                icon.name: "download"
                onClicked: root.installUpdateRequested()
            }

            PlasmaComponents3.BusyIndicator {
                visible: root.updateState === "installing"
                running: visible
                Layout.preferredWidth: Kirigami.Units.iconSizes.small
                Layout.preferredHeight: Kirigami.Units.iconSizes.small
            }

            PlasmaComponents3.Button {
                visible: root.updateState === "installed"
                text: "Restart Plasma"
                icon.name: "view-refresh"
                onClicked: root.restartPlasmaRequested()
            }
        }

        // ── Error banner
        PlasmaComponents3.Label {
            visible: root.errorMessage !== ""
            text: root.errorMessage
            color: Kirigami.Theme.negativeTextColor
            wrapMode: Text.WordWrap
            Layout.fillWidth: true
        }

        // ── Login form (not connected)
        ColumnLayout {
            visible: !root.isConnected
            spacing: Kirigami.Units.smallSpacing
            Layout.fillWidth: true

            PlasmaComponents3.Label {
                text: "Connect to Dexcom Share"
                font.bold: true
            }

            PlasmaComponents3.TextField {
                id: usernameInput
                Layout.fillWidth: true
                placeholderText: "Username"
                text: Plasmoid.configuration.username
            }

            PlasmaComponents3.TextField {
                id: passwordInput
                Layout.fillWidth: true
                placeholderText: "Password"
                echoMode: TextInput.Password
                text: Plasmoid.configuration.password
                Keys.onReturnPressed: root._doLogin()
            }

            PlasmaComponents3.Button {
                Layout.fillWidth: true
                text: root.isLoading ? "Connecting…" : "Connect"
                enabled: !root.isLoading && usernameInput.text !== "" && passwordInput.text !== ""
                icon.name: "network-connect"
                onClicked: root._doLogin()
            }
        }

        // ── Connected: glucose display
        ColumnLayout {
            visible: root.isConnected
            spacing: Kirigami.Units.smallSpacing
            Layout.fillWidth: true

            // ── Big value row
            RowLayout {
                Layout.alignment: Qt.AlignHCenter
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents3.Label {
                    text: root.reading !== null ? root._displayValue(root.reading.value) : "--"
                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 2.5
                    font.bold: true
                    color: root.reading !== null ? root._glucoseColor(root.reading.value) : Kirigami.Theme.disabledTextColor
                }

                PlasmaComponents3.Label {
                    text: root.reading !== null ? root._trendArrow(root.reading.trend) : ""
                    font.pointSize: Kirigami.Theme.defaultFont.pointSize * 1.8
                    color: root.reading !== null ? root._glucoseColor(root.reading.value) : Kirigami.Theme.disabledTextColor
                }

                PlasmaComponents3.Label {
                    text: {
                        void root._tick  // re-evaluate as time passes
                        if (root.reading === null) return ""
                        var unit = root.useMmol ? "mmol/L" : "mg/dL"
                        var desc = root._trendDescription(root.reading.trend)
                        var age = root._ageText(root.reading.timestampMs)
                        return unit + "\n" + desc + " · " + age
                    }
                    opacity: 0.6
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }
            }

            // Stale warning
            PlasmaComponents3.Label {
                visible: root._tick >= 0 && root.reading !== null && Dexcom.isStale(root.reading.timestampMs)
                text: "Data is stale — check your receiver"
                color: Kirigami.Theme.negativeTextColor
                font.pointSize: Kirigami.Theme.smallFont.pointSize
                Layout.alignment: Qt.AlignHCenter
            }

            // ── Range selector buttons
            RowLayout {
                Layout.fillWidth: true
                spacing: Kirigami.Units.smallSpacing

                PlasmaComponents3.Label {
                    text: "Range"
                    font.bold: true
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }

                Repeater {
                    model: [3, 6, 12, 24]
                    PlasmaComponents3.Button {
                        required property int modelData
                        text: modelData + "h"
                        checked: root.chartRangeHours === modelData
                        checkable: true
                        onClicked: { root.chartRangeHours = modelData; root.chartNowMs = Date.now(); chart.requestPaint() }
                        Layout.fillWidth: true
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                }
            }

            // ── Chart with axes
            Item {
                Layout.fillWidth: true
                height: 180
                visible: root.history.length > 1

                // Y-axis labels
                Item {
                    id: yAxis
                    anchors { top: parent.top; bottom: parent.bottom; left: parent.left }
                    width: 28

                    Repeater {
                        model: root._yAxisLabels()
                        PlasmaComponents3.Label {
                            required property var modelData
                            text: modelData.label
                            font.pointSize: Kirigami.Theme.smallFont.pointSize - 1
                            opacity: 0.5
                            y: modelData.y - height / 2
                        }
                    }
                }

                // Chart canvas
                Canvas {
                    id: chart
                    anchors { top: parent.top; bottom: xAxisRow.top; left: yAxis.right; right: parent.right }

                    property var slice: []
                    property var xPositions: []
                    property var yPositions: []

                    function recalc() {
                        var rangeMs = root.chartRangeHours * 3600000
                        var startMs = root.chartNowMs - rangeMs
                        slice = root._chartHistory()
                        var minVal = 40, maxVal = root._chartMaxVal()
                        var pad = 6
                        var xs = [], ys = []
                        for (var i = 0; i < slice.length; i++) {
                            var frac = Math.min((slice[i].timestampMs - startMs) / rangeMs, 1)
                            xs.push(pad + frac * (width - pad * 2))
                            var clamped = Math.min(Math.max(slice[i].value, minVal), maxVal)
                            ys.push(height - pad - ((clamped - minVal) / (maxVal - minVal)) * (height - pad * 2))
                        }
                        xPositions = xs
                        yPositions = ys
                    }

                    onPaint: {
                        var ctx = getContext("2d")
                        ctx.clearRect(0, 0, width, height)
                        recalc()
                        if (slice.length === 0) return

                        var pad = 6
                        var minVal = 40, maxVal = root._chartMaxVal()
                        function yFor(v) {
                            var c = Math.min(Math.max(v, minVal), maxVal)
                            return height - pad - ((c - minVal) / (maxVal - minVal)) * (height - pad * 2)
                        }

                        // In-range band (the user's low–high thresholds)
                        ctx.fillStyle = Qt.rgba(0.2, 0.78, 0.35, 0.08)
                        var yHigh = yFor(Plasmoid.configuration.alertHighMgdl || 180)
                        var yLow = yFor(Plasmoid.configuration.alertLowMgdl || 70)
                        ctx.fillRect(pad, yHigh, width - pad * 2, yLow - yHigh)

                        // Threshold dashed lines
                        ctx.setLineDash([4, 4])
                        ctx.strokeStyle = Qt.rgba(1, 0.6, 0, 0.3)
                        ctx.lineWidth = 1
                        ctx.beginPath(); ctx.moveTo(pad, yHigh); ctx.lineTo(width - pad, yHigh); ctx.stroke()
                        ctx.beginPath(); ctx.moveTo(pad, yLow); ctx.lineTo(width - pad, yLow); ctx.stroke()
                        ctx.setLineDash([])

                        // Line
                        ctx.beginPath()
                        ctx.strokeStyle = root._glucoseColor(slice[slice.length - 1].value)
                        ctx.lineWidth = 2
                        ctx.lineJoin = "round"
                        for (var i = 0; i < xPositions.length; i++) {
                            if (i === 0 || Dexcom.isGap(slice[i - 1], slice[i])) ctx.moveTo(xPositions[i], yPositions[i])
                            else ctx.lineTo(xPositions[i], yPositions[i])
                        }
                        ctx.stroke()

                        // Dots
                        for (var j = 0; j < slice.length; j++) {
                            ctx.beginPath()
                            ctx.arc(xPositions[j], yPositions[j], 2.5, 0, Math.PI * 2)
                            ctx.fillStyle = root._glucoseColor(slice[j].value)
                            ctx.fill()
                        }
                    }

                    Connections {
                        target: root
                        function onHistoryChanged() { root.chartNowMs = Date.now(); chart.requestPaint() }
                        function onChartNowMsChanged() { chart.requestPaint() }
                    }

                    Connections {
                        target: Plasmoid.configuration
                        function onAlertLowMgdlChanged() { chart.requestPaint() }
                        function onAlertHighMgdlChanged() { chart.requestPaint() }
                    }
                }

                // Hover tooltip
                MouseArea {
                    id: chartMouse
                    anchors.fill: chart
                    hoverEnabled: true
                    property int hoveredIndex: -1

                    onPositionChanged: function(mouse) {
                        if (chart.xPositions.length === 0) { hoveredIndex = -1; return }
                        var closest = -1, closestDist = 999999
                        for (var i = 0; i < chart.xPositions.length; i++) {
                            var dist = Math.abs(mouse.x - chart.xPositions[i])
                            if (dist < closestDist) { closestDist = dist; closest = i }
                        }
                        hoveredIndex = closestDist < 20 ? closest : -1
                    }
                    onExited: hoveredIndex = -1
                }

                Rectangle {
                    id: tooltip
                    visible: chartMouse.hoveredIndex >= 0 && chartMouse.hoveredIndex < chart.slice.length
                    color: Kirigami.Theme.backgroundColor
                    border.color: Kirigami.Theme.textColor
                    border.width: 1
                    radius: 4
                    width: tooltipLabel.implicitWidth + Kirigami.Units.smallSpacing * 2
                    height: tooltipLabel.implicitHeight + Kirigami.Units.smallSpacing * 2
                    z: 10

                    x: {
                        if (!visible) return 0
                        var tx = yAxis.width + chart.xPositions[chartMouse.hoveredIndex] - width / 2
                        return Math.max(yAxis.width, Math.min(tx, parent.width - width))
                    }
                    y: {
                        if (!visible) return 0
                        var ty = chart.yPositions[chartMouse.hoveredIndex] - height - 6
                        return ty < 0 ? chart.yPositions[chartMouse.hoveredIndex] + 6 : ty
                    }

                    PlasmaComponents3.Label {
                        id: tooltipLabel
                        anchors.centerIn: parent
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                        text: {
                            if (chartMouse.hoveredIndex < 0 || chartMouse.hoveredIndex >= chart.slice.length) return ""
                            var r = chart.slice[chartMouse.hoveredIndex]
                            var val = root._displayValue(r.value)
                            var time = root._timeLabel(r.timestampMs)
                            return val + " " + root._trendArrow(r.trend) + " · " + time
                        }
                    }
                }

                // X-axis time labels
                Row {
                    id: xAxisRow
                    anchors { bottom: parent.bottom; left: yAxis.right; right: parent.right }
                    height: 14

                    Repeater {
                        model: root._xAxisLabels()
                        PlasmaComponents3.Label {
                            required property var modelData
                            text: modelData
                            font.pointSize: Kirigami.Theme.smallFont.pointSize - 1
                            opacity: 0.5
                            width: (xAxisRow.width) / root._xAxisLabels().length
                            horizontalAlignment: Text.AlignHCenter
                        }
                    }
                }
            }

            // ── Time in Range
            ColumnLayout {
                Layout.fillWidth: true
                spacing: 2
                visible: root.history.length > 0

                // Day range selector
                RowLayout {
                    Layout.fillWidth: true
                    spacing: Kirigami.Units.smallSpacing

                    Repeater {
                        model: [2, 7, 14, 30, 90]
                        PlasmaComponents3.Button {
                            required property int modelData
                            text: modelData + "d"
                            visible: modelData <= root._largestStatsRange()
                            checked: Math.min(root.statsRangeDays, root._largestStatsRange()) === modelData
                            checkable: true
                            onClicked: root.statsRangeDays = modelData
                            Layout.fillWidth: true
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                        }
                    }
                }

                PlasmaComponents3.Label {
                    Layout.alignment: Qt.AlignHCenter
                    text: "Time in Range: <font color='#34C759'>" + root._tirStats().inRangePct.toFixed(0) + "%</font>"
                    textFormat: Text.RichText
                    font.pointSize: Kirigami.Theme.smallFont.pointSize
                }

                // Colored bar
                Rectangle {
                    Layout.fillWidth: true
                    height: 8
                    radius: 4
                    color: "transparent"

                    Row {
                        anchors.fill: parent
                        Rectangle {
                            width: parent.width * root._tirStats().lowPct / 100
                            height: parent.height
                            color: "#FF3B30"
                            radius: width > 0 ? 4 : 0
                        }
                        Rectangle {
                            width: parent.width * root._tirStats().inRangePct / 100
                            height: parent.height
                            color: "#34C759"
                        }
                        Rectangle {
                            width: parent.width * root._tirStats().highPct / 100
                            height: parent.height
                            color: "#FFCC00"
                            radius: width > 0 ? 4 : 0
                        }
                    }
                }

                // Low / In Range / High percentages
                RowLayout {
                    Layout.fillWidth: true
                    PlasmaComponents3.Label {
                        text: "↓ " + root._tirStats().lowPct.toFixed(0) + "%"
                        color: "#FF3B30"
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents3.Label {
                        text: "✓ " + root._tirStats().inRangePct.toFixed(0) + "%"
                        color: "#34C759"
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                    Item { Layout.fillWidth: true }
                    PlasmaComponents3.Label {
                        text: "↑ " + root._tirStats().highPct.toFixed(0) + "%"
                        color: "#FFCC00"
                        font.pointSize: Kirigami.Theme.smallFont.pointSize
                    }
                }

                // GMI and data info
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 1

                    RowLayout {
                        Layout.alignment: Qt.AlignHCenter
                        spacing: Kirigami.Units.largeSpacing

                        PlasmaComponents3.Label {
                            visible: root._gmi() >= 0
                            text: "GMI " + root._gmi().toFixed(1) + "%"
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                            opacity: 0.7
                        }

                        PlasmaComponents3.Label {
                            visible: root._gmi() >= 0 && root._actualDataDays() < 13.5
                            text: "⚠"
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                        }

                        PlasmaComponents3.Label {
                            text: root._tirStats().count.toLocaleString() + " readings"
                            font.pointSize: Kirigami.Theme.smallFont.pointSize
                            opacity: 0.7
                        }
                    }

                    PlasmaComponents3.Label {
                        Layout.alignment: Qt.AlignHCenter
                        text: {
                            var stats = root._tirStats()
                            var days = root._actualDataDays()
                            var dayStr = days.toFixed(1) + "d of data"
                            if (days >= 13.5) return "Based on " + dayStr
                            return "Based on " + dayStr + " — 14d+ recommended"
                        }
                        font.pointSize: Kirigami.Theme.smallFont.pointSize - 1
                        opacity: 0.5
                    }
                }
            }

            // ── Actions
            RowLayout {
                Layout.fillWidth: true

                PlasmaComponents3.Button {
                    text: root.isLoading ? "Refreshing…" : "Refresh"
                    icon.name: "view-refresh"
                    enabled: !root.isLoading
                    onClicked: root.refreshRequested()
                }

                Item { Layout.fillWidth: true }

                PlasmaComponents3.Button {
                    text: "Disconnect"
                    icon.name: "network-disconnect"
                    onClicked: {
                        root._resetLoginFields()
                        root.disconnectRequested()
                    }
                }
            }
        }
    }

    // ── Helpers ──────────────────────────────────────────────────────────

    function _displayValue(mgdl) {
        return Dexcom.displayValue(mgdl, root.useMmol)
    }

    function _trendArrow(trend) {
        var map = {
            "DoubleUp": "⇈", "SingleUp": "↑", "FortyFiveUp": "↗",
            "Flat": "→", "FortyFiveDown": "↘", "SingleDown": "↓",
            "DoubleDown": "⇊"
        }
        return map[trend] || "?"
    }

    function _trendDescription(trend) {
        var map = {
            "DoubleUp": "rising quickly", "SingleUp": "rising",
            "FortyFiveUp": "rising slightly", "Flat": "steady",
            "FortyFiveDown": "falling slightly", "SingleDown": "falling",
            "DoubleDown": "falling quickly"
        }
        return map[trend] || "unknown"
    }

    function _glucoseColor(mgdl) {
        return Dexcom.glucoseColor(mgdl, {
            urgentLow:  Plasmoid.configuration.alertUrgentLowMgdl,
            low:        Plasmoid.configuration.alertLowMgdl,
            high:       Plasmoid.configuration.alertHighMgdl,
            urgentHigh: Plasmoid.configuration.alertUrgentHighMgdl
        })
    }

    function _minutesAgo(timestampMs) {
        return Math.round((Date.now() - timestampMs) / 60000)
    }

    function _ageText(timestampMs) {
        var mins = _minutesAgo(timestampMs)
        if (mins < 1) return "just now"
        if (mins === 1) return "1 min ago"
        return mins + " min ago"
    }

    function _timeLabel(timestampMs) {
        var d = new Date(timestampMs)
        var h = d.getHours()
        var m = d.getMinutes()
        var ampm = h >= 12 ? "PM" : "AM"
        h = h % 12
        if (h === 0) h = 12
        return h + ":" + (m < 10 ? "0" : "") + m + " " + ampm
    }

    // Readings inside the chart's time window, oldest-first. history is newest-first.
    function _chartHistory() {
        var startMs = root.chartNowMs - root.chartRangeHours * 3600000
        var count = 0
        while (count < root.history.length && root.history[count].timestampMs >= startMs) count++
        return root.history.slice(0, count).reverse()
    }

    // Times at the centre of four equal columns across the chart window
    function _xAxisLabels() {
        if (root.history.length < 2) return []
        var rangeMs = root.chartRangeHours * 3600000
        var startMs = root.chartNowMs - rangeMs
        var labels = []
        for (var i = 0; i < 4; i++) {
            labels.push(_timeLabel(startMs + (i + 0.5) / 4 * rangeMs))
        }
        return labels
    }

    // Top of the chart scale in mg/dL: 300, or higher to fit the readings in view
    function _chartMaxVal() {
        var hist = _chartHistory()
        var maxVal = 300
        for (var i = 0; i < hist.length; i++) maxVal = Math.max(maxVal, hist[i].value + 15)
        return maxVal
    }

    function _yAxisLabels() {
        var minVal = 40, maxVal = _chartMaxVal(), pad = 6
        var chartHeight = 180 - 14  // total item height minus x-axis row
        // Wider spacing on a taller scale so the labels don't overlap
        var ticks = maxVal > 300 ? [100, 200, 300] : [75, 100, 150, 200, 250]
        if (maxVal >= 400) ticks.push(400)
        var labels = []
        for (var i = 0; i < ticks.length; i++) {
            var v = ticks[i]
            var yNorm = (v - minVal) / (maxVal - minVal)
            var y = chartHeight - pad - yNorm * (chartHeight - pad * 2)
            labels.push({ label: root._displayValue(v), y: y })
        }
        return labels
    }

    // History isn't saved across restarts, so only offer ranges that would show more
    // data than the next shorter one
    function _largestStatsRange() {
        if (root.history.length === 0) return 2
        var spanDays = (Date.now() - root.history[root.history.length - 1].timestampMs) / (24 * 60 * 60 * 1000)
        var ranges = [2, 7, 14, 30, 90]
        var i = 0
        while (i < ranges.length - 1 && spanDays > ranges[i]) i++
        return ranges[i]
    }

    // Filter history to selected stats day range
    function _statsHistory() {
        if (root.history.length === 0) return []
        var cutoffMs = Date.now() - root.statsRangeDays * 24 * 60 * 60 * 1000
        var filtered = []
        for (var i = 0; i < root.history.length; i++) {
            if (root.history[i].timestampMs >= cutoffMs) filtered.push(root.history[i])
        }
        return filtered
    }

    // Time in Range stats from filtered history
    function _tirStats() {
        var hist = _statsHistory()
        if (hist.length === 0) return { lowPct: 0, inRangePct: 0, highPct: 0, count: 0 }
        var low = 0, high = 0
        var lowThreshold = Plasmoid.configuration.alertLowMgdl || 70
        var highThreshold = Plasmoid.configuration.alertHighMgdl || 180
        for (var i = 0; i < hist.length; i++) {
            var v = hist[i].value
            if (v < lowThreshold) low++
            else if (v > highThreshold) high++
        }
        var total = hist.length
        var inRange = total - low - high
        return {
            lowPct: total > 0 ? low / total * 100 : 0,
            inRangePct: total > 0 ? inRange / total * 100 : 0,
            highPct: total > 0 ? high / total * 100 : 0,
            count: total
        }
    }

    // Days' worth of readings in the filtered history (288 = one day); gaps don't count
    function _actualDataDays() {
        return _statsHistory().length / 288
    }

    // GMI = 3.31 + 0.02392 × mean glucose mg/dL
    function _gmi() {
        var hist = _statsHistory()
        if (hist.length === 0) return -1
        var sum = 0
        for (var i = 0; i < hist.length; i++) sum += hist[i].value
        var mean = sum / hist.length
        return 3.31 + 0.02392 * mean
    }

    function _doLogin() {
        root.loginRequested(usernameInput.text, passwordInput.text, Plasmoid.configuration.region)
    }
}
