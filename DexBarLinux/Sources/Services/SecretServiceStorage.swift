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

    enum LookupResult: Sendable {
        case found(String)
        case notFound
        case failed
    }

    static func load(key: String) async -> String? {
        guard case .found(let value) = await lookup(key: key) else { return nil }
        return value
    }

    /// Like `load`, but tells an empty keyring apart from one that couldn't be read.
    static func lookup(key: String) async -> LookupResult {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: lookupBlocking(key: key))
            }
        }
    }

    private static func lookupBlocking(key: String) -> LookupResult {
        var failed: Int32 = 0
        guard let ptr = dexbar_secret_load(schema, key, &failed) else {
            return failed != 0 ? .failed : .notFound
        }
        let value = String(cString: ptr)
        secret_password_free(ptr)
        return .found(value)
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
