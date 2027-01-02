import QtQuick
import QtQuick.Layouts
import org.kde.plasma.plasmoid
import org.kde.notification 1.0
import org.kde.plasma.plasma5support as P5Support
import "../code/dexcom.js" as Dexcom
import "../code/updater.js" as Updater

PlasmoidItem {
    id: root

    preferredRepresentation: compactRepresentation

    // ── State ──────────────────────────────────────────────────────────────
    property string _sessionId: ""
    property string _baseUrl: Dexcom.BASE_URLS["US"]
    property var currentReading: null        // { value, trend, trendRate, timestampMs }
    property var readingHistory: []          // newest-first, last 24h
    property string errorMessage: ""
    property bool isLoading: false
    property bool isConnected: false
    property var _lastAlertMs: ({})          // { alertType: timestampMs }
    property string glucoseDelta: ""         // formatted delta string e.g. "+3" or "-0.2"
    property var lastRefreshMs: 0            // timestamp of last successful fetch
    property var nextRefreshMs: 0            // timestamp of next scheduled fetch
    property bool _initialFetchDone: false
    property bool _loginInFlight: false
    property bool _reauthPending: false      // a login triggered by an expired session has not yet fetched successfully
    property int _generation: 0              // bumped to ignore callbacks of obsolete requests
    property var _xhr: null                  // request guarded by requestWatchdog
    property int _stalePolls: 0              // polls in a row without a new reading
    property int _failures: 0                // failures in a row, for the retry backoff
    property string _memUser: ""             // popup credentials, memory only (never saved)
    property string _memPass: ""
    property string _memRegion: "US"
    property string _historyAccount: ""      // account the readings in memory belong to
    property var _monitoringSinceMs: 0       // first login attempt, for the alert before any reading

    // ── Update state ───────────────────────────────────────────────────────
    // "idle" | "available" | "installing" | "installed" | "failed"
    property string updateState: "idle"
    property string updateVersion: ""
    property string updateMessage: ""
    property var _latestRelease: null        // { version, url, sha256 } from appcast-kde.xml
    property string _notifiedUpdateVersion: ""

    // ── Representations ────────────────────────────────────────────────────
    compactRepresentation: CompactRepresentation {
        plasmoidItem: root
        reading: root.currentReading
        delta: root.glucoseDelta
        loading: root.isLoading
        hasError: root.errorMessage !== ""
        useMmol: Plasmoid.configuration.useMmol
    }

    fullRepresentation: FullRepresentation {
        reading: root.currentReading
        history: root.readingHistory
        errorMessage: root.errorMessage
        isLoading: root.isLoading
        isConnected: root.isConnected
        useMmol: Plasmoid.configuration.useMmol
        lastRefreshMs: root.lastRefreshMs
        nextRefreshMs: root.nextRefreshMs
        // preferredRepresentation is compact, so this is only seen while expanded
        popupShown: root.expanded
        onLoginRequested: function(u, p, r) { root._failures = 0; root.login(u, p, r) }
        onRefreshRequested: root.fetchReadings(true)
        onDisconnectRequested: root.disconnect()
        updateState: root.updateState
        updateVersion: root.updateVersion
        updateMessage: root.updateMessage
        onInstallUpdateRequested: root.installUpdate()
        onRestartPlasmaRequested: root.restartPlasma()
    }

    // ── Polling timer ──────────────────────────────────────────────────────
    Timer {
        id: pollTimer
        interval: 300000   // overridden after first successful reading
        repeat: false       // restarted manually to allow smart scheduling
        running: false
        onTriggered: {
            if (!root._sessionId) {
                root._maybeAutoConnect()
            } else {
                root.fetchReadings()
            }
        }
    }

    // pollTimer doesn't count time asleep, so catch up on an overdue poll after a resume.
    Timer {
        interval: 30000
        repeat: true
        running: true
        onTriggered: {
            if (root.isLoading || root._loginInFlight) return
            if (!pollTimer.running || Date.now() - root.nextRefreshMs <= 30000) {
                // Checked here too, as failed fetches don't reach _checkAlerts()
                root._checkStaleAlert()
                return
            }
            // Leave a moment for the network to reconnect
            pollTimer.interval = 3000
            pollTimer.restart()
            root.nextRefreshMs = Date.now() + 3000
        }
    }

    // XMLHttpRequest has no timeout here, so give up on a request that hangs.
    Timer {
        id: requestWatchdog
        interval: 30000
        repeat: false
        onTriggered: {
            const xhr = root._xhr
            root._xhr = null
            root._generation++   // before abort(), so its callback is ignored
            root._loginInFlight = false
            if (xhr) xhr.abort()
            root._setError("Request timed out.")
        }
    }

    // ── Update checks: shortly after start, then daily ─────────────────────
    Timer {
        id: updateTimer
        interval: 60 * 1000
        repeat: true
        running: Plasmoid.configuration.checkForUpdates
        onTriggered: {
            interval = 24 * 60 * 60 * 1000
            root.checkForUpdates()
        }
    }

    // Runs the install and restart shell commands; reports exit code and output.
    P5Support.DataSource {
        id: shell
        engine: "executable"
        connectedSources: []
        onNewData: function(source, data) {
            disconnectSource(source)
            if (source !== root._installCommand) return
            if (data["exit code"] === 0) {
                root.updateState = "installed"
                root.updateMessage = ""
            } else {
                root.updateState = "failed"
                const err = String(data["stderr"] || data["stdout"] || "").trim()
                root.updateMessage = err.split("\n").pop() || ("Exit code " + data["exit code"])
            }
        }
    }
    property string _installCommand: ""
    property int _updateRetries: 0

    // ── Notifications ──────────────────────────────────────────────────────
    Notification {
        id: glucoseNotification
        componentName: "plasma_workspace"
        eventId: "notification"
        urgency: Notification.NormalUrgency
    }

    // Separate objects, so these don't replace a low or high alert still on screen
    Notification {
        id: trendNotification
        componentName: "plasma_workspace"
        eventId: "notification"
        iconName: "dialog-information"
        urgency: Notification.NormalUrgency
    }

    Notification {
        id: staleNotification
        componentName: "plasma_workspace"
        eventId: "notification"
        title: "No New Readings"
        iconName: "dialog-warning"
        urgency: Notification.NormalUrgency
    }

    Notification {
        id: updateNotification
        componentName: "plasma_workspace"
        eventId: "notification"
        title: "DexBar Update Available"
        iconName: "system-software-update"
        urgency: Notification.LowUrgency
    }

    // ── Lifecycle ──────────────────────────────────────────────────────────
    Component.onCompleted: {
        const u = Plasmoid.configuration.username
        const p = Plasmoid.configuration.password
        if (u && p) {
            root.login(u, p, Plasmoid.configuration.region)
        }
    }

    // Saving both fields fires two change signals; wait so only one login happens.
    // disconnect() also clears the previous account's readings.
    Timer {
        id: credentialsChangedTimer
        interval: 500
        repeat: false
        onTriggered: {
            root.disconnect()
            root._maybeAutoConnect()
        }
    }

    // Re-connect when credentials are saved in settings
    Connections {
        target: Plasmoid.configuration
        function onUsernameChanged() { credentialsChangedTimer.restart() }
        function onPasswordChanged() { credentialsChangedTimer.restart() }
        function onUseMmolChanged()  { root.glucoseDelta = root._computeDelta(root.readingHistory) }
        function onRegionChanged()   {
            const url = Dexcom.BASE_URLS[Plasmoid.configuration.region] || Dexcom.BASE_URLS["US"]
            // Abandon a login that is still running against the previous region
            if (root._loginInFlight && url !== root._baseUrl) {
                requestWatchdog.stop()
                root._generation++
                root._loginInFlight = false
                root.isLoading = false
            }
            root._baseUrl = url
            // A region picked in settings replaces what is remembered: saved credentials
            // take over if there are any, otherwise the popup ones move to the new region
            if (Plasmoid.configuration.username && Plasmoid.configuration.password) {
                root._memUser = ""
                root._memPass = ""
            }
            root._memRegion = Plasmoid.configuration.region
            if (root.isConnected) root.disconnect()
            root._maybeAutoConnect()
        }
    }

    // ── Public functions ───────────────────────────────────────────────────

    function login(username, password, region) {
        // Avoid parallel logins (each failed one counts toward Dexcom account lockout)
        if (root._loginInFlight) return
        root._loginInFlight = true
        // A retry still pending from an earlier error must not log in again
        pollTimer.stop()
        root.nextRefreshMs = 0
        // Keep popup credentials in memory only so an expired session can re-authenticate
        root._memUser = username
        root._memPass = password
        root._memRegion = region
        if (!root._monitoringSinceMs) root._monitoringSinceMs = Date.now()
        root._baseUrl = Dexcom.BASE_URLS[region] || Dexcom.BASE_URLS["US"]
        // _initialFetchDone is left alone so re-logins after an expired session fetch
        // only new readings; disconnect() resets it.
        root.isLoading = true
        root.errorMessage = ""
        const generation = ++root._generation
        const baseUrl = root._baseUrl
        const onError = function(err) {
            if (generation !== root._generation) return
            requestWatchdog.stop()
            root._loginInFlight = false
            root._setError(err)
        }
        requestWatchdog.restart()
        root._xhr = Dexcom.fetchAccountId(baseUrl, username, password,
            function(accountId) {
                if (generation !== root._generation) return
                requestWatchdog.restart()
                root._xhr = Dexcom.fetchSessionId(baseUrl, accountId, password,
                    function(sid) {
                        if (generation !== root._generation) return
                        requestWatchdog.stop()
                        root._loginInFlight = false
                        root._sessionId = sid
                        root.isConnected = true
                        root.isLoading = false
                        // A different account must not inherit the previous account's readings
                        const account = username.toLowerCase() + "|" + baseUrl
                        if (root._historyAccount !== "" && root._historyAccount !== account) {
                            root.currentReading = null
                            root.readingHistory = []
                            root.glucoseDelta = ""
                            root.lastRefreshMs = 0
                            root._stalePolls = 0
                            root._lastAlertMs = ({})
                            root._initialFetchDone = false
                            root._monitoringSinceMs = Date.now()
                        }
                        root._historyAccount = account
                        root.fetchReadings()
                    },
                    onError
                )
            },
            onError
        )
    }

    function fetchReadings(manual) {
        if (!root._sessionId) return
        const generation = root._generation
        root.isLoading = true
        // After a sleep or outage, request enough readings to fill the gap.
        const lastMs = root.readingHistory.length > 0 ? root.readingHistory[0].timestampMs : 0
        const maxCount = root._initialFetchDone ? Dexcom.fetchCountSince(lastMs, Date.now()) : 26000
        const minutes = root._initialFetchDone ? 1440 : 129600
        requestWatchdog.restart()
        root._xhr = Dexcom.fetchReadings(root._baseUrl, root._sessionId, maxCount,
            function(readings) {
                if (generation !== root._generation) return
                requestWatchdog.stop()
                const previousMs = root.currentReading ? root.currentReading.timestampMs : 0
                root._initialFetchDone = true
                root._reauthPending = false
                root._failures = 0
                root.readingHistory = Dexcom.mergeReadings(root.readingHistory, readings, 25920)
                root.currentReading = root.readingHistory[0]
                // Manual refreshes don't count toward the stale-poll backoff.
                if (root.currentReading.timestampMs !== previousMs) root._stalePolls = 0
                // Finding nothing new before the next reading is due is expected.
                else if (!manual && Date.now() - previousMs >= Dexcom.READING_INTERVAL_MS + 15000) root._stalePolls++
                root.glucoseDelta = root._computeDelta(root.readingHistory)
                root.errorMessage = ""
                root.isLoading = false
                root.lastRefreshMs = Date.now()
                root._checkAlerts(root.readingHistory[0])
                root._scheduleNextPoll(root.readingHistory[0].timestampMs)
            },
            function(err) {
                if (generation !== root._generation) return
                requestWatchdog.stop()
                root.isLoading = false
                if (err === Dexcom.ERR_SESSION_EXPIRED) {
                    root._sessionId = ""
                    root.isConnected = false
                    if (root._reauthPending) {
                        // The new session was rejected too: wait for the poll timer
                        root._reauthPending = false
                        root._setError("Session expired, retrying later")
                    } else if (root._hasCredentials()) {
                        root._reauthPending = true
                        root._maybeAutoConnect()
                    } else {
                        root._setError("Session expired, log in again")
                    }
                } else {
                    root._setError(err)
                }
            },
            minutes
        )
    }

    function disconnect() {
        requestWatchdog.stop()
        root._generation++
        root._loginInFlight = false
        root.isLoading = false
        root._stalePolls = 0
        root._failures = 0
        root._reauthPending = false
        root._sessionId = ""
        root.isConnected = false
        root.currentReading = null
        root.readingHistory = []
        root.glucoseDelta = ""
        root.errorMessage = ""
        root.lastRefreshMs = 0
        root.nextRefreshMs = 0
        root._initialFetchDone = false
        root._memUser = ""
        root._memPass = ""
        root._monitoringSinceMs = 0
        pollTimer.stop()
    }

    function checkForUpdates() {
        if (root.updateState === "installing" || root.updateState === "installed") return
        const current = Plasmoid.metaData.version
        if (!current) return
        Updater.fetchLatest(function(release) {
            if (!release) {
                console.warn("DexBar: update check failed")
                // Retry a few times soon, e.g. when the network isn't up yet after login.
                if (root._updateRetries < 5) {
                    root._updateRetries++
                    updateTimer.interval = 5 * 60 * 1000
                } else {
                    root._updateRetries = 0
                    updateTimer.interval = 24 * 60 * 60 * 1000
                }
                return
            }
            root._updateRetries = 0
            updateTimer.interval = 24 * 60 * 60 * 1000
            if (!Updater.isNewer(release.version, current)) return
            if (root.updateState === "installing" || root.updateState === "installed") return
            root._latestRelease = release
            root.updateVersion = release.version
            root.updateState = "available"
            root.updateMessage = ""
            if (root._notifiedUpdateVersion !== release.version) {
                root._notifiedUpdateVersion = release.version
                updateNotification.text = "DexBar " + release.version + " is available. Open the widget to install it."
                updateNotification.sendEvent()
            }
        })
    }

    function installUpdate() {
        const cmd = Updater.installCommand(root._latestRelease)
        if (!cmd) {
            root.updateState = "failed"
            root.updateMessage = "Update information is invalid."
            return
        }
        root.updateState = "installing"
        root.updateMessage = ""
        root._installCommand = cmd
        shell.connectSource(cmd)
    }

    function restartPlasma() {
        shell.connectSource(Updater.RESTART_COMMAND)
    }

    // ── Private helpers ────────────────────────────────────────────────────

    function _computeDelta(readings) {
        if (readings.length < 2) return ""
        var delta = Dexcom.readingDelta(readings[1], readings[0])
        if (delta === null) return ""
        var useMmol = Plasmoid.configuration.useMmol
        if (useMmol) {
            var dMmol = delta / 18.0
            return dMmol >= 0 ? "+" + dMmol.toFixed(1) : dMmol.toFixed(1)
        }
        return delta >= 0 ? "+" + delta : String(delta)
    }

    function _setError(msg) {
        root.errorMessage = msg
        root.isLoading = false
        // Don't auto-retry credential failures — repeated bad logins can lock the account
        if (msg === Dexcom.ERR_INVALID_CREDENTIALS || msg === Dexcom.ERR_LOCKED_OUT) {
            pollTimer.stop()
            root.nextRefreshMs = 0
            glucoseNotification.urgency = Notification.CriticalUrgency
            glucoseNotification.title = "DexBar stopped monitoring"
            glucoseNotification.text = msg + " Glucose alerts are off until you reconnect."
            glucoseNotification.iconName = "dialog-warning"
            glucoseNotification.sendEvent()
            return
        }
        if (root._hasCredentials()) {
            // Retry after 1 minute, doubling up to 5 min while failures continue
            let retryMs = Math.min(60000 * Math.pow(2, root._failures), 300000)
            root._failures++
            // When rate limited, wait at least a full poll interval
            if (msg === Dexcom.ERR_RATE_LIMITED)
                retryMs = Math.max(retryMs, (Plasmoid.configuration.pollInterval || 300) * 1000)
            pollTimer.interval = retryMs
            pollTimer.restart()
            root.nextRefreshMs = Date.now() + retryMs
        }
    }

    function _hasCredentials() {
        return !!((Plasmoid.configuration.username && Plasmoid.configuration.password)
                  || (root._memUser && root._memPass))
    }

    function _maybeAutoConnect() {
        if (root.isConnected) return
        // The login last used wins: popup credentials are newer than the saved ones
        // (disconnect() clears them when the saved credentials change).
        if (root._memUser && root._memPass) {
            root.login(root._memUser, root._memPass, root._memRegion)
            return
        }
        const u = Plasmoid.configuration.username
        const p = Plasmoid.configuration.password
        if (u && p) root.login(u, p, Plasmoid.configuration.region)
    }

    // Schedule next poll ~15s after the next expected reading timestamp
    function _scheduleNextPoll(latestReadingMs) {
        const nowMs = Date.now()
        const msSinceReading = nowMs - latestReadingMs
        const intervalMs = (Plasmoid.configuration.pollInterval || 300) * 1000
        // Next reading expected in (interval - elapsed) + 15s grace. Once that has passed,
        // back off from 30s, doubling up to 5 min while no new reading arrives.
        const floorMs = Math.max(60000, Math.min(30000 * Math.pow(2, root._stalePolls), 300000))
        let nextMs = Math.max(floorMs, intervalMs + 15000 - msSinceReading)
        // Intervals up to 5 min never skip past the time the next reading is due
        const dueInMs = Dexcom.READING_INTERVAL_MS + 15000 - msSinceReading
        if (intervalMs <= Dexcom.READING_INTERVAL_MS && dueInMs > 0)
            nextMs = Math.min(nextMs, Math.max(30000, dueInMs))
        // A clock that is behind makes the reading look like it's from the future;
        // never wait longer than the interval or the backoff
        nextMs = Math.min(nextMs, Math.max(intervalMs, floorMs) + 15000)
        pollTimer.interval = nextMs
        pollTimer.restart()
        root.nextRefreshMs = nowMs + nextMs
    }

    // Send a Plasma notification if outside cooldown (15 min)
    function _checkAlerts(reading) {
        if (!Plasmoid.configuration.enableAlerts || !reading) return
        // An old reading must not alert as if it were current; only the stale alert applies
        if (Dexcom.isStale(reading.timestampMs)) {
            root._checkStaleAlert()
            return
        }
        root._checkTrendAlert(reading)
        const val = reading.value
        const now = Date.now()
        const cooldownMs = 15 * 60 * 1000

        let alertType = null, title = null, body = null

        if (val < Plasmoid.configuration.alertUrgentLowMgdl) {
            alertType = "urgentLow"
            title = "Urgent Low Glucose"
            body = Dexcom.displayValue(val, Plasmoid.configuration.useMmol)
                 + " " + Dexcom.displayUnit(Plasmoid.configuration.useMmol)
                 + " — " + Dexcom.trendDescription(reading.trend)
        } else if (val < Plasmoid.configuration.alertLowMgdl) {
            alertType = "low"
            title = "Low Glucose"
            body = Dexcom.displayValue(val, Plasmoid.configuration.useMmol)
                 + " " + Dexcom.displayUnit(Plasmoid.configuration.useMmol)
        } else if (val > Plasmoid.configuration.alertUrgentHighMgdl) {
            alertType = "urgentHigh"
            title = "Urgent High Glucose"
            body = Dexcom.displayValue(val, Plasmoid.configuration.useMmol)
                 + " " + Dexcom.displayUnit(Plasmoid.configuration.useMmol)
                 + " — " + Dexcom.trendDescription(reading.trend)
        } else if (val > Plasmoid.configuration.alertHighMgdl) {
            alertType = "high"
            title = "High Glucose"
            body = Dexcom.displayValue(val, Plasmoid.configuration.useMmol)
                 + " " + Dexcom.displayUnit(Plasmoid.configuration.useMmol)
        }

        if (!alertType) return
        const last = root._lastAlertMs[alertType] || 0
        if (now - last < cooldownMs) return

        root._lastAlertMs[alertType] = now
        const urgent = alertType.startsWith("urgent")
        glucoseNotification.urgency = urgent ? Notification.CriticalUrgency : Notification.NormalUrgency
        glucoseNotification.title = title
        glucoseNotification.text = body
        glucoseNotification.iconName = urgent ? "dialog-warning" : "dialog-information"
        glucoseNotification.sendEvent()
    }

    // Rising or dropping fast, independent of the level alerts
    function _checkTrendAlert(reading) {
        let alertType = null, title = null
        if (reading.trend === "SingleUp" || reading.trend === "DoubleUp") {
            alertType = "risingFast"
            title = "Blood Sugar Rising Fast"
        } else if (reading.trend === "SingleDown" || reading.trend === "DoubleDown") {
            alertType = "droppingFast"
            title = "Blood Sugar Dropping Fast"
        }

        if (!alertType) return
        const now = Date.now()
        if (now - (root._lastAlertMs[alertType] || 0) < 15 * 60 * 1000) return

        root._lastAlertMs[alertType] = now
        trendNotification.title = title
        trendNotification.text = Dexcom.displayValue(reading.value, Plasmoid.configuration.useMmol)
            + " " + Dexcom.displayUnit(Plasmoid.configuration.useMmol)
            + " and " + Dexcom.trendDescription(reading.trend)
        trendNotification.sendEvent()
    }

    // No new readings for a while (15 min cooldown)
    function _checkStaleAlert() {
        const reading = root.currentReading
        if (!Plasmoid.configuration.enableAlerts) return
        const now = Date.now()
        if (reading) {
            if (!Dexcom.isStale(reading.timestampMs)) return
        } else if (!root._monitoringSinceMs || now - root._monitoringSinceMs <= 20 * 60 * 1000) {
            return
        }
        if (now - (root._lastAlertMs["staleData"] || 0) < 15 * 60 * 1000) return

        root._lastAlertMs["staleData"] = now
        staleNotification.text = reading
            ? "Last reading was " + Dexcom.minutesAgo(reading.timestampMs) + " minutes ago."
            : "DexBar hasn't received any readings since it started."
        staleNotification.sendEvent()
    }
}
