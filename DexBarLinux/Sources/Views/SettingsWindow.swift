#if canImport(CGtk4)
import CGtk4
import DexBarCore
import Foundation

/// GTK4 settings window with four tabs: Account, Display, Alerts, About.
@MainActor
final class SettingsWindow {
    private var window: GWidget?
    private var isLoading = false
    private weak var monitor: GlucoseMonitorLinux?
    /// Bumped by Connect and Sign Out, so a Connect still waiting for the keyring gives up.
    private var connectAttempt = 0
    private var noTrayFound = false

    // Account tab
    private var usernameEntry: GWidget?
    private var passwordEntry: GWidget?
    private var regionCombo: GWidget?
    private var connectionStatusLabel: GWidget?

    // Display tab
    private var unitCombo: GWidget?
    private var refreshCombo: GWidget?
    private var coloredTrayCheck: GWidget?
    private var autoStartCheck: GWidget?
    private var autoStartErrorLabel: GWidget?

    // Alerts tab
    private var urgentHighCheck: GWidget?
    private var urgentHighSpin: GWidget?
    private var highCheck: GWidget?
    private var highSpin: GWidget?
    private var lowCheck: GWidget?
    private var lowSpin: GWidget?
    private var urgentLowCheck: GWidget?
    private var urgentLowSpin: GWidget?
    private var risingFastCheck: GWidget?
    private var droppingFastCheck: GWidget?
    private var staleDataCheck: GWidget?

    init(monitor: GlucoseMonitorLinux) {
        self.monitor = monitor
        buildWindow()
    }

    // MARK: - Public

    func show() {
        guard let win = window else { return }
        loadCurrentSettings()
        gtk_widget_set_visible(win, 1)
        gtk_window_present(asWindow(win))
    }

    /// Opens the window and explains why there is no tray icon.
    func showNoTrayNotice() {
        noTrayFound = true
        // Reloading an open window would discard what the user is choosing.
        if gtk_widget_is_visible(window) != 0 {
            updateStatus()
        } else {
            show()
        }
    }

    func updateStatus() {
        guard let monitor else { return }
        var status = monitor.state.statusText
        if monitor.unsavedPassword != nil {
            status += "\nPassword couldn't be saved to the keyring"
        }
        if monitor.passwordNotRemoved {
            status += "\nPassword couldn't be removed from the keyring"
        }
#if canImport(CLibNotify)
        if LinuxNotificationManager.shared.deliveryFailed {
            status += "\nNotifications aren't working, alerts can't be shown"
        }
#endif
        if noTrayFound {
            status += "\nNo system tray was found.\nOn GNOME, install an AppIndicator extension."
        }
        gtk_label_set_text(asLabel(connectionStatusLabel), status)
    }

    // MARK: - Window construction

    private func buildWindow() {
        window = gtk_window_new()
        gtk_window_set_title(asWindow(window), "DexBar Settings")
        gtkSetAppIcon(window)
        gtk_window_set_default_size(asWindow(window), 380, 440)
        gtk_window_set_resizable(asWindow(window), 0)

        gtkConnectDeleteHide(window) { [weak self] in
            if let win = self?.window { gtk_widget_set_visible(win, 0) }
        }

        let notebook = gtk_notebook_new()
        gtk_window_set_child(asWindow(window), notebook)

        gtk_notebook_append_page(asNotebook(notebook),
            buildAccountTab(), gtk_label_new("Account"))
        gtk_notebook_append_page(asNotebook(notebook),
            buildDisplayTab(), gtk_label_new("Display"))
        gtk_notebook_append_page(asNotebook(notebook),
            buildAlertsTab(), gtk_label_new("Alerts"))
        gtk_notebook_append_page(asNotebook(notebook),
            buildAboutTab(), gtk_label_new("About"))
    }

    // MARK: Account tab

    private func buildAccountTab() -> GWidget? {
        let grid = gtk_grid_new()
        gtk_grid_set_row_spacing(asGrid(grid), 8)
        gtk_grid_set_column_spacing(asGrid(grid), 8)
        setMargins(grid, 12)

        var row: gint = 0

        attachLabel(grid, "Dexcom Username", col: 0, row: row)
        usernameEntry = gtk_entry_new()
        gtk_grid_attach(asGrid(grid), usernameEntry, 1, row, 1, 1)
        row += 1

        attachLabel(grid, "Password", col: 0, row: row)
        passwordEntry = gtk_entry_new()
        gtk_entry_set_visibility(asEntry(passwordEntry), 0)
        gtk_grid_attach(asGrid(grid), passwordEntry, 1, row, 1, 1)
        row += 1

        attachLabel(grid, "Region", col: 0, row: row)
        regionCombo = gtk_combo_box_text_new()
        for region in DexcomRegion.allCases {
            gtk_combo_box_text_append_text(asComboText(regionCombo), region.rawValue)
        }
        gtk_grid_attach(asGrid(grid), regionCombo, 1, row, 1, 1)
        row += 1

        let connectBtn = gtk_button_new_with_label("Connect")
        gtkConnect(connectBtn, signal: "clicked") { [weak self] in self?.handleConnect() }
        gtk_grid_attach(asGrid(grid), connectBtn, 1, row, 1, 1)
        row += 1

        let signOutBtn = gtk_button_new_with_label("Sign Out")
        gtkConnect(signOutBtn, signal: "clicked") { [weak self] in self?.handleSignOut() }
        gtk_grid_attach(asGrid(grid), signOutBtn, 1, row, 1, 1)
        row += 1

        connectionStatusLabel = gtk_label_new("Not connected")
        gtk_label_set_xalign(asLabel(connectionStatusLabel), 0)
        gtk_grid_attach(asGrid(grid), connectionStatusLabel, 0, row, 2, 1)

        return grid
    }

    // MARK: Display tab

    private func buildDisplayTab() -> GWidget? {
        let grid = gtk_grid_new()
        gtk_grid_set_row_spacing(asGrid(grid), 8)
        gtk_grid_set_column_spacing(asGrid(grid), 8)
        setMargins(grid, 12)

        var row: gint = 0

        attachLabel(grid, "Units", col: 0, row: row)
        unitCombo = gtk_combo_box_text_new()
        for unit in GlucoseUnit.allCases {
            gtk_combo_box_text_append_text(asComboText(unitCombo), unit.rawValue)
        }
        gtkConnect(unitCombo, signal: "changed") { [weak self] in self?.saveDisplaySettings() }
        gtk_grid_attach(asGrid(grid), unitCombo, 1, row, 1, 1)
        row += 1

        attachLabel(grid, "Refresh Interval", col: 0, row: row)
        refreshCombo = gtk_combo_box_text_new()
        for (label, _) in refreshIntervalOptions {
            gtk_combo_box_text_append_text(asComboText(refreshCombo), label)
        }
        gtkConnect(refreshCombo, signal: "changed") { [weak self] in self?.saveDisplaySettings() }
        gtk_grid_attach(asGrid(grid), refreshCombo, 1, row, 1, 1)
        row += 1

        attachLabel(grid, "Launch at Login", col: 0, row: row)
        autoStartCheck = gtk_check_button_new()
        gtk_check_button_set_active(asCheck(autoStartCheck), AutoStart.isEnabled ? 1 : 0)
        gtkConnect(autoStartCheck, signal: "toggled") { [weak self] in self?.handleAutoStartToggle() }
        gtk_grid_attach(asGrid(grid), autoStartCheck, 1, row, 1, 1)
        row += 1

        attachLabel(grid, "Colored Tray Icon", col: 0, row: row)
        coloredTrayCheck = gtk_check_button_new()
        gtkConnect(coloredTrayCheck, signal: "toggled") { [weak self] in self?.saveDisplaySettings() }
        gtk_grid_attach(asGrid(grid), coloredTrayCheck, 1, row, 1, 1)
        row += 1

        autoStartErrorLabel = gtk_label_new("")
        gtk_grid_attach(asGrid(grid), autoStartErrorLabel, 0, row, 2, 1)

        return grid
    }

    // MARK: Alerts tab

    private func buildAlertsTab() -> GWidget? {
        let vbox = gtkBox(orientation: GTK_ORIENTATION_VERTICAL, spacing: 6)
        setMargins(vbox, 12)

        let grid = gtk_grid_new()
        gtk_grid_set_row_spacing(asGrid(grid), 6)
        gtk_grid_set_column_spacing(asGrid(grid), 8)
        gtkBoxAppend(vbox, grid)

        var row: gint = 0
        (urgentHighCheck, urgentHighSpin) = alertRow(grid, label: "Urgent High (mg/dL)", row: row, default: 250)
        row += 1
        (highCheck, highSpin)             = alertRow(grid, label: "High (mg/dL)", row: row, default: 180)
        row += 1
        (lowCheck, lowSpin)               = alertRow(grid, label: "Low (mg/dL)", row: row, default: 70)
        row += 1
        (urgentLowCheck, urgentLowSpin)   = alertRow(grid, label: "Urgent Low (mg/dL)", row: row, default: 55)

        gtkBoxAppend(vbox, gtkSeparator())

        risingFastCheck   = checkRow(vbox, label: "Rising Fast alert")
        droppingFastCheck = checkRow(vbox, label: "Dropping Fast alert")
        staleDataCheck    = checkRow(vbox, label: "Stale Data alert (no reading for 20 min)")

        let saveAlerts: () -> Void = { [weak self] in self?.saveAlertSettings() }
        for w in [urgentHighCheck, highCheck, lowCheck, urgentLowCheck,
                  risingFastCheck, droppingFastCheck, staleDataCheck] {
            gtkConnect(w, signal: "toggled", saveAlerts)
        }
        for w in [urgentHighSpin, highSpin, lowSpin, urgentLowSpin] {
            gtkConnect(w, signal: "value-changed", saveAlerts)
        }

        return vbox
    }

    // MARK: About tab

    private func buildAboutTab() -> GWidget? {
        let vbox = gtkBox(orientation: GTK_ORIENTATION_VERTICAL, spacing: 8)
        setMargins(vbox, 16)
        gtk_widget_set_halign(vbox, GTK_ALIGN_CENTER)
        gtk_widget_set_valign(vbox, GTK_ALIGN_CENTER)

        gtkBoxAppend(vbox, gtkLabel("DexBar"))
        gtkBoxAppend(vbox, gtkLabel("Linux Edition · v\(AppVersion.current)"))

        let desc = gtkLabel("Blood glucose readings from\nDexcom Share in your system tray.")
        gtk_label_set_justify(asLabel(desc), GTK_JUSTIFY_CENTER)
        gtkBoxAppend(vbox, desc)

        let link = gtk_link_button_new_with_label(
            "https://github.com/SucculentGoose/dexbar", "View on GitHub")!
        gtkBoxAppend(vbox, link)

        let disclaimer = gtkLabel("⚠️ Not a medical device.\nAlways verify readings with your CGM.")
        gtk_label_set_justify(asLabel(disclaimer), GTK_JUSTIFY_CENTER)
        gtkBoxAppend(vbox, disclaimer)

        return vbox
    }

    // MARK: - Helpers

    private func attachLabel(_ grid: GWidget?, _ text: String, col: gint, row: gint) {
        let lbl = gtkLabel(text)
        gtk_label_set_xalign(asLabel(lbl), 1.0)
        gtk_grid_attach(asGrid(grid), lbl, col, row, 1, 1)
    }

    private func alertRow(_ grid: GWidget?, label: String, row: gint, default val: Double) -> (GWidget?, GWidget?) {
        let check = gtk_check_button_new_with_label(label)
        gtk_grid_attach(asGrid(grid), check, 0, row, 1, 1)
        let spin = gtk_spin_button_new_with_range(40, 400, 5)
        gtk_spin_button_set_value(asSpin(spin), val)
        gtk_grid_attach(asGrid(grid), spin, 1, row, 1, 1)
        return (check, spin)
    }

    private func checkRow(_ vbox: GWidget?, label: String) -> GWidget? {
        let check = gtk_check_button_new_with_label(label)
        gtkBoxAppend(vbox, check)
        return check
    }

    private func setMargins(_ w: GWidget?, _ m: gint) {
        gtk_widget_set_margin_start(w, m)
        gtk_widget_set_margin_end(w, m)
        gtk_widget_set_margin_top(w, m)
        gtk_widget_set_margin_bottom(w, m)
    }

    // MARK: - Load / Save

    private func loadCurrentSettings() {
        guard let monitor else { return }
        isLoading = true
        defer { isLoading = false }
        let defaults = UserDefaults.standard

        if let username = defaults.string(forKey: "dexcomUsername") {
            gtk_editable_set_text(asEditable(usernameEntry), username)
        }
        // Don't populate the password field with the real value — just show a placeholder
        // so the user knows a password is saved without exposing it.
#if canImport(CLibSecret)
        Task { @MainActor in
            if await SecretServiceStorage.load(key: "password") != nil {
                gtk_entry_set_placeholder_text(asEntry(self.passwordEntry), "●●●●●●●● (saved)")
            }
        }
#else
        if defaults.string(forKey: "dexcomPasswordFallback") != nil {
            gtk_entry_set_placeholder_text(asEntry(passwordEntry), "●●●●●●●● (saved)")
        }
#endif
        let regionIdx = DexcomRegion.allCases.firstIndex(of: monitor.region).map { gint($0) } ?? 0
        gtk_combo_box_set_active(asCombo(regionCombo), regionIdx)

        let unitIdx = GlucoseUnit.allCases.firstIndex(of: monitor.unit).map { gint($0) } ?? 0
        gtk_combo_box_set_active(asCombo(unitCombo), unitIdx)

        let refreshIdx = refreshIntervalOptions.firstIndex(where: { $0.1 == monitor.refreshInterval }).map { gint($0) } ?? 2
        gtk_combo_box_set_active(asCombo(refreshCombo), refreshIdx)

        gtk_check_button_set_active(asCheck(coloredTrayCheck), monitor.coloredTrayIcon ? 1 : 0)

        gtk_check_button_set_active(asCheck(urgentHighCheck), monitor.alertUrgentHighEnabled ? 1 : 0)
        gtk_spin_button_set_value(asSpin(urgentHighSpin), monitor.alertUrgentHighThresholdMgdL)
        gtk_check_button_set_active(asCheck(highCheck), monitor.alertHighEnabled ? 1 : 0)
        gtk_spin_button_set_value(asSpin(highSpin), monitor.alertHighThresholdMgdL)
        gtk_check_button_set_active(asCheck(lowCheck), monitor.alertLowEnabled ? 1 : 0)
        gtk_spin_button_set_value(asSpin(lowSpin), monitor.alertLowThresholdMgdL)
        gtk_check_button_set_active(asCheck(urgentLowCheck), monitor.alertUrgentLowEnabled ? 1 : 0)
        gtk_spin_button_set_value(asSpin(urgentLowSpin), monitor.alertUrgentLowThresholdMgdL)
        gtk_check_button_set_active(asCheck(risingFastCheck), monitor.alertRisingFastEnabled ? 1 : 0)
        gtk_check_button_set_active(asCheck(droppingFastCheck), monitor.alertDroppingFastEnabled ? 1 : 0)
        gtk_check_button_set_active(asCheck(staleDataCheck), monitor.alertStaleDataEnabled ? 1 : 0)

        updateStatus()
    }

    private func handleConnect() {
        guard let monitor else { return }
        let username = String(cString: gtk_editable_get_text(asEditable(usernameEntry)!))
        let typedPassword = String(cString: gtk_editable_get_text(asEditable(passwordEntry)!))
        let regionIdx = gtk_combo_box_get_active(asCombo(regionCombo))
        let region = DexcomRegion.allCases[max(0, Int(regionIdx))]

        guard !username.isEmpty else {
            gtk_label_set_text(asLabel(connectionStatusLabel), "Enter username and password")
            return
        }

        connectAttempt += 1
        let attempt = connectAttempt

        Task { @MainActor in
            // If the field is empty, fall back to whatever is already saved in the keyring
            var password = typedPassword
            if password.isEmpty {
#if canImport(CLibSecret)
                var saved = monitor.unsavedPassword
                if saved == nil { saved = await SecretServiceStorage.load(key: "password") }
#else
                let saved = UserDefaults.standard.string(forKey: "dexcomPasswordFallback")
#endif
                password = saved ?? ""
            }
            // Signed out or connected again while waiting for the keyring.
            guard attempt == self.connectAttempt else { return }
            guard !password.isEmpty else {
                gtk_label_set_text(asLabel(self.connectionStatusLabel), "Enter username and password")
                return
            }

            // Nothing is saved unless the login succeeds, so a typo can't replace a good password.
            await monitor.start(username: username, password: password, region: region) {
                UserDefaults.standard.set(username, forKey: "dexcomUsername")
                monitor.region = region
                guard !typedPassword.isEmpty else { return }
#if canImport(CLibSecret)
                monitor.unsavedPassword = typedPassword
                if await SecretServiceStorage.save(key: "password", value: typedPassword),
                   monitor.unsavedPassword == typedPassword {
                    monitor.unsavedPassword = nil
                    // The new password replaced any that Sign Out couldn't remove.
                    monitor.passwordNotRemoved = false
                }
                // Signed out while the keyring was still saving.
                if UserDefaults.standard.string(forKey: "dexcomUsername") == nil {
                    SecretServiceStorage.delete(key: "password")
                }
#else
                UserDefaults.standard.set(typedPassword, forKey: "dexcomPasswordFallback")
#endif
            }
            self.updateStatus()
        }
    }

    private func handleSignOut() {
        connectAttempt += 1
        monitor?.signOut()
        gtk_editable_set_text(asEditable(usernameEntry), "")
        gtk_editable_set_text(asEditable(passwordEntry), "")
        gtk_entry_set_placeholder_text(asEntry(passwordEntry), "")
        updateStatus()
    }

    private func saveDisplaySettings() {
        guard let monitor, !isLoading else { return }
        let unitIdx = gtk_combo_box_get_active(asCombo(unitCombo))
        if unitIdx >= 0 { monitor.unit = GlucoseUnit.allCases[Int(unitIdx)] }
        let refreshIdx = gtk_combo_box_get_active(asCombo(refreshCombo))
        if refreshIdx >= 0 { monitor.updateRefreshInterval(refreshIntervalOptions[Int(refreshIdx)].1) }
        monitor.coloredTrayIcon = gtk_check_button_get_active(asCheck(coloredTrayCheck)) != 0
        monitor.onUpdate?()
    }

    private func saveAlertSettings() {
        guard let monitor, !isLoading else { return }
        monitor.alertUrgentHighEnabled = gtk_check_button_get_active(asCheck(urgentHighCheck)) != 0
        monitor.alertUrgentHighThresholdMgdL = gtk_spin_button_get_value(asSpin(urgentHighSpin))
        monitor.alertHighEnabled = gtk_check_button_get_active(asCheck(highCheck)) != 0
        monitor.alertHighThresholdMgdL = gtk_spin_button_get_value(asSpin(highSpin))
        monitor.alertLowEnabled = gtk_check_button_get_active(asCheck(lowCheck)) != 0
        monitor.alertLowThresholdMgdL = gtk_spin_button_get_value(asSpin(lowSpin))
        monitor.alertUrgentLowEnabled = gtk_check_button_get_active(asCheck(urgentLowCheck)) != 0
        monitor.alertUrgentLowThresholdMgdL = gtk_spin_button_get_value(asSpin(urgentLowSpin))
        monitor.alertRisingFastEnabled = gtk_check_button_get_active(asCheck(risingFastCheck)) != 0
        monitor.alertDroppingFastEnabled = gtk_check_button_get_active(asCheck(droppingFastCheck)) != 0
        monitor.alertStaleDataEnabled = gtk_check_button_get_active(asCheck(staleDataCheck)) != 0
    }

    private func handleAutoStartToggle() {
        if isLoading { return }
        do {
            if gtk_check_button_get_active(asCheck(autoStartCheck)) != 0 {
                try AutoStart.enable()
            } else {
                try AutoStart.disable()
            }
            gtk_label_set_text(asLabel(autoStartErrorLabel), "")
        } catch {
            fputs("Launch at Login change failed: \(error)\n", stderr)
            gtk_label_set_text(asLabel(autoStartErrorLabel), "⚠ Couldn't change Launch at Login")
            // Show the real state again; isLoading stops this from re-entering.
            isLoading = true
            gtk_check_button_set_active(asCheck(autoStartCheck), AutoStart.isEnabled ? 1 : 0)
            isLoading = false
        }
    }
}

// MARK: - Refresh interval options

private let refreshIntervalOptions: [(String, TimeInterval)] = [
    ("1 minute",    60),
    ("2 minutes",  120),
    ("5 minutes",  300),
    ("10 minutes", 600),
    ("15 minutes", 900),
]

#endif
