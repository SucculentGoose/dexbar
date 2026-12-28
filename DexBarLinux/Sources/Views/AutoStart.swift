import Foundation

/// Manages the ~/.config/autostart/dexbar.desktop file for launch-at-login.
enum AutoStart {
    private static let desktopFileName = "dexbar.desktop"

    private static var desktopFileURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/autostart/\(desktopFileName)")
    }

    static var isEnabled: Bool {
        FileManager.default.fileExists(atPath: desktopFileURL.path)
    }

    static func enable() throws {
        let dir = desktopFileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // /proc/self/exe gives the absolute path even if started with a relative argv[0]
        var buf = [CChar](repeating: 0, count: 4096)
        let len = readlink("/proc/self/exe", &buf, buf.count - 1)
        var execPath = len > 0 ? String(cString: buf) : CommandLine.arguments[0]
        // Desktop-entry quoting: escape backslash, quote, dollar and backtick; % must be doubled
        execPath = execPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "%", with: "%%")
        let content = """
            [Desktop Entry]
            Type=Application
            Name=DexBar
            Comment=Dexcom glucose readings in your system tray
            Exec="\(execPath)"
            Icon=dialog-information
            Hidden=false
            X-GNOME-Autostart-enabled=true
            """
        try content.write(to: desktopFileURL, atomically: true, encoding: .utf8)
    }

    static func disable() throws {
        guard isEnabled else { return }
        try FileManager.default.removeItem(at: desktopFileURL)
    }
}
