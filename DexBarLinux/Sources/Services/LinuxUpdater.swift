import Foundation
import Glibc
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private let feedURL = URL(string:
    "https://raw.githubusercontent.com/SucculentGoose/dexbar/main/appcast-linux.xml")!

/// Checks appcast-linux.xml for a newer version, then downloads and installs it in-place.
/// Calls back to the tray for status updates, then re-execs the new binary to restart.
@MainActor
final class LinuxUpdater {
    /// Called when a newer version is found. Provides the version string and a closure to trigger install.
    var onUpdateAvailable: ((_ version: String, _ install: @escaping () -> Void) -> Void)?

    /// Called during download/install to update the tray menu item label.
    var onStatusChange: ((_ text: String) -> Void)?

    /// `manual` checks report "up to date" and failures in the status label;
    /// a failed automatic check is retried after 5 minutes (up to 3 times) instead of a day.
    func checkForUpdates(manual: Bool = false, retriesLeft: Int = 3) {
        Task { @MainActor in
            guard let (version, url) = await fetchLatest() else {
                fputs("Update check failed\n", stderr)
                if manual {
                    onStatusChange?("⚠ Update check failed")
                } else if retriesLeft > 0 {
                    try? await Task.sleep(nanoseconds: 300_000_000_000)
                    checkForUpdates(manual: false, retriesLeft: retriesLeft - 1)
                }
                return
            }
            if isNewer(version, than: AppVersion.current) {
                onUpdateAvailable?(version) { [weak self] in
                    Task { @MainActor in
                        await self?.downloadAndInstall(version: version, from: url)
                    }
                }
            } else if manual {
                onStatusChange?("You're up to date")
            }
        }
    }

    // MARK: - Private: version check

    private func fetchLatest() async -> (String, URL)? {
        guard let (data, response) = try? await URLSession.shared.data(from: feedURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let xml = String(data: data, encoding: .utf8) else { return nil }
        return parseLatest(from: xml)
    }

    private func parseLatest(from xml: String) -> (String, URL)? {
        let itemPattern    = #"(?s)<item>(.*?)</item>"#
        let versionPattern = #"<sparkle:version>([^<]+)</sparkle:version>"#
        let urlPattern     = #"url="(https://[^"]+\.tar\.gz)""#
        guard let itemRegex    = try? NSRegularExpression(pattern: itemPattern),
              let versionRegex = try? NSRegularExpression(pattern: versionPattern),
              let urlRegex     = try? NSRegularExpression(pattern: urlPattern) else { return nil }

        let fullRange = NSRange(xml.startIndex..., in: xml)
        var best: (version: String, url: URL)?

        for itemMatch in itemRegex.matches(in: xml, range: fullRange) {
            guard let itemRange = Range(itemMatch.range(at: 1), in: xml) else { continue }
            let item = String(xml[itemRange])
            let itemFullRange = NSRange(item.startIndex..., in: item)

            guard let versionMatch = versionRegex.firstMatch(in: item, range: itemFullRange),
                  let urlMatch     = urlRegex.firstMatch(in: item, range: itemFullRange),
                  let vRange = Range(versionMatch.range(at: 1), in: item),
                  let uRange = Range(urlMatch.range(at: 1), in: item),
                  let url = URL(string: String(item[uRange])) else { continue }

            let version = String(item[vRange])
            if best == nil || isNewer(version, than: best!.version) {
                best = (version, url)
            }
        }

        return best
    }

    // MARK: - Private: download + install + restart

    private func downloadAndInstall(version: String, from url: URL) async {
        onStatusChange?("Downloading v\(version)…")

        // Download tar.gz into memory (binary is ~1 MB)
        guard let (data, _) = try? await URLSession.shared.data(from: url) else {
            onStatusChange?("⚠ Download failed")
            return
        }

        onStatusChange?("Installing v\(version)…")

        // Stage in a private directory that no other user can create or write to
        guard let tmpDir = Self.makeStagingDirectory() else {
            onStatusChange?("⚠ Write failed")
            return
        }
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Write tar.gz to a temp file
        let tarFile  = tmpDir.appendingPathComponent("dexbar.tar.gz")
        do {
            try data.write(to: tarFile)
        } catch {
            onStatusChange?("⚠ Write failed")
            return
        }

        // Extract with /usr/bin/tar
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments     = ["-xzf", tarFile.path, "-C", tmpDir.path]
        do { try tar.run(); tar.waitUntilExit() } catch {
            onStatusChange?("⚠ Extract failed")
            return
        }
        guard tar.terminationStatus == 0 else {
            onStatusChange?("⚠ Extract failed (\(tar.terminationStatus))")
            return
        }

        let newBinary = tmpDir.appendingPathComponent("dexbar")
        guard FileManager.default.fileExists(atPath: newBinary.path) else {
            onStatusChange?("⚠ Binary not found in archive")
            return
        }

        // chmod +x
        try? FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                ofItemAtPath: newBinary.path)

        // Atomically replace: stage next to current, then rename
        let currentPath = Self.currentBinaryPath()
        let stagePath   = currentPath + ".new"
        let mv = Process()
        mv.executableURL = URL(fileURLWithPath: "/bin/mv")
        mv.arguments     = ["-f", newBinary.path, stagePath]
        let expectedSize = (try? FileManager.default.attributesOfItem(atPath: newBinary.path)[.size] as? NSNumber)?.intValue
        do { try mv.run(); mv.waitUntilExit() } catch {
            try? FileManager.default.removeItem(atPath: stagePath)
            onStatusChange?("⚠ Install failed")
            return
        }
        // A failed or partial cross-filesystem copy must never replace the working binary.
        let stagedSize = (try? FileManager.default.attributesOfItem(atPath: stagePath)[.size] as? NSNumber)?.intValue
        guard mv.terminationStatus == 0, let expectedSize, stagedSize == expectedSize else {
            try? FileManager.default.removeItem(atPath: stagePath)
            onStatusChange?("⚠ Install failed (copy incomplete)")
            return
        }
        // A binary that can't start here (e.g. missing Swift libraries) must not replace one that works.
        let probe = Process()
        probe.executableURL = URL(fileURLWithPath: stagePath)
        probe.arguments     = ["--version"]
        do { try probe.run(); probe.waitUntilExit() } catch {
            try? FileManager.default.removeItem(atPath: stagePath)
            onStatusChange?("⚠ New version can't run here")
            return
        }
        guard probe.terminationStatus == 0 else {
            try? FileManager.default.removeItem(atPath: stagePath)
            onStatusChange?("⚠ New version can't run here")
            return
        }
        // Keep the old binary as a fallback
        let backupPath = currentPath + ".bak"
        try? FileManager.default.removeItem(atPath: backupPath)
        do { try FileManager.default.copyItem(atPath: currentPath, toPath: backupPath) } catch {
            try? FileManager.default.removeItem(atPath: stagePath)
            onStatusChange?("⚠ Install failed (couldn't back up)")
            return
        }
        // rename() is atomic on the same filesystem
        guard rename(stagePath, currentPath) == 0 else {
            onStatusChange?("⚠ Install failed (rename errno \(errno))")
            return
        }

        onStatusChange?("Restarting…")
        // execv skips the `defer` above, so clean up now
        try? FileManager.default.removeItem(at: tmpDir)

        // Flush any pending notifications, then re-exec the new binary
        try? await Task.sleep(nanoseconds: 500_000_000)
        Self.restartApp(path: currentPath)
    }

    // MARK: - Helpers

    /// Creates a new, uniquely named directory (mode 0700) under $XDG_RUNTIME_DIR,
    /// or ~/.cache when that is unset.
    private static func makeStagingDirectory() -> URL? {
        let runtimeDir = ProcessInfo.processInfo.environment["XDG_RUNTIME_DIR"] ?? ""
        let base = runtimeDir.isEmpty
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".cache").path
            : runtimeDir
        try? FileManager.default.createDirectory(atPath: base, withIntermediateDirectories: true)

        var template = Array("\(base)/dexbar-update-XXXXXX".utf8CString)
        guard let path = mkdtemp(&template) else { return nil }
        return URL(fileURLWithPath: String(cString: path), isDirectory: true)
    }

    private static func currentBinaryPath() -> String {
        // /proc/self/exe resolves to the real path of the running binary on Linux
        var buf = [CChar](repeating: 0, count: 4096)
        let len = readlink("/proc/self/exe", &buf, buf.count - 1)
        if len > 0 { return String(cString: buf) }
        return ProcessInfo.processInfo.arguments[0]
    }

    private static func restartApp(path: String) {
        // execv replaces the current process image — the new binary starts fresh
        execv(path, CommandLine.unsafeArgv)
        // execv only returns on failure
        exit(0)
    }
}

/// Returns true if `candidate` is a higher semantic version than `current`.
func isNewer(_ candidate: String, than current: String) -> Bool {
    let a = candidate.split(separator: ".").compactMap { Int($0) }
    let b = current.split(separator: ".").compactMap { Int($0) }
    guard a.count == 3, b.count == 3 else { return false }
    return (a[0], a[1], a[2]) > (b[0], b[1], b[2])
}
