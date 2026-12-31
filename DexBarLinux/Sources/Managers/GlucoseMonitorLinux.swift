import DexBarCore
import Foundation

/// Callback-based glucose state manager for the Linux app.
/// Mirrors the behaviour of the macOS GlucoseMonitor without any SwiftUI dependencies.
@MainActor
final class GlucoseMonitorLinux {

    // MARK: - Observable state

    var currentReading: GlucoseReading?
    var recentReadings: [GlucoseReading] = []
    var state: MonitorState = .idle
    var lastUpdated: Date?

    /// Fired every time state or currentReading changes so UI components can refresh.
    var onUpdate: (() -> Void)?

    // MARK: - Computed properties

    /// Change from the previous reading, or nil if there is no recent previous reading.
    var glucoseDelta: Int? {
        guard recentReadings.count >= 2 else { return nil }
        return ReadingHistory.delta(from: recentReadings[1], to: recentReadings[0])
    }

    func formattedDelta(unit: GlucoseUnit) -> String? {
        glucoseDelta.map { ReadingHistory.formatDelta($0, unit: unit) }
    }

    var isStale: Bool {
        guard let reading = currentReading else { return false }
        return Date().timeIntervalSince(reading.date) > Self.staleThreshold
    }

    static let staleThreshold: TimeInterval = 20 * 60

    /// True after Dexcom rejected the login: no more readings until the user reconnects.
    var isPollingStopped: Bool { credentialsRejected }

    private var statsReadings: ArraySlice<GlucoseReading> {
        recentReadings.newest(within: statsTimeRange.interval)
    }

    var tirStats: TiRStats {
        TiRStats(readings: statsReadings, lowThreshold: alertLowThresholdMgdL, highThreshold: alertHighThresholdMgdL)
    }

    var gmi: Double? {
        ReadingHistory.gmi(statsReadings)
    }

    /// Actual days of data available for the selected stats range.
    var statsDataSpanDays: Double {
        guard let oldest = statsReadings.last?.date else { return 0 }
        return Date().timeIntervalSince(oldest) / 86400
    }

    // MARK: - Chart

    var selectedTimeRange: TimeRange {
        get { TimeRange(rawValue: defaults.string(forKey: "selectedTimeRange") ?? TimeRange.threeHours.rawValue) ?? .threeHours }
        set { defaults.set(newValue.rawValue, forKey: "selectedTimeRange") }
    }

    /// Readings in the selected chart range, newest first.
    var chartReadings: [GlucoseReading] {
        Array(recentReadings.newest(within: selectedTimeRange.interval))
    }

    /// Returns the hex color string for a single reading based on threshold settings.
    func colorForReading(_ reading: GlucoseReading) -> String {
        let v = Double(reading.value)
        if v < alertUrgentLowThresholdMgdL  { return colorUrgentLow  }
        if v < alertLowThresholdMgdL         { return colorLow         }
        if v > alertUrgentHighThresholdMgdL { return colorUrgentHigh }
        if v > alertHighThresholdMgdL        { return colorHigh        }
        return colorInRange
    }

    // MARK: - Settings (via UserDefaults)

    var unit: GlucoseUnit {
        get { GlucoseUnit(rawValue: defaults.string(forKey: "unit") ?? GlucoseUnit.mgdL.rawValue) ?? .mgdL }
        set { defaults.set(newValue.rawValue, forKey: "unit") }
    }

    var refreshInterval: TimeInterval {
        get {
            let v = defaults.double(forKey: "refreshInterval")
            return v > 0 ? v : 5 * 60
        }
        set { defaults.set(newValue, forKey: "refreshInterval") }
    }

    var region: DexcomRegion {
        get { DexcomRegion(rawValue: defaults.string(forKey: "dexcomRegion") ?? DexcomRegion.us.rawValue) ?? .us }
        set { defaults.set(newValue.rawValue, forKey: "dexcomRegion") }
    }

    var statsTimeRange: StatsTimeRange {
        get { StatsTimeRange(rawValue: defaults.string(forKey: "statsTimeRange") ?? StatsTimeRange.sevenDays.rawValue) ?? .sevenDays }
        set { defaults.set(newValue.rawValue, forKey: "statsTimeRange") }
    }

    // Alert settings
    var alertUrgentHighEnabled: Bool {
        get { defaults.object(forKey: "alertUrgentHighEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertUrgentHighEnabled") }
    }
    var alertUrgentHighThresholdMgdL: Double {
        get { defaults.object(forKey: "alertUrgentHighThresholdMgdL") as? Double ?? 250 }
        set { defaults.set(newValue, forKey: "alertUrgentHighThresholdMgdL") }
    }
    var alertHighEnabled: Bool {
        get { defaults.object(forKey: "alertHighEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertHighEnabled") }
    }
    var alertHighThresholdMgdL: Double {
        get { defaults.object(forKey: "alertHighThresholdMgdL") as? Double ?? 180 }
        set { defaults.set(newValue, forKey: "alertHighThresholdMgdL") }
    }
    var alertLowEnabled: Bool {
        get { defaults.object(forKey: "alertLowEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertLowEnabled") }
    }
    var alertLowThresholdMgdL: Double {
        get { defaults.object(forKey: "alertLowThresholdMgdL") as? Double ?? 70 }
        set { defaults.set(newValue, forKey: "alertLowThresholdMgdL") }
    }
    var alertUrgentLowEnabled: Bool {
        get { defaults.object(forKey: "alertUrgentLowEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertUrgentLowEnabled") }
    }
    var alertUrgentLowThresholdMgdL: Double {
        get { defaults.object(forKey: "alertUrgentLowThresholdMgdL") as? Double ?? 55 }
        set { defaults.set(newValue, forKey: "alertUrgentLowThresholdMgdL") }
    }
    var alertRisingFastEnabled: Bool {
        get { defaults.object(forKey: "alertRisingFastEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertRisingFastEnabled") }
    }
    var alertDroppingFastEnabled: Bool {
        get { defaults.object(forKey: "alertDroppingFastEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertDroppingFastEnabled") }
    }
    var alertStaleDataEnabled: Bool {
        get { defaults.object(forKey: "alertStaleDataEnabled") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "alertStaleDataEnabled") }
    }

    // MARK: - Reading color (matches macOS defaults)

    var colorUrgentLow:  String {
        get { defaults.string(forKey: "colorUrgentLow")  ?? "#D91A1A" }
        set { defaults.set(newValue, forKey: "colorUrgentLow") }
    }
    var colorLow: String {
        get { defaults.string(forKey: "colorLow")  ?? "#FF8C00" }
        set { defaults.set(newValue, forKey: "colorLow") }
    }
    var colorInRange: String {
        get { defaults.string(forKey: "colorInRange") ?? "#34C759" }
        set { defaults.set(newValue, forKey: "colorInRange") }
    }
    var colorHigh: String {
        get { defaults.string(forKey: "colorHigh") ?? "#FFD60A" }
        set { defaults.set(newValue, forKey: "colorHigh") }
    }
    var colorUrgentHigh: String {
        get { defaults.string(forKey: "colorUrgentHigh") ?? "#D91A1A" }
        set { defaults.set(newValue, forKey: "colorUrgentHigh") }
    }

    var coloredTrayIcon: Bool {
        get { defaults.object(forKey: "coloredMenuBar") == nil ? true : defaults.bool(forKey: "coloredMenuBar") }
        set { defaults.set(newValue, forKey: "coloredMenuBar") }
    }

    var readingColor: String {
        guard coloredTrayIcon else { return "#8E8E93" }
        guard let reading = currentReading else { return colorInRange }
        let v = Double(reading.value)
        if v < alertUrgentLowThresholdMgdL  { return colorUrgentLow  }
        if v < alertLowThresholdMgdL         { return colorLow         }
        if v > alertUrgentHighThresholdMgdL { return colorUrgentHigh }
        if v > alertHighThresholdMgdL        { return colorHigh        }
        return colorInRange
    }

    /// Password the keyring failed to save, kept in memory so this session can re-authenticate.
    var unsavedPassword: String?

    /// True when Sign Out couldn't remove the saved password from the keyring.
    var passwordNotRemoved = false

    // MARK: - Private

    private let defaults = UserDefaults.standard
    private var service: DexcomService?
    private var timer: Timer?
    var nextRefreshDate: Date?
    /// Session generation of the login in flight.
    private var startingGeneration: Int?
    /// Bumped by start() and stop() so a re-auth loop that was sleeping can tell it is obsolete.
    private var sessionGeneration = 0
    /// Session generation of the refresh in flight, so refreshes (and re-logins) don't overlap.
    private var refreshingGeneration: Int?
    private var consecutiveStalePolls = 0
    private var autoConnectAttempts = 0
    /// Startup keyring lookups in a row that returned no password.
    private var passwordLookupFailures = 0
    private static let passwordLookupLimit = 6
    /// Set when Dexcom rejects the stored password. Automatic reconnects stay off
    /// until the user connects again, since repeated failed logins can lock the account.
    private var credentialsRejected = false

    private static let readingsURL: URL? = {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let dir = home.appendingPathComponent(".local/share/dexbar")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("readings.json")
    }()

    init() {
        loadPersistedReadings()
        Task { @MainActor in await autoConnectIfNeeded() }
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
        let candidate = DexcomService(region: region)
        // A login with saved credentials takes over at once, so a failure is retried.
        if onAuthenticated == nil {
            service = candidate
            credentialsRejected = false
        }
        state = .loading
        consecutiveStalePolls = 0
        onUpdate?()
        do {
            try await candidate.authenticate(username: username, password: password)
        } catch _ where generation != sessionGeneration {
            return
        } catch let error where onAuthenticated != nil {
            // Keep the working session (and its saved password) running.
            state = .error(error.localizedDescription)
            if service != nil {
                scheduleTimer(after: currentReading?.date)
            } else if !credentialsRejected, !(defaults.string(forKey: "dexcomUsername") ?? "").isEmpty {
                // This attempt may have cancelled the startup connection with the saved login.
                scheduleAutoConnectRetry()
            }
            onUpdate?()
            return
        } catch DexcomError.invalidCredentials {
            stopPolling(credentialsError: DexcomError.invalidCredentials.localizedDescription)
            return
        } catch DexcomError.tooManyAttempts {
            stopPolling(credentialsError: DexcomError.tooManyAttempts.localizedDescription)
            return
        } catch {
            // Often the network isn't up yet at login — keep retrying.
            state = .error(error.localizedDescription)
            scheduleTimer(retrySoon: Self.retriesSoon(error))
            onUpdate?()
            return
        }
        // Disconnected or reconnected while logging in.
        guard generation == sessionGeneration else { return }
        if let onAuthenticated {
            service = candidate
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
#if canImport(CLibNotify)
            LinuxNotificationManager.shared.resetCooldowns()
#endif
        }
        defaults.set(accountKey, forKey: "historyAccount")
        await refresh(initialLoad: true)
    }

    func stop() {
        sessionGeneration += 1
        timer?.invalidate()
        timer = nil
        nextRefreshDate = nil
        service = nil
        state = .idle
        consecutiveStalePolls = 0
        onUpdate?()
    }

    /// Stops monitoring and removes the saved login and reading history.
    func signOut() {
        credentialsRejected = false
        unsavedPassword = nil
#if canImport(CLibSecret)
        passwordNotRemoved = false
        SecretServiceStorage.delete(key: "password") { [weak self] removed in
            guard let self, !removed else { return }
            self.passwordNotRemoved = true
            self.onUpdate?()
        }
#else
        defaults.removeObject(forKey: "dexcomPasswordFallback")
#endif
        defaults.removeObject(forKey: "dexcomUsername")
        defaults.removeObject(forKey: "historyAccount")
        currentReading = nil
        recentReadings = []
        lastUpdated = nil
        saveReadings()
        if let url = Self.readingsURL {
            try? FileManager.default.removeItem(at: url.appendingPathExtension("bak"))
        }
        stop()
#if canImport(CLibNotify)
        LinuxNotificationManager.shared.resetCooldowns()
#endif
    }

    func refreshNow() async {
        await refresh(initialLoad: false, manual: true)
    }

    /// The poll timer doesn't count time asleep. Called once a minute, this
    /// catches up on a poll that is overdue after a resume.
    func refreshIfOverdue() async {
        guard service != nil, let expected = nextRefreshDate,
              Date().timeIntervalSince(expected) > 30 else { return }
        // Give the network a few seconds to reconnect.
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        // The poll timer may have fired while we were waiting.
        guard nextRefreshDate == expected else { return }
        await refresh()
    }

    func updateRefreshInterval(_ interval: TimeInterval) {
        // Changing any Display setting calls this, so an unchanged interval keeps the schedule.
        guard interval != refreshInterval else { return }
        refreshInterval = interval
        // Without a service the timer is the startup retry, which must not be replaced.
        if timer != nil, service != nil {
            scheduleTimer(after: currentReading?.date)
        }
    }

    // MARK: - Private helpers

    /// Stops automatic polling after Dexcom rejects the stored password; retrying
    /// with the same password only risks locking the account.
    private func stopPolling(credentialsError message: String) {
        timer?.invalidate()
        timer = nil
        nextRefreshDate = nil
        service = nil
        credentialsRejected = true
        state = .error(message)
        onUpdate?()
#if canImport(CLibNotify)
        // Polling has stopped, so no later check would warn that alerts are off.
        LinuxNotificationManager.shared.send(
            type: .monitoringStopped,
            title: "DexBar stopped monitoring",
            body: "\(message) Reconnect in Settings.",
            urgent: true
        )
#endif
    }

    private func autoConnectIfNeeded() async {
        guard !credentialsRejected else { return }
        let username = defaults.string(forKey: "dexcomUsername") ?? ""
        guard !username.isEmpty else { return }
        // Don't supersede a login already in flight, such as one typed into Settings.
        guard startingGeneration != sessionGeneration else {
            scheduleAutoConnectRetry()
            return
        }
#if canImport(CLibSecret)
        let generation = sessionGeneration
        let lookup = await SecretServiceStorage.lookup(key: "password")
        // Connected or disconnected while waiting for the keyring.
        guard generation == sessionGeneration else { return }
        guard case .found(let password) = lookup, !password.isEmpty else {
            passwordLookupFailures += 1
            // The keyring is often still locked or not running right after login,
            // so give it a few minutes before asking the user to act.
            if case .failed = lookup {
                reportUnreadablePassword()
            } else if passwordLookupFailures < Self.passwordLookupLimit {
                state = .error("Can't read the saved password yet — will retry")
                scheduleAutoConnectRetry()
                onUpdate?()
            } else {
                stopPolling(credentialsError: "No saved password was found.")
                state = .error("No saved password — reconnect in Settings")
                onUpdate?()
            }
            return
        }
        passwordLookupFailures = 0
#else
        guard let password = defaults.string(forKey: "dexcomPasswordFallback"), !password.isEmpty else { return }
#endif
        await start(username: username, password: password, region: region)
    }

#if canImport(CLibSecret)
    /// The keyring returned an error. Keeps retrying, but tells the user once if it persists.
    private func reportUnreadablePassword() {
        state = .error(passwordLookupFailures >= Self.passwordLookupLimit
            ? "Can't read the saved password — reconnect in Settings"
            : "Can't read the saved password yet — will retry")
        scheduleAutoConnectRetry()
        onUpdate?()
#if canImport(CLibNotify)
        if passwordLookupFailures == Self.passwordLookupLimit {
            LinuxNotificationManager.shared.send(
                type: .monitoringStopped,
                title: "DexBar isn't monitoring",
                body: "The saved password can't be read. Reconnect in Settings.",
                urgent: true
            )
        }
#endif
    }
#endif

    /// Retries the startup connection with backoff (10 s, doubling up to 5 min).
    /// Uses `timer`, so connecting from Settings or stopping cancels the retry.
    private func scheduleAutoConnectRetry() {
        let delay = min(10 * pow(2, Double(autoConnectAttempts)), 300)
        autoConnectAttempts += 1
        timer?.invalidate()
        timer = Timer(fire: Date().addingTimeInterval(delay), interval: 0, repeats: false) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                guard self.service == nil else { return }
                await self.autoConnectIfNeeded()
            }
        }
        RunLoop.main.add(timer!, forMode: .default)
    }

    /// Rate limits and rejected sessions wait the full interval; other failures can retry sooner.
    private static func retriesSoon(_ error: Error) -> Bool {
        switch error {
        case DexcomError.sessionExpired: return false
        case DexcomError.serverError(let code) where code == 429: return false
        default: return true
        }
    }

    /// With no reading yet, waits a full interval, or the short backoff if `retrySoon`.
    private func scheduleTimer(after lastReadingDate: Date? = nil, retrySoon: Bool = false) {
        timer?.invalidate()
        let floor = min(30 * pow(2, Double(consecutiveStalePolls)), 300)
        let fireDate: Date
        if let last = lastReadingDate {
            let candidate = last.addingTimeInterval(refreshInterval)
            var next = max(candidate, Date().addingTimeInterval(max(floor, 60)))
            // Intervals up to 5 min never skip past the time the next reading is due.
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
                // If we're firing much later than expected, the system likely woke from sleep.
                // Give the network a few seconds to reconnect before refreshing.
                if let expected = self.nextRefreshDate,
                   Date().timeIntervalSince(expected) > 30 {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                }
                await self.refresh()
            }
        }
        RunLoop.main.add(timer!, forMode: .default)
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
        onUpdate?()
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
            let existingDates = Set(recentReadings.map { $0.date })
            let toAdd = newReadings.filter { !existingDates.contains($0.date) }
            if !toAdd.isEmpty {
                let merged = (toAdd + recentReadings).sorted { $0.date > $1.date }
                recentReadings = Array(merged.prefix(25920))
                saveReadings()
            }
            lastUpdated = Date()
            state = .connected
            evaluateAlerts(reading: reading)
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
        evaluateStaleAlert()
        onUpdate?()
    }

    private func reAuthenticateIfPossible(generation: Int) async {
        // Disconnected or reconnected while the failing request was in flight.
        guard generation == sessionGeneration, service != nil else { return }
        let username = defaults.string(forKey: "dexcomUsername") ?? ""
        guard !username.isEmpty else {
            state = .error("Session expired — reconnect in Settings")
            scheduleTimer(after: currentReading?.date)
            onUpdate?()
            return
        }
        // The keyring may only be temporarily unavailable, so keep polling and retry later.
#if canImport(CLibSecret)
        var saved = unsavedPassword
        if saved == nil { saved = await SecretServiceStorage.load(key: "password") }
        // Disconnected or reconnected while waiting for the keyring.
        guard generation == sessionGeneration else { return }
        guard let password = saved, !password.isEmpty else {
            state = .error("Session expired — reconnect in Settings")
            consecutiveStalePolls += 1
            scheduleTimer(after: currentReading?.date)
            onUpdate?()
            return
        }
#else
        guard let password = defaults.string(forKey: "dexcomPasswordFallback"), !password.isEmpty else {
            state = .error("Session expired — reconnect in Settings")
            consecutiveStalePolls += 1
            scheduleTimer(after: currentReading?.date)
            onUpdate?()
            return
        }
#endif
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
                onUpdate?()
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
                onUpdate?()
                return
            }
        }
    }

    private func evaluateAlerts(reading: GlucoseReading) {
        // An old reading must not alert as if it were current; the stale-data alert covers it.
        guard Date().timeIntervalSince(reading.date) <= Self.staleThreshold else { return }
#if canImport(CLibNotify)
        let nm = LinuxNotificationManager.shared
        let displayVal = reading.displayValue(unit: unit)
        let unitStr = unit.rawValue
        let v = Double(reading.value)

        if alertUrgentHighEnabled, v > alertUrgentHighThresholdMgdL {
            nm.send(type: .urgentHigh, title: "Urgent High Blood Sugar",
                body: "\(displayVal) \(unitStr) — urgently above your high threshold", urgent: true)
        } else if alertHighEnabled, v > alertHighThresholdMgdL {
            nm.send(type: .high, title: "High Blood Sugar",
                body: "\(displayVal) \(unitStr) — above your high alert threshold")
        }
        if alertUrgentLowEnabled, v < alertUrgentLowThresholdMgdL {
            nm.send(type: .urgentLow, title: "Urgent Low Blood Sugar",
                body: "\(displayVal) \(unitStr) — urgently below your low threshold", urgent: true)
        } else if alertLowEnabled, v < alertLowThresholdMgdL {
            nm.send(type: .low, title: "Low Blood Sugar",
                body: "\(displayVal) \(unitStr) — below your low alert threshold")
        }
        if alertRisingFastEnabled, reading.trend.isRisingFast {
            nm.send(type: .risingFast, title: "Blood Sugar Rising Fast",
                body: "\(displayVal) \(unitStr) and \(reading.trend.description)")
        }
        if alertDroppingFastEnabled, reading.trend.isDroppingFast {
            nm.send(type: .droppingFast, title: "Blood Sugar Dropping Fast",
                body: "\(displayVal) \(unitStr) and \(reading.trend.description)")
        }
#endif
    }

    private func evaluateStaleAlert() {
#if canImport(CLibNotify)
        // No alert if the user stopped monitoring while a refresh was in flight.
        guard alertStaleDataEnabled, service != nil || credentialsRejected,
              let reading = currentReading ?? recentReadings.first else { return }
        let age = Date().timeIntervalSince(reading.date)
        guard age > Self.staleThreshold else { return }
        let minutes = Int(age / 60)
        let advice = state == .connected ? "Check your sensor." : "DexBar can't get new readings — check your connection."
        LinuxNotificationManager.shared.send(
            type: .staleData,
            title: "No New Readings",
            body: "Last reading was \(minutes) minutes ago. \(advice)"
        )
#endif
    }

    /// Serial, so writes land in the order requested and an older save can't undo a sign-out.
    private static let saveQueue = DispatchQueue(label: "com.dexbar.save-readings", qos: .utility)

    private func saveReadings() {
        guard let url = Self.readingsURL else { return }
        let readings = recentReadings
        Self.saveQueue.async {
            do {
                try JSONEncoder().encode(readings).write(to: url, options: .atomic)
            } catch {
                print("DexBar: could not save reading history: \(error)")
            }
        }
    }

    private func loadPersistedReadings() {
        guard let url = Self.readingsURL,
              FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            let data = try Data(contentsOf: url)
            recentReadings = try JSONDecoder().decode([GlucoseReading].self, from: data)
        } catch {
            print("DexBar: could not load reading history: \(error)")
            // Keep the unreadable file so the next save doesn't overwrite the history in it.
            let backup = url.appendingPathExtension("bak")
            try? FileManager.default.removeItem(at: backup)
            do {
                try FileManager.default.moveItem(at: url, to: backup)
            } catch {
                print("DexBar: could not back up reading history: \(error)")
            }
        }
    }
}
