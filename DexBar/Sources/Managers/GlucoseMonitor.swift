import AppKit
import DexBarCore
import Foundation
import Observation
import SwiftUI

enum MenuBarStyle: String, CaseIterable {
    case full      = "Value & Arrow"
    case compact   = "Compact"
    case valueOnly = "Value Only"
    case arrowOnly = "Arrow Only"
}

@MainActor
@Observable
final class GlucoseMonitor {
    // Current state
    var currentReading: GlucoseReading?
    var recentReadings: [GlucoseReading] = []   // newest first, up to 90 days
    var selectedTimeRange: TimeRange = .threeHours
    var selectedStatsRange: StatsTimeRange = .sevenDays
    var state: MonitorState = .idle
    var lastUpdated: Date?

    var chartReadings: [GlucoseReading] {
        Array(recentReadings.newest(within: selectedTimeRange.interval))
    }

    private var statsReadings: ArraySlice<GlucoseReading> {
        recentReadings.newest(within: selectedStatsRange.interval)
    }

    /// Days' worth of readings in the selected stats range; gaps don't count.
    var statsDataSpanDays: Double {
        Double(statsReadings.count) / Double(ReadingHistory.maxFetchCount) // 288 = one day
    }

    var tirStats: TiRStats {
        TiRStats(readings: statsReadings, lowThreshold: alertLowThresholdMgdL, highThreshold: alertHighThresholdMgdL)
    }

    /// Glucose Management Indicator — estimated HbA1c % from mean glucose.
    var gmi: Double? {
        ReadingHistory.gmi(statsReadings)
    }

    // Settings are loaded from `defaults` in init(). Display/alert settings are written
    // by SettingsView via AppStorage and mirrored here; the rest persist on change.
    private let defaults: UserDefaults
    private let readingsURL: URL?

    var unit: GlucoseUnit = .mgdL
    var refreshInterval: TimeInterval = 5 * 60

    // Alert settings
    var alertUrgentHighEnabled = true
    var alertUrgentHighThresholdMgdL: Double = 250
    var alertHighEnabled = true
    var alertHighThresholdMgdL: Double = 180
    var alertLowEnabled = true
    var alertLowThresholdMgdL: Double = 70
    var alertUrgentLowEnabled = true
    var alertUrgentLowThresholdMgdL: Double = 55
    var alertRisingFastEnabled = true
    var alertDroppingFastEnabled = true
    var alertStaleDataEnabled = true
    var alertCriticalEnabled = false {
        didSet { defaults.set(alertCriticalEnabled, forKey: "alertCriticalEnabled") }
    }
    static let staleThreshold: TimeInterval = 20 * 60

    /// Advanced once a minute so views reading `isStale` are redrawn even when no poll changes anything.
    private var staleClock = Date()
    private var staleClockTimer: Timer?

    var isStale: Bool {
        _ = staleClock // observed, so this is re-evaluated as time passes
        guard let reading = currentReading else { return false }
        return Date().timeIntervalSince(reading.date) > Self.staleThreshold
    }

    // Zone colors (persisted in UserDefaults as hex strings)
    private static let defaultUrgentColor = Color(red: 0.85, green: 0.1, blue: 0.1)
    var colorUrgentLow: Color = GlucoseMonitor.defaultUrgentColor {
        didSet { if let h = colorUrgentLow.toHex() { defaults.set(h, forKey: "colorUrgentLow") } }
    }
    var colorLow: Color = .orange {
        didSet { if let h = colorLow.toHex() { defaults.set(h, forKey: "colorLow") } }
    }
    var colorInRange: Color = .green {
        didSet { if let h = colorInRange.toHex() { defaults.set(h, forKey: "colorInRange") } }
    }
    var colorHigh: Color = .yellow {
        didSet { if let h = colorHigh.toHex() { defaults.set(h, forKey: "colorHigh") } }
    }
    var colorUrgentHigh: Color = GlucoseMonitor.defaultUrgentColor {
        didSet { if let h = colorUrgentHigh.toHex() { defaults.set(h, forKey: "colorUrgentHigh") } }
    }
    var coloredMenuBar = false {
        didSet { defaults.set(coloredMenuBar, forKey: "coloredMenuBar") }
    }
    var menuBarStyle: MenuBarStyle = .full {
        didSet { defaults.set(menuBarStyle.rawValue, forKey: "menuBarStyle") }
    }
    var showDelta = true {
        didSet { defaults.set(showDelta, forKey: "showDelta") }
    }

    /// Change from the previous reading, or nil if there is no recent previous reading.
    var glucoseDelta: Int? {
        guard recentReadings.count >= 2 else { return nil }
        return ReadingHistory.delta(from: recentReadings[1], to: recentReadings[0])
    }

    func formattedDelta(unit: GlucoseUnit) -> String? {
        glucoseDelta.map { ReadingHistory.formatDelta($0, unit: unit) }
    }

    var readingColor: Color {
        guard let reading = currentReading else { return .primary }
        let v = Double(reading.value)
        if v < alertUrgentLowThresholdMgdL  { return colorUrgentLow  }
        if v < alertLowThresholdMgdL         { return colorLow         }
        if v > alertUrgentHighThresholdMgdL { return colorUrgentHigh }
        if v > alertHighThresholdMgdL        { return colorHigh        }
        return colorInRange
    }

    private var service: DexcomService?
    /// Login of the current session. Re-authentication uses this rather than the saved
    /// credentials, which may belong to another account if saving them failed.
    private var activeLogin: (username: String, password: String, region: DexcomRegion)?
    private var timer: Timer?
    var nextRefreshDate: Date?
    /// Session generation of the login in flight.
    private var startingGeneration: Int?
    /// Bumped by start() and stop() so a re-auth loop that was sleeping can tell it is obsolete.
    private var sessionGeneration = 0
    /// Session generation of the refresh in flight, so refreshes (and re-logins) don't overlap.
    private var refreshingGeneration: Int?
    private var consecutiveStalePolls = 0
    /// Set when Dexcom rejects the stored password. Automatic reconnects stay off
    /// until the user connects again, since repeated failed logins can lock the account.
    private var credentialsRejected = false

    static let defaultReadingsURL: URL? = {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("DexBar/readings.json")
    }()

    /// Serial, so writes land in the order requested and an older save can't undo a sign-out.
    private static let saveQueue = DispatchQueue(label: "com.dexbar.save-readings", qos: .utility)

    private func saveReadings() {
        guard let url = readingsURL else { return }
        let readings = recentReadings
        Self.saveQueue.async {
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            do {
                try JSONEncoder().encode(readings).write(to: url, options: .atomic)
            } catch {
                NSLog("DexBar: could not save reading history: \(error)")
            }
        }
    }

    private func loadPersistedReadings() {
        guard let url = readingsURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            recentReadings = try JSONDecoder().decode([GlucoseReading].self, from: data)
        } catch {
            NSLog("DexBar: could not load reading history: \(error)")
            // Keep the unreadable file so the next save doesn't overwrite the history in it.
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            do {
                try FileManager.default.moveItem(at: url, to: backup)
            } catch {
                NSLog("DexBar: could not back up reading history: \(error)")
            }
        }
    }

    private func loadSettings() {
        func double(_ key: String, _ fallback: Double) -> Double { defaults.object(forKey: key) as? Double ?? fallback }
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func color(_ key: String) -> Color? { defaults.string(forKey: key).flatMap { Color(hex: $0) } }

        unit = GlucoseUnit(rawValue: defaults.string(forKey: "glucoseUnit") ?? "") ?? .mgdL
        refreshInterval = double("refreshIntervalMinutes", 5) * 60
        alertUrgentHighEnabled = bool("alertUrgentHighEnabled", true)
        alertUrgentHighThresholdMgdL = double("alertUrgentHighMgdL", 250).rounded()
        alertHighEnabled = bool("alertHighEnabled", true)
        alertHighThresholdMgdL = double("alertHighMgdL", 180).rounded()
        alertLowEnabled = bool("alertLowEnabled", true)
        alertLowThresholdMgdL = double("alertLowMgdL", 70).rounded()
        alertUrgentLowEnabled = bool("alertUrgentLowEnabled", true)
        alertUrgentLowThresholdMgdL = double("alertUrgentLowMgdL", 55).rounded()
        alertRisingFastEnabled = bool("alertRisingFastEnabled", true)
        alertDroppingFastEnabled = bool("alertDroppingFastEnabled", true)
        alertStaleDataEnabled = bool("alertStaleDataEnabled", true)
        alertCriticalEnabled = bool("alertCriticalEnabled", false)
        if let c = color("colorUrgentLow") { colorUrgentLow = c }
        if let c = color("colorLow") { colorLow = c }
        if let c = color("colorInRange") { colorInRange = c }
        if let c = color("colorHigh") { colorHigh = c }
        if let c = color("colorUrgentHigh") { colorUrgentHigh = c }
        coloredMenuBar = defaults.bool(forKey: "coloredMenuBar")
        menuBarStyle = MenuBarStyle(rawValue: defaults.string(forKey: "menuBarStyle") ?? "") ?? .full
        showDelta = bool("showDelta", true)
    }

    /// - Parameters:
    ///   - defaults: settings store; tests pass an isolated suite.
    ///   - readingsURL: where reading history is persisted; nil disables persistence.
    ///   - autoConnect: log in with stored credentials and watch for wake. Off in tests.
    init(defaults: UserDefaults = .standard,
         readingsURL: URL? = GlucoseMonitor.defaultReadingsURL,
         autoConnect: Bool = true) {
        self.defaults = defaults
        self.readingsURL = readingsURL
        loadSettings()
        loadPersistedReadings()
        guard autoConnect else { return }
        // Separate from the poll timer: it keeps running after failures and stopPolling().
        let clockTimer = Timer(timeInterval: 60, repeats: true) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in self.staleClock = Date() }
        }
        RunLoop.main.add(clockTimer, forMode: .common)
        staleClockTimer = clockTimer
        Task { @MainActor in
            await autoConnectIfNeeded()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in await self.handleSystemWake() }
        }
    }

    private func autoConnectIfNeeded() async {
        // Don't supersede a login already in flight, such as one typed into Settings.
        guard !credentialsRejected, startingGeneration != sessionGeneration else { return }
        let username = defaults.string(forKey: "dexcomUsername") ?? ""
        let regionRaw = defaults.string(forKey: "dexcomRegion") ?? DexcomRegion.us.rawValue
        guard !username.isEmpty else { return }
        let password: String?
        do {
            password = try KeychainService.load(key: "password")
        } catch {
            // Don't retry in a loop: that could repeat the Keychain permission prompt.
            state = .error("Couldn't read the saved password from the Keychain — reconnect in Settings")
            return
        }
        guard let password, !password.isEmpty else { return }
        let region = DexcomRegion(rawValue: regionRaw) ?? .us
        await start(username: username, password: password, region: region)
    }

    // MARK: - Lifecycle

    /// - Parameter onAuthenticated: set for a login typed into Settings. It saves the
    ///   credentials and runs only if the login succeeds; until then the current
    ///   session, if any, is left in place. Nil when logging in with saved credentials.
    func start(username: String, password: String, region: DexcomRegion,
               onAuthenticated: (@MainActor () async -> Void)? = nil) async {
        // A newer call supersedes one still logging in, so new credentials are never dropped.
        sessionGeneration += 1
        let generation = sessionGeneration
        startingGeneration = generation
        defer { if startingGeneration == generation { startingGeneration = nil } }
        consecutiveStalePolls = 0
        let candidate = DexcomService(region: region)
        // A login with saved credentials takes over at once, so a failure is retried.
        if onAuthenticated == nil {
            service = candidate
            activeLogin = (username, password, region)
            credentialsRejected = false
        }
        state = .loading
        do {
            try await candidate.authenticate(username: username, password: password)
        } catch _ where generation != sessionGeneration {
            return
        } catch let error where onAuthenticated != nil {
            // Keep the working session (and its saved password) running.
            state = .error(error.localizedDescription)
            if service != nil { scheduleTimer(after: currentReading?.date) }
            return
        } catch DexcomError.invalidCredentials {
            stopPolling(credentialsError: DexcomError.invalidCredentials.localizedDescription)
            return
        } catch DexcomError.tooManyAttempts {
            stopPolling(credentialsError: DexcomError.tooManyAttempts.localizedDescription)
            return
        } catch {
            state = .error(error.localizedDescription)
            scheduleTimer(retrySoon: Self.retriesSoon(error))
            return
        }
        // Disconnected or reconnected while logging in.
        guard generation == sessionGeneration else { return }
        if let onAuthenticated {
            service = candidate
            activeLogin = (username, password, region)
            credentialsRejected = false
            // Saved before the first fetch, which may need them to log in again.
            await onAuthenticated()
            guard generation == sessionGeneration else { return }
        }
        // A different account must not inherit the previous account's readings.
        let accountKey = username.lowercased() + "|" + region.rawValue
        if let savedKey = defaults.string(forKey: "historyAccount"), savedKey != accountKey {
            recentReadings = []
            currentReading = nil
            saveReadings()
            await NotificationManager.shared.resetCooldowns()
            // Disconnected or reconnected while resetting.
            guard generation == sessionGeneration else { return }
        }
        defaults.set(accountKey, forKey: "historyAccount")
        await refresh(initialLoad: true)
        // Timer is scheduled inside refresh() once the first reading is obtained
    }

    func stop() {
        sessionGeneration += 1
        timer?.invalidate()
        timer = nil
        nextRefreshDate = nil
        service = nil
        activeLogin = nil
        state = .idle
        consecutiveStalePolls = 0
    }

    /// Stops monitoring and removes the saved login and reading history.
    /// Returns false if the password couldn't be removed from the Keychain.
    @discardableResult
    func signOut() -> Bool {
        stop()
        credentialsRejected = false
        let passwordRemoved = KeychainService.delete(key: "password")
        defaults.removeObject(forKey: "dexcomUsername")
        defaults.removeObject(forKey: "historyAccount")
        currentReading = nil
        recentReadings = []
        lastUpdated = nil
        Task { await NotificationManager.shared.resetCooldowns() }
        saveReadings()
        if let url = readingsURL {
            try? FileManager.default.removeItem(at: url.appendingPathExtension("bak"))
        }
        return passwordRemoved
    }

    func refreshNow() async {
        await refresh(initialLoad: false, manual: true)
    }

    func updateRefreshInterval(_ interval: TimeInterval) {
        // Opening Settings calls this too, which must not push back a pending retry.
        guard interval != refreshInterval else { return }
        refreshInterval = interval
        // Reschedule based on last reading so the window stays aligned.
        // With no reading yet, the pending timer may be a short retry: leave it.
        if timer != nil, currentReading != nil {
            scheduleTimer(after: currentReading?.date)
        }
    }

    // MARK: - Private

    /// Stops automatic polling after Dexcom rejects the stored password; retrying
    /// with the same password only risks locking the account.
    private func stopPolling(credentialsError message: String) {
        timer?.invalidate()
        timer = nil
        nextRefreshDate = nil
        service = nil
        credentialsRejected = true
        state = .error(message)
        // Polling has stopped, so no later check would warn that alerts are off.
        Task {
            await NotificationManager.shared.send(
                type: .monitoringStopped,
                title: "DexBar stopped monitoring",
                body: "\(message) Reconnect in Settings.",
                isCritical: true
            )
        }
    }

    /// Rate limits and rejected sessions wait the full interval; other failures can retry sooner.
    private static func retriesSoon(_ error: Error) -> Bool {
        switch error {
        case DexcomError.sessionExpired: return false
        case DexcomError.serverError(let code) where code == 429: return false
        default: return true
        }
    }

    /// Schedule the next auto-refresh at `lastReadingDate + refreshInterval`.
    /// If that time is already past, waits at least 60 s to avoid hammering the API.
    /// Intervals up to 5 min never skip past the time the next reading is due.
    /// With no reading yet, waits a full interval, or the short backoff if `retrySoon`.
    private func scheduleTimer(after lastReadingDate: Date? = nil, retrySoon: Bool = false) {
        timer?.invalidate()
        let floor = min(30 * pow(2, Double(consecutiveStalePolls)), 300)
        let fireDate: Date
        if let last = lastReadingDate {
            let candidate = last.addingTimeInterval(refreshInterval)
            var next = max(candidate, Date().addingTimeInterval(max(floor, 60)))
            let due = ReadingHistory.nextReadingDue(after: last)
            if refreshInterval <= ReadingHistory.readingInterval, due > Date() {
                next = min(next, max(due, Date().addingTimeInterval(30)))
            }
            // A clock that is behind makes the reading look like it's from the future;
            // never wait longer than the interval or the backoff.
            let longest = max(refreshInterval, max(floor, 60)) + 30
            fireDate = min(next, Date().addingTimeInterval(longest))
        } else {
            fireDate = Date().addingTimeInterval(retrySoon ? floor : refreshInterval)
        }
        nextRefreshDate = fireDate
        timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                await self.refresh()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
    }

    private func refresh(initialLoad: Bool = false, manual: Bool = false, afterReauth: Bool = false) async {
        guard let service else { return }
        // Skip if this session is already connecting or refreshing. The first load and
        // the retry after a re-login are part of that work, so they always run.
        if !initialLoad && !afterReauth {
            guard startingGeneration != sessionGeneration, refreshingGeneration != sessionGeneration else { return }
        }
        let generation = sessionGeneration
        let ownsRefresh = refreshingGeneration != generation
        if ownsRefresh { refreshingGeneration = generation }
        defer {
            if ownsRefresh && refreshingGeneration == generation { refreshingGeneration = nil }
        }
        state = .loading
        // After a sleep or outage, request enough readings to fill the gap.
        let maxCount = initialLoad
            ? ReadingHistory.maxFetchCount
            : ReadingHistory.fetchCount(since: recentReadings.first?.date)
        do {
            let newReadings = try await service.getLatestReadings(maxCount: maxCount)
            // Disconnected or reconnected while fetching: these results are obsolete.
            guard generation == sessionGeneration else { return }
            let reading = newReadings[0]
            let isStale = reading.date == currentReading?.date
            // A manual refresh with no new reading keeps the existing schedule
            // rather than counting toward the stale-poll backoff.
            if !isStale {
                consecutiveStalePolls = 0
            } else if !manual, Date() >= ReadingHistory.nextReadingDue(after: reading.date) {
                // Finding nothing new before the next reading is due is expected.
                consecutiveStalePolls += 1
            }
            currentReading = reading
            // Merge new readings into history deduplicating by date
            let existingDates = Set(recentReadings.map { $0.date })
            let toAdd = newReadings.filter { !existingDates.contains($0.date) }
            if !toAdd.isEmpty {
                let merged = (toAdd + recentReadings).sorted { $0.date > $1.date }
                recentReadings = Array(merged.prefix(25920))  // 90 days × 288 readings/day
                saveReadings()
            }
            lastUpdated = Date()
            state = .connected
            await evaluateAlerts(reading: reading)
            guard generation == sessionGeneration else { return }
            if !(manual && isStale && timer?.isValid == true) {
                scheduleTimer(after: reading.date)
            }
        } catch _ where generation != sessionGeneration {
            return
        } catch DexcomError.sessionExpired, DexcomError.invalidCredentials {
            if afterReauth {
                // Login just worked but the session is still rejected. Logging in again
                // straight away would loop, so wait for the next scheduled refresh.
                state = .error("Dexcom rejected the new session — will retry later")
                scheduleTimer()
            } else {
                await reAuthenticateIfPossible(generation: generation)
            }
        } catch DexcomError.serverError(let code) where code == 429 {
            state = .error("Rate limited by Dexcom — will retry soon")
            scheduleTimer()
        } catch {
            state = .error(error.localizedDescription)
            // Failed automatic polls back off too.
            if !manual { consecutiveStalePolls += 1 }
            scheduleTimer(after: currentReading?.date, retrySoon: true)
        }
        guard generation == sessionGeneration else { return }
        // Checked whether or not the fetch worked: an outage is when this matters most.
        await evaluateStaleAlert()
    }

    private func handleSystemWake() async {
        let wokeAt = Date()
        // Wait briefly for the network to reconnect before attempting a refresh.
        try? await Task.sleep(for: .seconds(3))
        // The overdue timer may already have fetched since the wake.
        if let lastUpdated, lastUpdated >= wokeAt { return }
        guard service != nil else {
            await autoConnectIfNeeded()
            return
        }
        await refresh()
    }

    private func reAuthenticateIfPossible(generation: Int) async {
        // Disconnected or reconnected while the failing request was in flight.
        guard generation == sessionGeneration, service != nil else { return }
        guard let login = activeLogin else {
            state = .error("Session expired — reconnect in Settings")
            if let svc = service { await svc.clearSession() }
            guard generation == sessionGeneration else { return }
            scheduleTimer(after: currentReading?.date)
            return
        }
        let (username, password, region) = login
        // Retry up to 3 times with increasing delays — the network may still be
        // reconnecting after a sleep/wake cycle when this is called.
        let delays: [UInt64] = [3_000_000_000, 5_000_000_000, 10_000_000_000]
        for (attempt, delay) in delays.enumerated() {
            try? await Task.sleep(nanoseconds: delay)
            // The user disconnected or reconnected while we were waiting.
            guard generation == sessionGeneration else { return }
            do {
                service = DexcomService(region: region)
                state = .loading
                try await service?.authenticate(username: username, password: password)
                guard generation == sessionGeneration else { return }
                await refresh(initialLoad: false, afterReauth: true)
                return
            } catch _ where generation != sessionGeneration {
                return
            } catch DexcomError.invalidCredentials {
                stopPolling(credentialsError: "Dexcom rejected the saved password — reconnect in Settings")
                return
            } catch DexcomError.tooManyAttempts {
                stopPolling(credentialsError: DexcomError.tooManyAttempts.localizedDescription)
                return
            } catch DexcomError.sessionExpired where attempt < delays.count - 1 {
                // Still failing — try again after next delay
                continue
            } catch {
                state = .error(error.localizedDescription)
                consecutiveStalePolls += 1
                // With a date, scheduleTimer() ignores retrySoon, so only pass one for a quick retry.
                let soon = Self.retriesSoon(error)
                scheduleTimer(after: soon ? currentReading?.date : nil, retrySoon: soon)
                return
            }
        }
    }

    private func evaluateStaleAlert() async {
        // No alert if the user stopped monitoring while a refresh was in flight.
        guard alertStaleDataEnabled, service != nil || credentialsRejected,
              let reading = currentReading ?? recentReadings.first else { return }
        let age = Date().timeIntervalSince(reading.date)
        guard age > Self.staleThreshold else { return }
        let minutes = Int(age / 60)
        let advice = state == .connected ? "Check your sensor." : "DexBar can't get new readings — check your connection."
        await NotificationManager.shared.send(
            type: .staleData,
            title: "No New Readings",
            body: "Last reading was \(minutes) minutes ago. \(advice)"
        )
    }

    private func evaluateAlerts(reading: GlucoseReading) async {
        // An old reading must not alert as if it were current; the stale-data alert covers it.
        guard Date().timeIntervalSince(reading.date) <= Self.staleThreshold else { return }
        let nm = NotificationManager.shared
        let displayVal = reading.displayValue(unit: unit)
        let unitStr = unit.rawValue
        let v = Double(reading.value)

        if alertUrgentHighEnabled, v > alertUrgentHighThresholdMgdL {
            await nm.send(type: .urgentHigh, title: "Urgent High Blood Sugar",
                body: "\(displayVal) \(unitStr) — urgently above your high threshold",
                isCritical: alertCriticalEnabled)
        } else if alertHighEnabled, v > alertHighThresholdMgdL {
            await nm.send(type: .high, title: "High Blood Sugar",
                body: "\(displayVal) \(unitStr) — above your high alert threshold")
        }

        if alertUrgentLowEnabled, v < alertUrgentLowThresholdMgdL {
            await nm.send(type: .urgentLow, title: "Urgent Low Blood Sugar",
                body: "\(displayVal) \(unitStr) — urgently below your low threshold",
                isCritical: alertCriticalEnabled)
        } else if alertLowEnabled, v < alertLowThresholdMgdL {
            await nm.send(type: .low, title: "Low Blood Sugar",
                body: "\(displayVal) \(unitStr) — below your low alert threshold")
        }

        if alertRisingFastEnabled, reading.trend.isRisingFast {
            await nm.send(type: .risingFast, title: "Blood Sugar Rising Fast",
                body: "\(displayVal) \(unitStr) and \(reading.trend.description)")
        }
        if alertDroppingFastEnabled, reading.trend.isDroppingFast {
            await nm.send(type: .droppingFast, title: "Blood Sugar Dropping Fast",
                body: "\(displayVal) \(unitStr) and \(reading.trend.description)")
        }
    }
}
