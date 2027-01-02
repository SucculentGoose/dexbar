import SwiftUI
import ServiceManagement

struct SettingsView: View {
    @Environment(GlucoseMonitor.self) private var monitor
    @EnvironmentObject private var sparkle: SparkleController

    // Account
    // Username and region are saved only after a successful login, so not @AppStorage.
    @State private var username = ""
    @State private var regionRaw = DexcomRegion.us.rawValue
    @State private var password = ""
    @State private var connectionStatus: String = ""
    @State private var isConnecting = false

    // Display
    @AppStorage("glucoseUnit") private var unitRaw = GlucoseUnit.mgdL.rawValue
    @AppStorage("refreshIntervalMinutes") private var refreshMinutes = 5.0
    @State private var launchAtLogin = (SMAppService.mainApp.status == .enabled)
    @State private var launchAtLoginError: String?

    // Alerts
    @AppStorage("alertUrgentHighEnabled") private var alertUrgentHigh = true
    @AppStorage("alertUrgentHighMgdL")    private var urgentHighMgdL  = 250.0
    @AppStorage("alertHighEnabled")       private var alertHighEnabled = true
    @AppStorage("alertHighMgdL")          private var alertHighMgdL    = 180.0
    @AppStorage("alertLowEnabled")        private var alertLowEnabled  = true
    @AppStorage("alertLowMgdL")           private var alertLowMgdL     = 70.0
    @AppStorage("alertUrgentLowEnabled")  private var alertUrgentLow   = true
    @AppStorage("alertUrgentLowMgdL")     private var urgentLowMgdL    = 55.0
    @AppStorage("alertRisingFastEnabled") private var alertRisingFast  = true
    @AppStorage("alertDroppingFastEnabled") private var alertDroppingFast = true
    @AppStorage("alertStaleDataEnabled")  private var alertStaleData   = true
    @AppStorage("alertCriticalEnabled")   private var alertCriticalEnabled = false
    @State private var timeSensitiveSupported = true

    private let minGap = 5.0   // minimum mg/dL gap between adjacent thresholds

    private var region: DexcomRegion {
        DexcomRegion(rawValue: regionRaw) ?? .us
    }
    private var unit: GlucoseUnit {
        GlucoseUnit(rawValue: unitRaw) ?? .mgdL
    }

    var body: some View {
        TabView {
            accountTab
                .tabItem { Label("Account", systemImage: "person.crop.circle") }
            displayTab
                .tabItem { Label("Display", systemImage: "dial.low") }
            alertsTab
                .tabItem { Label("Alerts", systemImage: "bell") }
            updatesTab
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
            disclaimerTab
                .tabItem { Label("Disclaimer", systemImage: "exclamationmark.triangle") }
            aboutTab
                .tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 400)
        .padding(20)
        .onAppear(perform: loadPassword)
    }

    // MARK: - Account Tab

    private var accountTab: some View {
        Form {
            Section("Dexcom Credentials") {
                TextField("Username / Email / Phone", text: $username)
                    .textContentType(.username)
                SecureField("Password", text: $password)
                    .textContentType(.password)
                Picker("Region", selection: $regionRaw) {
                    ForEach(DexcomRegion.allCases, id: \.rawValue) { r in
                        Text(r.rawValue).tag(r.rawValue)
                    }
                }
            }
            Section {
                HStack {
                    Button(isConnecting ? "Connecting…" : "Connect") {
                        Task { await connect() }
                    }
                    .disabled(username.isEmpty || password.isEmpty || isConnecting)
                    Button("Sign Out") {
                        let passwordRemoved = monitor.signOut()
                        username = ""
                        password = ""
                        connectionStatus = passwordRemoved ? "" : "Password couldn't be removed"
                    }
                    .disabled(isConnecting)
                    if !connectionStatus.isEmpty {
                        Spacer()
                        Text(connectionStatus)
                            .font(.caption)
                            .foregroundStyle(connectionStatus.contains("✓") ? .green : .red)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Display Tab

    private var displayTab: some View {
        @Bindable var monitor = monitor
        return Form {
            Section("General") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        // Also fires when a failed change is reverted below; nothing to do then.
                        let status = SMAppService.mainApp.status
                        if enabled && status == .enabled { return }
                        if !enabled && status == .notRegistered { return }
                        launchAtLoginError = nil
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLoginError = error.localizedDescription
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                if let launchAtLoginError {
                    Text(launchAtLoginError)
                        .font(.caption).foregroundStyle(.red)
                }
            }
            Section("Menu Bar") {
                Toggle("Color-coded indicator dot", isOn: $monitor.coloredMenuBar)
                Text("Shows a colored dot next to the reading based on your threshold zones.")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("Menu bar style", selection: $monitor.menuBarStyle) {
                    ForEach(MenuBarStyle.allCases, id: \.self) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                Toggle("Show delta", isOn: $monitor.showDelta)
                Text("Appends the change from the previous reading (e.g. +3 or −0.2) next to the value.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Range Colors") {
                colorRow("Urgent Low  (< \(thresholdLabel(urgentLowMgdL)))",  color: $monitor.colorUrgentLow)
                colorRow("Low  (\(thresholdLabel(urgentLowMgdL))–\(thresholdLabel(alertLowMgdL)))",         color: $monitor.colorLow)
                colorRow("In Range  (\(thresholdLabel(alertLowMgdL))–\(thresholdLabel(alertHighMgdL)))",   color: $monitor.colorInRange)
                colorRow("High  (\(thresholdLabel(alertHighMgdL))–\(thresholdLabel(urgentHighMgdL)))",     color: $monitor.colorHigh)
                colorRow("Urgent High  (> \(thresholdLabel(urgentHighMgdL)))", color: $monitor.colorUrgentHigh)
            }
            Section("Units") {
                Picker("Blood sugar unit", selection: $unitRaw) {
                    ForEach(GlucoseUnit.allCases, id: \.rawValue) { u in
                        Text(u.rawValue).tag(u.rawValue)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: unitRaw) { _, new in monitor.unit = GlucoseUnit(rawValue: new) ?? .mgdL }
            }
            Section("Refresh Interval") {
                Picker("Refresh every", selection: $refreshMinutes) {
                    Text("1 minute").tag(1.0)
                    Text("2 minutes").tag(2.0)
                    Text("5 minutes").tag(5.0)
                    Text("10 minutes").tag(10.0)
                    Text("15 minutes").tag(15.0)
                }
                .onChange(of: refreshMinutes) { _, new in monitor.updateRefreshInterval(new * 60) }
            }
        }
        .formStyle(.grouped)
    }

    private func colorRow(_ label: String, color: Binding<Color>) -> some View {
        HStack {
            Text(label)
            Spacer()
            ColorPicker("", selection: color, supportsOpacity: false)
                .labelsHidden()
                .frame(width: 28)
        }
    }

    private func thresholdLabel(_ mgdL: Double) -> String {
        unit == .mmolL ? String(format: "%.1f", mgdL / 18.0) : "\(Int(mgdL))"
    }

    // MARK: - Alerts Tab

    private var alertsTab: some View {
        Form {
            Section {
                Text("Thresholds define color zones and optional notifications. Values must stay ordered: Urgent Low < Low < High < Urgent High.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Urgent High") {
                Toggle("Alert when urgently high", isOn: $alertUrgentHigh)
                    .onChange(of: alertUrgentHigh) { _, v in monitor.alertUrgentHighEnabled = v }
                thresholdSlider(value: $urgentHighMgdL, range: 181...400, label: "Urgent High") { newVal in
                    urgentHighMgdL = max(newVal, alertHighMgdL + minGap)
                    monitor.alertUrgentHighThresholdMgdL = urgentHighMgdL
                }
            }
            Section("High") {
                Toggle("Alert when high", isOn: $alertHighEnabled)
                    .onChange(of: alertHighEnabled) { _, v in monitor.alertHighEnabled = v }
                thresholdSlider(value: $alertHighMgdL, range: 120...399, label: "High") { newVal in
                    alertHighMgdL = min(max(newVal, alertLowMgdL + minGap), urgentHighMgdL - minGap)
                    monitor.alertHighThresholdMgdL = alertHighMgdL
                }
            }
            Section("Low") {
                Toggle("Alert when low", isOn: $alertLowEnabled)
                    .onChange(of: alertLowEnabled) { _, v in monitor.alertLowEnabled = v }
                thresholdSlider(value: $alertLowMgdL, range: 56...180, label: "Low") { newVal in
                    alertLowMgdL = min(max(newVal, urgentLowMgdL + minGap), alertHighMgdL - minGap)
                    monitor.alertLowThresholdMgdL = alertLowMgdL
                }
            }
            Section("Urgent Low") {
                Toggle("Alert when urgently low", isOn: $alertUrgentLow)
                    .onChange(of: alertUrgentLow) { _, v in monitor.alertUrgentLowEnabled = v }
                thresholdSlider(value: $urgentLowMgdL, range: 40...109, label: "Urgent Low") { newVal in
                    urgentLowMgdL = min(newVal, alertLowMgdL - minGap)
                    monitor.alertUrgentLowThresholdMgdL = urgentLowMgdL
                }
            }
            Section("Trend Alerts") {
                Toggle("Alert on rising fast (↑ ⇈)", isOn: $alertRisingFast)
                    .onChange(of: alertRisingFast) { _, v in monitor.alertRisingFastEnabled = v }
                Toggle("Alert on dropping fast (↓ ⇊)", isOn: $alertDroppingFast)
                    .onChange(of: alertDroppingFast) { _, v in monitor.alertDroppingFastEnabled = v }
            }
            Section("No Data") {
                Toggle("Alert when no new readings for 20 min", isOn: $alertStaleData)
                    .onChange(of: alertStaleData) { _, v in monitor.alertStaleDataEnabled = v }
            }
            Section("Focus & Do Not Disturb") {
                Toggle("Time-sensitive urgent alerts", isOn: timeSensitiveSupported ? $alertCriticalEnabled : .constant(false))
                    .disabled(!timeSensitiveSupported)
                    .onChange(of: alertCriticalEnabled) { _, v in monitor.alertCriticalEnabled = v }
                Text(timeSensitiveSupported
                     ? "Marks Urgent High and Urgent Low alerts as time-sensitive so they can break through Focus and Do Not Disturb, when time-sensitive notifications are allowed in System Settings."
                     : "This build of DexBar can't send time-sensitive notifications, so Focus and Do Not Disturb can silence its alerts. To receive them, add DexBar to the allowed apps of each Focus in System Settings.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .task { timeSensitiveSupported = await NotificationManager.shared.isTimeSensitiveSupported() }
            Section {
                Text("Fires a test notification immediately, bypassing cooldowns.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    testButton("Urgent High", type: .urgentHigh, title: "Urgent High", body: "Blood sugar is urgently high.")
                    testButton("High",         type: .high,        title: "High",         body: "Blood sugar is high.")
                    testButton("Low",          type: .low,         title: "Low",          body: "Blood sugar is low.")
                    testButton("Urgent Low",   type: .urgentLow,   title: "Urgent Low",   body: "Blood sugar is urgently low.")
                    testButton("Rising Fast",  type: .risingFast,  title: "Rising Fast",  body: "Blood sugar is rising quickly ↑↑")
                    testButton("Dropping Fast",type: .droppingFast,title: "Dropping Fast",body: "Blood sugar is dropping quickly ↓↓")
                }
            } header: {
                Text("Test Notifications")
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Disclaimer Tab

    private var disclaimerTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Label("Not a Medical Device", systemImage: "exclamationmark.triangle.fill")
                    .font(.headline)
                    .foregroundStyle(.orange)

                Text("""
                    DexBar is an unofficial convenience tool and is **not a medical device**. \
                    It is not approved, certified, or intended for use in medical diagnosis, \
                    treatment, or any clinical decision-making.
                    """)

                Text("""
                    Blood glucose data displayed by DexBar is sourced from the Dexcom Share \
                    service and may be delayed, inaccurate, or unavailable due to network \
                    conditions, sensor issues, or API changes beyond our control.
                    """)

                Text("""
                    **Always verify your blood sugar using your official Dexcom receiver, \
                    the Dexcom app, or another clinically approved method before making any \
                    medical decisions** — including adjusting insulin, food intake, or \
                    physical activity.
                    """)

                Text("""
                    Do not rely solely on this app. In an emergency, contact emergency \
                    services or a qualified healthcare professional immediately.
                    """)
                    .foregroundStyle(.secondary)

                Divider()

                Text("DexBar is not affiliated with or endorsed by Dexcom, Inc.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding()
        }
    }

    // MARK: - Helpers

    private func testButton(_ label: String, type: NotificationManager.AlertType, title: String, body: String) -> some View {
        Button(label) {
            Task {
                await NotificationManager.shared.resetCooldowns()
                await NotificationManager.shared.send(type: type, title: title, body: body)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .frame(maxWidth: .infinity)
    }

    private func thresholdSlider(
        value: Binding<Double>,
        range: ClosedRange<Double>,
        label: String,
        onChange: @escaping (Double) -> Void
    ) -> some View {
        let displayBinding = Binding<Double>(
            get: {
                unit == .mmolL ? value.wrappedValue / 18.0 : value.wrappedValue
            },
            set: { newVal in
                value.wrappedValue = (unit == .mmolL ? newVal * 18.0 : newVal).rounded()
                onChange(value.wrappedValue)
            }
        )
        let displayRange: ClosedRange<Double> = unit == .mmolL
            ? (range.lowerBound / 18.0)...(range.upperBound / 18.0)
            : range

        return HStack {
            Text(label)
            Slider(value: displayBinding, in: displayRange)
            Text(String(format: unit == .mmolL ? "%.1f" : "%.0f", displayBinding.wrappedValue))
                .monospacedDigit()
                .frame(width: 40)
            Text(unit.rawValue)
                .foregroundStyle(.secondary)
        }
    }

    private func loadPassword() {
        username = UserDefaults.standard.string(forKey: "dexcomUsername") ?? ""
        regionRaw = UserDefaults.standard.string(forKey: "dexcomRegion") ?? DexcomRegion.us.rawValue
        password = (try? KeychainService.load(key: "password")) ?? ""
        // Thresholds saved by earlier versions may have hidden fractions
        urgentHighMgdL = urgentHighMgdL.rounded()
        alertHighMgdL = alertHighMgdL.rounded()
        alertLowMgdL = alertLowMgdL.rounded()
        urgentLowMgdL = urgentLowMgdL.rounded()
        // Sync AppStorage values to monitor
        monitor.unit = unit
        monitor.alertUrgentHighEnabled = alertUrgentHigh
        monitor.alertUrgentHighThresholdMgdL = urgentHighMgdL
        monitor.alertHighEnabled = alertHighEnabled
        monitor.alertHighThresholdMgdL = alertHighMgdL
        monitor.alertLowEnabled = alertLowEnabled
        monitor.alertLowThresholdMgdL = alertLowMgdL
        monitor.alertUrgentLowEnabled = alertUrgentLow
        monitor.alertUrgentLowThresholdMgdL = urgentLowMgdL
        monitor.alertRisingFastEnabled = alertRisingFast
        monitor.alertDroppingFastEnabled = alertDroppingFast
        monitor.alertStaleDataEnabled = alertStaleData
        monitor.alertCriticalEnabled = alertCriticalEnabled
        monitor.updateRefreshInterval(refreshMinutes * 60)
    }

    private func connect() async {
        isConnecting = true
        connectionStatus = ""
        // Snapshot, so edits made while logging in aren't saved as if they had worked.
        let typedUsername = self.username
        let typedPassword = self.password
        let typedRegion = self.region
        await monitor.start(username: typedUsername, password: typedPassword, region: typedRegion) {
            do {
                try KeychainService.save(key: "password", value: typedPassword)
                UserDefaults.standard.set(typedUsername, forKey: "dexcomUsername")
                UserDefaults.standard.set(typedRegion.rawValue, forKey: "dexcomRegion")
            } catch {
                connectionStatus = "Keychain error"
            }
        }
        isConnecting = false
        guard connectionStatus.isEmpty else { return }
        switch monitor.state {
        case .connected:
            connectionStatus = "✓ Connected"
        case .error(let msg):
            connectionStatus = msg
        default:
            connectionStatus = ""
        }
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        VStack(spacing: 20) {
            Spacer()

            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .frame(width: 96, height: 96)

            VStack(spacing: 4) {
                Text("DexBar")
                    .font(.title2.bold())
                Text("Version \(appVersion)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Divider().frame(width: 200)

            Link(destination: URL(string: "https://github.com/SucculentGoose/dexbar")!) {
                HStack(spacing: 8) {
                    Image("GitHubMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 15, height: 15)
                    Text("View on GitHub")
                        .font(.subheadline)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(.quaternary, in: Capsule())
                .foregroundStyle(.primary)
            }
            .buttonStyle(.plain)

            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "—"
    }

    // MARK: - Updates Tab

    private var updatesTab: some View {
        Form {
            Section("Automatic Updates") {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { sparkle.updater.automaticallyChecksForUpdates },
                    set: { sparkle.updater.automaticallyChecksForUpdates = $0 }
                ))
                Toggle("Automatically download updates", isOn: Binding(
                    get: { sparkle.updater.automaticallyDownloadsUpdates },
                    set: { sparkle.updater.automaticallyDownloadsUpdates = $0 }
                ))
            }
            Section {
                Button("Check for Updates Now") {
                    sparkle.updater.checkForUpdates()
                }
                .disabled(!sparkle.updater.canCheckForUpdates)
            }
        }
        .formStyle(.grouped)
    }
}
