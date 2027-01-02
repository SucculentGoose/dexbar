#if canImport(CLibNotify)
import CLibNotify
import Foundation

/// Sends desktop notifications via libnotify (D-Bus org.freedesktop.Notifications).
/// Mirrors the cooldown behaviour of the macOS NotificationManager.
final class LinuxNotificationManager: @unchecked Sendable {
    static let shared = LinuxNotificationManager()

    enum AlertType: String {
        case urgentHigh, high, urgentLow, low, risingFast, droppingFast, staleData, monitoringStopped
    }

    private let lock = NSLock()
    private var lastNotified: [String: Date] = [:]
    private let cooldown: TimeInterval = 15 * 60

    private var failed = false

    /// True when the last delivery, or the check for a notification service, failed.
    var deliveryFailed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return failed
    }

    private init() {}

    private func setDeliveryFailed(_ value: Bool) {
        lock.lock()
        failed = value
        lock.unlock()
    }

    /// Asks for the notification service, so a missing one shows before an alert is lost.
    func checkServer() {
        let found = notify_get_server_info(nil, nil, nil, nil)
        if found == 0 {
            fputs("No notification service found; glucose alerts can't be shown\n", stderr)
        }
        setDeliveryFailed(found == 0)
    }

    func send(type: AlertType, title: String, body: String, urgent: Bool = false) {
        lock.lock()
        let now = Date()
        if let last = lastNotified[type.rawValue], now.timeIntervalSince(last) < cooldown {
            lock.unlock()
            return
        }
        lock.unlock()

        let notification = notify_notification_new(title, body, urgent ? "dialog-warning" : "dialog-information")
        if urgent {
            notify_notification_set_urgency(notification, NOTIFY_URGENCY_CRITICAL)
        }
        var gerror: UnsafeMutablePointer<GError>? = nil
        let shown = notify_notification_show(notification, &gerror)
        setDeliveryFailed(gerror != nil || shown == 0)
        if let err = gerror {
            fputs("Notification error: \(String(cString: err.pointee.message))\n", stderr)
            g_error_free(err)
        } else if shown != 0 {
            // Start the cooldown only once delivered, so a failed alert is retried on the next poll.
            lock.lock()
            lastNotified[type.rawValue] = now
            lock.unlock()
        }
        g_object_unref(notification)
    }

    func resetCooldowns() {
        lock.lock()
        lastNotified.removeAll()
        lock.unlock()
    }
}
#endif
