import Foundation
import ServiceManagement

/// Who can put TOM on the login clock and read whether it stands there. The
/// seam's job is the same `NotificationArming`'s: a test cannot move the
/// system's login items, but it can record its own.
public protocol LaunchAtLogin: Sendable {
    /// Whether the app stands on the login clock.
    var isEnabled: Bool { get }

    /// Puts the app on (or takes it off) the login clock. Throws the service's
    /// own failure — the caller logs and lets the checkmark re-read.
    func setEnabled(_ enabled: Bool) throws
}

/// The production implementation: `SMAppService.mainApp`, sandbox-safe (the
/// release profile keeps the sandbox), macOS 13+. The login item points at
/// the bundle the app runs from — a dev build registered from DerivedData is
/// the honest behavior, not a bug to fix.
public final class SystemLaunchAtLogin: LaunchAtLogin, @unchecked Sendable {
    // The same tell the notification center needed: an app's main bundle is a
    // `.app`; the xctest host's main bundle is a tool directory. Outside an
    // app every call is inert — the toggle's checkmark reads false and a flip
    // lands nowhere, which is exactly the shape the tests want.
    private static let supported = Bundle.main.bundlePath.hasSuffix(".app")

    public init() {}

    public var isEnabled: Bool {
        guard Self.supported else { return false }
        return SMAppService.mainApp.status == .enabled
    }

    public func setEnabled(_ enabled: Bool) throws {
        guard Self.supported else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
    }
}
