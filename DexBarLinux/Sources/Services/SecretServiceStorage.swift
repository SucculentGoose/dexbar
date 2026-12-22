#if canImport(CLibSecret)
import CLibSecret
import DexBarLinuxBridge
import Foundation

/// Stores and retrieves Dexcom credentials using the Secret Service D-Bus API
/// (KDE Wallet, GNOME Keyring, or any compatible Secret Service provider).
struct SecretServiceStorage {
    private static let schema = "com.dexbar.app"

    // The libsecret calls can block while the keyring waits to be unlocked, so they
    // run off the main thread, which also drives GTK and all timers.
    static func save(key: String, value: String) async -> Bool {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(returning: dexbar_secret_store(schema, key, value) != 0)
            }
        }
    }

    static func load(key: String) async -> String? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global().async {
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

    static func delete(key: String) {
        // Off the main thread for the same reason as save and load.
        DispatchQueue.global().async {
            dexbar_secret_delete(schema, key)
        }
    }
}
#endif
