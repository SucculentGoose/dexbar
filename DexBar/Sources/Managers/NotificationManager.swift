import UserNotifications
import Foundation

actor NotificationManager {
    static let shared = NotificationManager()

    // Track last notification time per alert type to avoid spamming
    private var lastNotified: [AlertType: Date] = [:]
    private let cooldown: TimeInterval = 15 * 60 // 15 minutes between same-type alerts

    enum AlertType: String {
        case urgentHigh, high, urgentLow, low, risingFast, droppingFast, staleData, monitoringStopped
    }

    func requestPermission() async {
        let center = UNUserNotificationCenter.current()
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            if !granted {
                NSLog("DexBar: notification permission not granted; glucose alerts will not be shown")
            }
        } catch {
            NSLog("DexBar: notification permission request failed: \(error.localizedDescription)")
        }
    }

    /// False when macOS won't treat this build's alerts as time-sensitive (no entitlement).
    func isTimeSensitiveSupported() async -> Bool {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.timeSensitiveSetting != .notSupported)
            }
        }
    }

    func send(type: AlertType, title: String, body: String, isCritical: Bool = false) async {
        let now = Date()
        if let last = lastNotified[type], now.timeIntervalSince(last) < cooldown {
            return // still in cooldown
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if isCritical {
            content.interruptionLevel = .timeSensitive
        }

        let request = UNNotificationRequest(
            identifier: "\(type.rawValue)-\(now.timeIntervalSince1970)",
            content: content,
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
            lastNotified[type] = now
        } catch {
            NSLog("DexBar: could not show notification: \(error.localizedDescription)")
        }
    }

    func resetCooldowns() {
        lastNotified.removeAll()
    }
}
