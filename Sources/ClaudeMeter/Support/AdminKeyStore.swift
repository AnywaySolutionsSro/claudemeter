import ClaudeMeterCore
import Foundation
import os

/// Failures specific to storing the admin key.
enum AdminKeyStoreError: Error, LocalizedError, Equatable {
    /// Deletion reported success but the key is still readable.
    case stillPresent

    var errorDescription: String? {
        switch self {
        case .stillPresent:
            "The key is still stored in the Keychain."
        }
    }
}

/// Owns the Claude Console **Admin API key** in ClaudeMeter's own Keychain item.
///
/// The key is never returned to a view — callers ask `hasKey` to decide what to render,
/// and only `CostClient` ever reads the value.
struct AdminKeyStore {
    static let service = "com.jakubzak.claudemeter.adminkey"
    static let account = "default"

    private static let log = Logger(
        subsystem: "com.jakubzak.claudemeter", category: "adminkey",
    )

    /// The data-protection keychain is tried first; when it fails (see below) it is
    /// written off for the rest of the process, so the cost tick doesn't repeat a doomed
    /// read + migration write — and its log line — on every fetch.
    private static let dataProtectionUnavailable = OSAllocatedUnfairLock(initialState: false)

    /// The data-protection keychain is tried first, the legacy login keychain is the
    /// fallback — where the key ends up in every shipped build. That is a reviewed,
    /// accepted trade-off (CLAUDE.md, "API spend"): don't reopen it.
    ///
    /// **The fallback is not optional.** The data-protection keychain requires
    /// `com.apple.application-identifier`, which only comes with a provisioning profile —
    /// a **Developer ID release build does not have one** (and, since the unused App Group
    /// entitlement was dropped, neither does a dev build) — writes there fail with
    /// `errSecMissingEntitlement`. Storing only in the data-protection keychain therefore
    /// works locally and silently breaks saving the key in every shipped build.
    private let keychain = Keychain(service: service, dataProtection: true)
    private let legacyKeychain = Keychain(service: service)

    private var dataProtectionUsable: Bool { !Self.dataProtectionUnavailable.withLock { $0 } }

    /// Existence only — deliberately does NOT read the secret. Reading the value is
    /// authorization-gated and prompts for the login password; this is called from SwiftUI
    /// bodies that re-evaluate every second.
    var hasKey: Bool {
        (dataProtectionUsable && keychain.exists(account: Self.account))
            || legacyKeychain.exists(account: Self.account)
    }

    func load() -> AdminKey? {
        if dataProtectionUsable, let key = read(from: keychain) { return key }
        // Migrate a key written by a build that used the legacy login keychain.
        guard let legacy = read(from: legacyKeychain) else { return nil }
        guard dataProtectionUsable else { return legacy }
        do {
            try keychain.write(Data(legacy.raw.utf8), account: Self.account)
            try? legacyKeychain.delete(account: Self.account)
            Self.log.notice("migrated admin key to the data-protection keychain")
        } catch {
            Self.markDataProtectionUnavailable(error)
        }
        return legacy
    }

    func save(_ key: AdminKey) throws {
        let data = Data(key.raw.utf8)
        if dataProtectionUsable {
            do {
                try keychain.write(data, account: Self.account)
                try? legacyKeychain.delete(account: Self.account)
                Self.log.notice("admin key stored in the data-protection keychain")
                return
            } catch {
                // No application-identifier (Developer ID build) — fall back rather than
                // leaving the user unable to save a key at all.
                Self.markDataProtectionUnavailable(error)
            }
        }
        try legacyKeychain.write(data, account: Self.account)
        Self.log.notice("admin key stored in the legacy keychain (fallback)")
    }

    /// Throws rather than swallowing: reporting "removed" for a key that is still stored
    /// leaves the user believing a full-org-admin credential is gone — exactly the belief
    /// that stops them revoking it in the Console.
    func clear() throws {
        // Both stores: a key may live in either, depending on how the build was signed.
        // The data-protection delete fails with `errSecMissingEntitlement` (-34018) in a
        // Developer ID build even when nothing is stored there — a thrown error here
        // would make "Remove" impossible in every shipped build. The `hasKey` check
        // below is what guarantees honesty, so this delete is best-effort.
        if dataProtectionUsable {
            do {
                try keychain.delete(account: Self.account)
            } catch {
                Self.markDataProtectionUnavailable(error)
            }
        }
        try legacyKeychain.delete(account: Self.account)
        guard !hasKey else { throw AdminKeyStoreError.stillPresent }
    }

    /// Only the missing entitlement is permanent; anything else is logged and the
    /// data-protection keychain is tried again next time (a key may well live there in
    /// a dev build, and writing it off would hide it from `hasKey`).
    private static func markDataProtectionUnavailable(_ error: Error) {
        guard case KeychainError.unexpectedStatus(errSecMissingEntitlement) = error else {
            log.notice("data-protection keychain failed: \(String(describing: error), privacy: .public)")
            return
        }
        let first = dataProtectionUnavailable.withLock { unavailable in
            defer { unavailable = true }
            return !unavailable
        }
        guard first else { return }
        log.notice(
            "data-protection keychain unavailable, using the login keychain for this run: \(String(describing: error), privacy: .public)",
        )
    }

    private func read(from keychain: Keychain) -> AdminKey? {
        guard
            let data = try? keychain.read(account: Self.account),
            let raw = String(data: data, encoding: .utf8)
        else {
            return nil
        }
        return AdminKey(raw)
    }
}
