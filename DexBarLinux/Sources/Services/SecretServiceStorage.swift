#if canImport(CLibSecret)
import CLibSecret
import DexBarLinuxBridge
import Foundation

/// Stores and retrieves Dexcom credentials using the Secret Service D-Bus API
/// (KDE Wallet, GNOME Keyring, or any compatible Secret Service provider).
struct SecretServiceStorage {
    private static let schema = "com.dexbar.app"

    // The libsecret calls can block while the keyring waits to be unlocked, so they
    // run off the main thread, which also drives GTK and all timers. The queue is
    // serial so that, for example, a slow delete can't run after a later save.
    private static let queue = DispatchQueue(label: "com.dexbar.keyring")

    static func save(key: String, value: String) async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: dexbar_secret_store(schema, key, value) != 0)
            }
        }
    }

    static func load(key: String) async -> String? {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: loadBlocking(key: key))
            }
        }
    }

    private static func loadBlocking(key: String) -> String? {
        guard let ptr = dexbar_secret_load(schema, key) else { return nil }
        let value = String(cString: ptr)
        secret_password_free(ptr)
        return value
    }

    /// Queued before returning. `completion` is told whether the keyring accepted the delete.
    static func delete(key: String, completion: (@MainActor @Sendable (Bool) -> Void)? = nil) {
        queue.async {
            let removed = dexbar_secret_delete(schema, key) != 0
            Task { @MainActor in completion?(removed) }
        }
    }
}
#endif
