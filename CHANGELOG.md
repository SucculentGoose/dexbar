# Changelog

All notable changes to DexBar will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.9.14] - 2026-12-27

### Fixed (KDE)
- The widget now warns you when no new readings have arrived for 20 minutes, and when glucose is rising or falling fast
- Urgent alerts and "stopped monitoring" now show even in Do Not Disturb and stay on screen
- A rejected password is no longer sent to Dexcom a second time by a pending retry
- Time in Range only offers the longer day ranges once there is enough history to fill them

### Fixed (Windows)
- If saving your password failed, DexBar now still logs back in with the one you typed when your session expires
- Updates no longer turn "Launch at login" back on after you switched it off, and uninstalling removes the startup entry
- An available update can now be installed from the tray menu, even after a glucose alert
- Changing units, colors, the delta setting or alert thresholds now updates the tray icon right away

### Fixed (macOS, Linux)
- Opening or changing settings no longer pushes back the next refresh when the refresh interval is unchanged

## [1.9.13] - 2026-12-26

### Fixed (macOS, Linux)
- A reading history file that can't be read is now set aside as a backup instead of being overwritten

### Fixed (macOS, Windows)
- The popup now says what went wrong when there's a connection problem, not just "Error"
- Signing out now tells you if your saved password couldn't be removed

### Fixed (macOS)
- A failed "Launch at login" change no longer makes the switch flip back and forth, and now shows why it failed

### Fixed (Linux)
- If your saved password is missing or can't be read, DexBar now asks you to reconnect instead of only waiting

### Fixed (Windows)
- If the saved password can't be read at startup, DexBar now says so and keeps trying
- A failed startup no longer leaves a hidden DexBar process running
- Error details are now kept in a log file, and the crash log is no longer overwritten

### Fixed (KDE)
- A failed update check is now retried after a few minutes instead of the next day

## [1.9.12] - 2026-12-25

### Fixed (macOS, Linux, Windows, KDE)
- Choosing a short refresh interval no longer makes new readings, and low alerts, arrive minutes late
- Readings below or above the sensor's range now show as LOW or HIGH instead of 39 or 401

### Fixed (Linux, KDE)
- DexBar now checks for a new reading shortly after your computer wakes from sleep

### Fixed (KDE)
- Logging in as a different person after a session expires no longer mixes in the previous person's readings

### Fixed (Windows)
- A long connection error before the first reading no longer opens a "Fatal Error" box
- Chart hour labels are now correct in time zones offset by 30 or 45 minutes

## [1.9.11] - 2026-12-24

### Fixed (macOS, Linux)
- If the network isn't ready when DexBar starts, it now tries again after 30 seconds instead of waiting a full refresh interval
- Signing out just as new readings arrive can no longer leave your reading history on this computer

### Fixed (Linux)
- A failed Connect while the keyring is still unlocking no longer stops DexBar from connecting with your saved login
- Sign Out now tells you in Settings if your saved password couldn't be removed from the keyring, and can no longer remove a password you save afterwards

### Fixed (Windows)
- DexBar now checks for a new reading a few seconds after your PC wakes from sleep
- Signing out or switching accounts no longer waits on a stalled connection
- The popup no longer counts down to a refresh after you sign out

## [1.9.10] - 2026-12-23

### Fixed (macOS)
- The menu bar now shows the ⚠ warning when a reading gets old, even if DexBar can't reach Dexcom or has stopped monitoring

### Fixed (Linux)
- The tray icon now turns grey with a ⚠ when Dexcom rejects your login, or when a reading gets old while no new ones arrive
- Closing the popup with the window's close button now stops its background updates

### Fixed (macOS, Linux, Windows)
- DexBar now waits longer between retries (up to 5 minutes) while it can't get readings from Dexcom

### Fixed (Windows)
- Dragging an alert threshold slider no longer saves your settings on every movement

### Fixed (KDE Plasma)
- The popup no longer keeps updating every second after you close it

## [1.9.9] - 2026-12-22

### Fixed (macOS, Linux, Windows)
- You can now sign out from Settings, which removes your saved Dexcom password, username and reading history from this computer (on Linux this replaces Disconnect, which connected again at the next launch)

### Fixed (macOS)
- If the Keychain couldn't save a new account's details, DexBar no longer logs back in to the old account when the session expires

### Fixed (Windows)
- In-app updates no longer fail on slower connections, and you're now told if a download fails

### Fixed (KDE Plasma)
- Updating no longer fails with a checksum mismatch when a version has been released more than once

## [1.9.8] - 2026-12-21

### Fixed (macOS, Linux)
- A mistyped password in Settings no longer stops a working connection or replaces your saved password; new details are saved only after they log in successfully

### Fixed (Linux)
- A locked keyring no longer freezes DexBar while it waits to be unlocked

### Fixed (Windows)
- Setting the Low alert above High no longer shows a "Fatal Error" box; the alert sliders now stay in order
- An unexpected page from Dexcom or a proxy at login is no longer treated as a successful connection

### Fixed (KDE Plasma)
- When your session expires, the widget now logs in again with the details you last typed in the popup, not older saved ones

## [1.9.7] - 2026-12-20

### Fixed (KDE Plasma)
- The panel now shows a warning sign, and greys out the last reading, when DexBar has hit an error
- If Dexcom rejects the saved password or locks the account, the widget now sends a notification that it has stopped monitoring, so you know alerts are off until you reconnect
- Switching between mg/dL and mmol/L now updates the change value straight away
- The GMI warning and "14d+ recommended" note now depend on how much data you actually have, not on the time range selected

## [1.9.6] - 2026-12-19

### Fixed (macOS, Linux, Windows)
- If Dexcom rejects the saved password or locks the account, DexBar now sends a notification that it has stopped monitoring, so you know alerts are off until you reconnect

### Fixed (macOS)
- If the saved password can't be read from the Keychain at launch, DexBar now shows an error instead of silently staying disconnected
- Failed notifications and a denied notification permission are now written to the log instead of being ignored

### Fixed (Linux)
- The tray icon now reappears if the panel or tray starts late or restarts
- A failed or incomplete download copy during an update no longer replaces the working app
- "Check for Updates…" now says when you are up to date or when the check failed, and a failed automatic check is retried after a few minutes

## [1.9.5] - 2026-12-18

### Fixed (macOS, Linux, Windows, KDE Plasma)
- Low, high and trend alerts are no longer repeated for a reading that is more than 20 minutes old
- Switching to a different Dexcom account no longer mixes the previous account's readings into the chart, Time in Range and GMI
- If Dexcom locks the account after too many login attempts, DexBar now says so and stops trying to log in again, instead of showing a generic server error

### Fixed (Linux)
- Opening Settings no longer turns off alerts, resets alert thresholds or switches off the coloured tray icon

### Fixed (Windows)
- An old reading, including one loaded from disk at startup, is now shown in grey with its age in the tray tooltip, and the popup's stale warning appears in every state

### Fixed (KDE Plasma)
- The panel now greys out and marks a reading that is more than 20 minutes old, and the popup's reading age and stale warning keep updating while no new data arrives
- Changing the username or password in the widget settings now reconnects with the new account right away
- A session that Dexcom keeps rejecting no longer causes endless back-to-back login attempts
- The chart axis now uses mmol/L when that unit is selected

## [1.9.4] - 2026-12-17

### Fixed (macOS, Linux)
- Disconnecting or switching accounts while DexBar is fetching readings no longer leaves it showing "Connected" or mixes the old account's readings into the new one
- Clicking Connect while DexBar is still logging in at startup now uses the details you just entered
- An unexpected reply at login, such as a web page from a proxy, is now retried instead of being treated as a wrong password

### Fixed (Windows)
- A failed Connect in Settings no longer stops monitoring that was already working
- DexBar no longer checks Dexcom a second time shortly after each new reading
- Disconnecting while readings are being fetched no longer brings back the old session or shows an error

### Fixed (KDE Plasma)
- When no new readings are arriving, such as during sensor warm-up, DexBar now checks less often (up to every 5 minutes) instead of every 15 seconds
- Disconnecting or changing region while a request is in progress is no longer undone
- A request that never gets a reply now times out and is retried, instead of leaving the widget stuck on loading

## [1.9.3] - 2026-12-16

### Fixed (macOS, Linux)
- DexBar no longer runs two refreshes at once, such as after your Mac wakes from sleep, which could log in to Dexcom twice

### Fixed (KDE Plasma)
- The chart now shows only readings from the selected time range and places them by time, so older readings no longer appear as recent after a gap
- The chart's in-range band and dashed lines now follow your low and high alert thresholds

## [1.9.2] - 2026-12-15

### Fixed (KDE Plasma)
- If you log in from the popup, DexBar now signs back in by itself when the Dexcom session expires, instead of silently stopping
- Saving settings no longer starts several Dexcom logins at once, which could count as repeated failed logins

### Fixed (Windows)
- The updater now only downloads installers from DexBar's official GitHub releases, and falls back to the releases page if the download fails

### Fixed (Linux)
- Launch at login now works even if DexBar was started with a relative path

## [1.9.1] - 2026-12-14

### Fixed (macOS, Linux)
- If Dexcom keeps rejecting a new session, DexBar now waits for the next refresh instead of logging in again every few seconds
- Disconnecting or reconnecting while DexBar is signing back in is no longer undone

### Fixed (Windows)
- Cancelling the update installer's permission prompt no longer shows a fatal error
- When Dexcom has no recent readings, DexBar now says so instead of showing an old reading as live and repeating its alerts
- A crash or power cut while saving can no longer wipe your settings. If the settings file can't be read, it's kept as a backup and you're told the settings were reset

### Fixed (Linux)
- If your password can't be saved to the keyring, DexBar now warns you and remembers it until you quit

## [1.9.0] - 2026-12-12

### Added (KDE Plasma)
- The widget now checks for updates daily and can install them itself: click **Install** in the popup, then **Restart Plasma**. Downloads are checked against a SHA-256 checksum before they're installed. You can turn off update checks in the widget settings
- Existing widgets can't update themselves to this version, so install it by hand once (see the README). Later versions install from the widget

## [1.8.4] - 2026-12-12

### Fixed (macOS, Windows, Linux)
- The "No New Readings" alert now also fires when Dexcom or your network is down, not only when a fetch succeeds with old data

### Fixed (Windows)
- Alerts that fire together are combined into one notification, so "Dropping Fast" can no longer replace an urgent low
- A crash or power cut while saving can no longer wipe your reading history, and an unreadable history file is kept as a backup
- A Credential Manager error while reconnecting no longer crashes the app or stops updates
- A failed connection at startup now shows an error while retrying, and the retry no longer overrides a connection you make in Settings
- Quitting while a refresh is running no longer shows an error
- Readings with an unreadable timestamp are ignored instead of being shown as current

### Fixed (Linux)
- Updates no longer stop for good when the keyring is locked or not yet running
- An alert that fails to display is retried on the next refresh instead of being silenced for 15 minutes
- The updater now unpacks downloads in a private folder that other users on the computer can't tamper with

## [1.8.3] - 2026-09-30

### Fixed (macOS, Windows, Linux)
- Clicking Refresh no longer pushes back the next automatic refresh. A manual refresh that returns no new reading now keeps the existing schedule instead of increasing the retry delay

## [1.8.2] - 2026-09-25

Bug-fix release from a second cross-platform review, focused on account safety and data gaps.

### Fixed (all platforms)
- If Dexcom rejects the saved password while re-connecting, polling now stops and asks you to reconnect in Settings. Previously it kept retrying the bad password in the background, which could lock the Dexcom account
- History no longer has gaps after sleep or an outage — polls now fetch enough readings to cover the time since the last one (up to 24 hours)
- The delta (e.g. "+3") is hidden when the previous reading is more than ~10 minutes old, instead of showing a misleading jump across a gap. Applies to the menu bar/tray, popup, and chart hover
- Reading history is only written to disk when new readings arrive, not on every poll

### Fixed (macOS)
- Running the test suite no longer overwrites your color settings or logs in to Dexcom with your saved credentials
- Time in Range, GMI, and chart ranges are computed faster

### Fixed (Windows)
- The update-available notification is now shown on the UI thread (it was raised from a background thread)
- The popup's once-a-second timer only runs while the popup is visible
- Fixed a possible crash when tray icon text could not be fit at any font size

### Fixed (Linux)
- A failed login at startup (e.g. before the network is up) now retries automatically instead of staying on an error until you click Refresh
- Time in Range and chart drawing do less work per update

### Fixed (KDE Plasma)
- A temporary Dexcom server error during login no longer shows "Invalid credentials" and permanently stops the widget — it now retries
- Re-logging in after an expired session no longer re-downloads 90 days of history
- Reading colors now follow your configured alert thresholds
- "Stale data" warning now appears after 20 minutes, matching the other platforms
- The poll interval setting is now respected

### Changed
- README: Windows credentials are stored in Windows Credential Manager

## [1.8.1] - 2026-07-01

Cross-platform bug-fix release from a full audit of the macOS, Linux, Windows, and KDE code.

### Fixed (macOS)
- Settings (unit, refresh interval, alert thresholds and toggles) are now loaded at launch — previously they silently reverted to defaults after every restart until the Settings window was opened
- A failed re-authentication no longer permanently stops auto-refresh; it now retries with delays and always reschedules the next poll
- Transient network errors during connect now retry automatically instead of requiring a manual reconnect
- Notification cooldowns are only recorded when the notification is actually delivered
- "Break through Focus/DND" setting relabeled to accurately describe time-sensitive notification behavior

### Fixed (Windows)
- Fixed continuous zero-delay polling of the Dexcom API whenever readings were stale (sensor warmup/gaps) — now backs off 30s → 300s like the other platforms
- Startup authentication failure (e.g. launch at login before Wi-Fi connects) no longer shows a "Fatal Error" dialog; it now retries in the background with escalating delays and opens Settings only for invalid credentials
- Fixed a cross-thread race where the UI could observe the readings list mid-merge
- Authentication now rejects empty/all-zero account and session IDs
- Password is only saved to Credential Manager after authentication succeeds (a typo'd password no longer overwrites a working one)
- Popup positioning now uses true per-monitor DPI (fixes wrong placement on mixed-DPI multi-monitor setups)
- Threshold boundary values (e.g. exactly 70 or 180 mg/dL) now classify as in-range, matching macOS and Linux

### Fixed (Linux)
- "Install Update" no longer accumulates duplicate click handlers across daily update checks (one click could trigger multiple installs)
- Overlay click-to-dismiss now actually works
- Reduced idle CPU usage (RunLoop bridge timer 10 ms → 50 ms)
- SIGTERM/SIGINT handlers are now async-signal-safe
- Updater now parses appcast items individually and picks the highest version instead of relying on file order
- Autostart .desktop Exec path is quoted (fixes paths containing spaces)
- Monochrome tray icon fallback color is now legible on light panels

### Fixed (KDE Plasma)
- Polls now fetch only new readings and merge into local history instead of re-downloading up to 90 days of data every 5 minutes
- A failed login or session refresh now schedules a retry instead of silently stopping polling (credential errors excluded, to avoid account lockout)

### Changed (all platforms)
- Dexcom HTTP 500 responses are now classified via the response body: expired sessions and wrong credentials are distinguished from transient server faults, which are retried instead of being reported as "invalid credentials"
- Polling backs off exponentially (30s → 300s) while no new readings arrive, instead of retrying every 30 seconds
- Reading history is persisted off the UI thread

## [1.8.0] - 2026-04-02

### Added (KDE Plasma)
- **KDE Plasma 6 widget** — native Plasmoid showing real-time Dexcom CGM glucose readings in the panel
- **Compact panel view** — glucose value, trend arrow, and delta displayed in the panel bar
- **Popup with glucose chart** — interactive chart with 3h/6h/12h/24h range selector and hoverable data points with tooltips
- **Time in Range** — colored bar with low/in-range/high percentages and 2d/7d/14d/30d/90d day range selector
- **GMI (Glucose Management Indicator)** — calculated from available readings with data quality indicator
- **Refresh countdown** — live countdown timer showing next data refresh
- **Plasma notifications** — configurable alerts for high/low/urgent glucose levels with 15-minute cooldown
- **Settings page** — configure Dexcom credentials, region (US/EU/JP/AU), units (mg/dL or mmol/L), and alert thresholds
- **Packaging** — `package.sh` script, install.sh integration with KDE detection, custom DexBar icon

## [1.7.0] - 2026-03-18

### Changed (Linux)
- **Migrated from GTK3 to GTK4** — all UI components updated to GTK4 APIs (event controllers, draw functions, child management)
- **Replaced libayatana-appindicator3 with D-Bus StatusNotifierItem** — tray icon now uses GDBus directly with libdbusmenu-glib for the menu, removing the GTK3-only appindicator dependency
- **Wayland overlay support** — StatusOverlay uses gtk4-layer-shell for proper positioning on Wayland compositors
- Updated dependencies: `libgtk-4-dev`, `libdbusmenu-glib-dev`, `libgtk4-layer-shell-dev` (replaces `libgtk-3-dev`, `libayatana-appindicator3-dev`)

### Fixed (Linux)
- Fixed check button state not being read/written correctly (GTK4 `GtkCheckButton` is no longer a `GtkToggleButton` subclass)

## [1.6.0] - 2026-03-18

### Added (Windows)
- **Windows support** — native WPF system tray app with the same features as the macOS and Linux versions
- **Inno Setup installer** — `DexBarSetup.exe` with Start Menu shortcuts, optional desktop shortcut, optional launch-at-startup
- **Auto-update** — checks `appcast-windows.xml` every 4 hours; balloon notification with one-click install
- **Glucose chart** — custom-rendered chart with 3h/6h/12h/24h range selector
- **Time in Range** — stacked bar with 2d/7d/14d/30d/90d range selector and GMI display
- **Modern tray icon** — auto-fitted glucose number with rounded background badge
- **Dark theme settings** — tabbed settings window (Account, Display, Alerts, About, Disclaimer)

### Changed
- Release workflow now builds a Windows installer (Inno Setup) instead of a standalone zip

### Fixed
- Fixed FluentWindow backdrop crash (`ExtendsContentIntoTitleBar` error) by migrating to plain WPF Window
- Fixed popup window instantly closing on tray icon click (deactivation guard)
- Fixed chart not rendering (`UserControl.OnRender` drawing behind template background)

## [1.5.2] - 2026-03-13

### Fixed
- Fixed Linux release workflow: commit changes before `git pull --rebase` to avoid unstaged changes error

## [1.5.1] - 2026-03-13

### Fixed
- Fixed update for macOS showing invalid signature.

## [1.5.0] - 2026-03-12

### Added (Linux)
- **Linux support** — new `dexbar` app for Linux desktops using GTK3 and the StatusNotifierItem (SNI) tray protocol; tested on KDE Plasma 6
- **Linux status popup** — "Show Status" in the tray menu opens a full popup matching the macOS style: large colored glucose value with status badge and timestamps, glucose chart with 3h/6h/12h/24h range selector (Cairo-drawn), Time in Range stacked bar with 2d/7d/14d/30d/90d range selector, GMI with data-span warning, and Refresh / Check for Updates / Settings / Quit action buttons
- **Linux tray icon** — displays current glucose value, SVG path trend arrow, and delta; colored by glucose range
- **Linux settings window** — tabbed GTK3 UI (Account, Display, Alerts, About); Colored Tray Icon toggle, unit, refresh interval, launch-at-login; password field shows a placeholder when a saved password exists
- **Linux credential storage** — passwords stored in the system keyring via libsecret (falls back to UserDefaults); no need to re-enter credentials between restarts
- **Linux notifications** — glucose alerts via libnotify
- **Linux autostart** — launch-at-login via systemd user service or XDG autostart entry
- **Linux auto-update** — checks on launch and daily; one-click in-place install from the tray menu; binary replaced atomically and process restarts automatically
- **Linux wake-from-sleep recovery** — re-authenticates after sleep with up to three retries (3 s, 5 s, 10 s) to allow the network to reconnect before showing an error

### Changed
- Shared networking and model code extracted into a `DexBarCore` Swift package library used by both the macOS and Linux apps
- Linux default install location is `~/.local/bin` (no sudo required); pass `--system` to `install.sh` for `/usr/local/bin`

## [1.4.3] - 2026-03-10

### Fixed
- App now re-authenticates automatically when the Dexcom session expires after an extended sleep, instead of looping in an error state until manually refreshed
- Added a brief delay on system wake before attempting a refresh, giving macOS and Linux time to reconnect to the network

## [1.4.2] - 2026-03-09

### Added
- Menu bar shows a warning triangle (⚠) when the Dexcom Share API is unreachable (e.g. 504 errors)

## [1.4.1] - 2026-03-08

### Changed
- Time in Range panel redesigned: "Time in Range: XX%" now appears as a clear headline with the day-range picker on its own row below
- Disclaimer tab moved to the end of Settings (after Updates, before About)

## [1.4.0] - 2026-03-08

### Added
- **Time in Range panel** — new section in the popover showing a stacked low/in-range/high bar and percentages; uses an independent 2d/7d/14d/30d/90d time range picker separate from the chart
- **GMI (Glucose Management Indicator)** — estimated HbA1c % displayed alongside TiR stats; shows a warning and actual data span when fewer than 14 days of history are available
- **Persistent reading history** — readings are now saved to disk on every refresh and restored on launch, allowing TiR and GMI stats to accumulate up to 90 days of history
- **Shaded in-range band on chart** — the target glucose zone is now filled with a subtle tinted band in addition to the existing threshold lines
- **Menu bar style options** — new setting in Display to choose between Value & Arrow (default), Compact, Value Only, or Arrow Only
- **Focus/DND override for urgent alerts** — new toggle in Alerts to make Urgent High and Urgent Low notifications break through macOS Focus and Do Not Disturb

## [1.3.3] - 2026-03-06

### Fixed
- Sparkle no longer offers a spurious update when already on the latest version

## [1.3.2] - 2026-03-05

### Fixed
- Version number in the About tab now updates automatically on each release

## [1.3.1] - 2026-03-05

### Added
- About tab in Settings showing the current app version and a link to the GitHub repository

## [1.3.0] - 2026-03-05

### Fixed
- Blood sugar reading no longer fails to update after waking the laptop — the app now refreshes immediately on system wake
- Session expiry (e.g. after an overnight sleep) now silently re-authenticates using stored credentials instead of requiring a manual reconnect
- Eliminated 429 rate-limit errors when clicking Connect by preventing concurrent authentication requests
- 429 responses from Dexcom now trigger a full refresh-interval backoff instead of a rapid 30-second retry

## [1.2.0] - 2026-03-01

### Added
- Launch at login setting (Settings → Display → General)
- Test notification buttons for each alert type (Settings → Alerts → Test Notifications)

### Fixed
- Notifications were never firing — notification permission was not being requested at app launch

## [1.1.0] - 2026-03-01

### Added
- New app icon

## [1.0.0] - 2026-02-28

### Added
- Initial release
- Real-time blood glucose readings from Dexcom CGM displayed in the macOS menu bar
- Automatic refresh every 5 minutes
- Support for mmol/L and mg/dL units
- Trend arrows showing glucose direction
- macOS notifications for configurable high/low thresholds and rapid rise/fall alerts
- Sparkle-based automatic in-app updates
