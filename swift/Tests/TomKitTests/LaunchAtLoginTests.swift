import ServiceManagement
import XCTest

@testable import TomKit

/// The login clock's seam: the system side is inert outside an app (the same
/// tell the notification center needed), so what the tests pin is the seam's
/// contract — the status the toggle reads, the flip it calls, and the throw
/// path that leaves the checkmark to re-read.
@MainActor
final class LaunchAtLoginTests: XCTestCase {
    /// Records the flips and scripts the status; the shape the status menu's
    /// toggle rides.
    final class FakeLaunchAtLogin: LaunchAtLogin, @unchecked Sendable {
        private let lock = NSLock()
        private var enabled: Bool
        private var flips: [Bool] = []
        let thrown: Error?

        init(enabled: Bool = false, thrown: Error? = nil) {
            self.enabled = enabled
            self.thrown = thrown
        }

        var isEnabled: Bool { lock.withLock { enabled } }

        func setEnabled(_ enabled: Bool) throws {
            if let thrown { throw thrown }
            lock.withLock { self.flips.append(enabled); self.enabled = enabled }
        }

        var flipsNow: [Bool] { lock.withLock { flips } }
    }

    /// The witness (the spec's builder item): what does
    /// `SMAppService.mainApp` do in the xctest host? A trap says so by taking
    /// the run down — and the `supported` guard is load-bearing; an answer
    /// leaves the guard standing as the notification center's precedent.
    func testSystemStatusWitness() {
        _ = SMAppService.mainApp.status
    }

    /// Outside an app — the xctest host's main bundle is a tool directory —
    /// the seam is inert: the checkmark reads false and a flip lands nowhere,
    /// throwing nothing.
    func testSystemSeamIsInertOutsideTheApp() throws {
        let seam = SystemLaunchAtLogin()
        XCTAssertFalse(seam.isEnabled)
        XCTAssertNoThrow(try seam.setEnabled(true))
        XCTAssertNoThrow(try seam.setEnabled(false))
    }

    /// The model exposes the seam it was handed: the status menu reads
    /// `model.launchAtLogin`, so the injection is the whole wiring.
    func testAppModelOwnsTheLaunchAtLoginSeam() throws {
        try skipUnlessBridgeBuilt()
        let (bridge, service) = try TestSupport.makeInMemoryPair()
        defer { service.close() }
        let fake = FakeLaunchAtLogin()
        let model = AppModel(
            bridge: bridge, service: service,
            scheduler: FakeScheduler(), launchAtLogin: fake
        )
        XCTAssertTrue((model.launchAtLogin as? FakeLaunchAtLogin) === fake)
        XCTAssertFalse(model.launchAtLogin.isEnabled)
    }

    /// The flip path the toggle rides: a recorded flip moves the status, and
    /// a service failure throws to the caller — the log's business, not the
    /// seam's — leaving the status where it stood.
    func testFlipMovesTheStatusAndAThrowLeavesIt() throws {
        let fake = FakeLaunchAtLogin()
        try fake.setEnabled(true)
        XCTAssertTrue(fake.isEnabled)
        XCTAssertEqual(fake.flipsNow, [true])

        struct LoginFailure: Error {}
        let failing = FakeLaunchAtLogin(thrown: LoginFailure())
        XCTAssertThrowsError(try failing.setEnabled(true))
        XCTAssertFalse(failing.isEnabled)
        XCTAssertTrue(failing.flipsNow.isEmpty)
    }
}
