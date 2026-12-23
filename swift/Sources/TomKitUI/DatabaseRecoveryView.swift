import AppKit
import SwiftUI
import TomKit

/// Shown when the database cannot be opened. Offers recovery from the
/// latest auto backup, a fresh empty database, or a manual JSON backup
/// import. `onRecovered` is called with a newly built `AppModel`.
public struct DatabaseRecoveryView: View {
    public let message: String
    public let storeDirectory: URL
    public let onRecovered: @MainActor (AppModel) -> Void

    @State private var error: String?

    public init(
        message: String,
        storeDirectory: URL,
        onRecovered: @escaping @MainActor (AppModel) -> Void
    ) {
        self.message = message
        self.storeDirectory = storeDirectory
        self.onRecovered = onRecovered
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("TOM could not open its database")
                .pageTitle()
            Text(message)
                .foregroundStyle(.secondary)
            if let error {
                Text(error)
                    .foregroundStyle(.red)
            }
            VStack(alignment: .leading, spacing: 8) {
                Button("Retry from backup") { retryFromBackup() }
                    .accessibilityIdentifier(TomIdentifiers.recoveryRetryBackup)
                Button("Initialize new database") { initializeNew() }
                    .accessibilityIdentifier(TomIdentifiers.recoveryInitialize)
                Button("Import backup…") { importBackup() }
                    .accessibilityIdentifier(TomIdentifiers.recoveryImport)
            }
        }
        .padding(24)
        .frame(minWidth: 720, minHeight: 560, alignment: .leading)
    }

    private var storePath: String { storeDirectory.path }

    private func retryFromBackup() {
        error = nil
        do {
            let bridge = try Bridge.load()
            // Use a throwaway in-memory service to call the recovery wire.
            let probe = try openInMemoryTom(bridge: bridge)
            try probe.recoverFromBackup(path: storePath)
            probe.close()
            let service = try openTomStore(bridge: bridge, storeDirectory: storeDirectory)
            onRecovered(AppModel(bridge: bridge, service: service))
        } catch {
            self.error = "\(error)"
        }
    }

    private func initializeNew() {
        let alert = NSAlert()
        alert.messageText = "Initialize a new database?"
        alert.informativeText = "The current database will be deleted and replaced with an empty one. This cannot be undone."
        alert.addButton(withTitle: "Initialize")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        error = nil
        do {
            let bridge = try Bridge.load()
            let probe = try openInMemoryTom(bridge: bridge)
            try probe.initializeNewDatabase(path: storePath)
            probe.close()
            let service = try openTomStore(bridge: bridge, storeDirectory: storeDirectory)
            onRecovered(AppModel(bridge: bridge, service: service))
        } catch {
            self.error = "\(error)"
        }
    }

    private func importBackup() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        error = nil
        do {
            let text = try String(contentsOf: url, encoding: .utf8)
            let bridge = try Bridge.load()
            let probe = try openInMemoryTom(bridge: bridge)
            _ = try probe.checkRestoreJson(text: text)
            probe.close()
            // Initialize fresh, then restore the imported backup into it.
            let probe2 = try openInMemoryTom(bridge: bridge)
            try probe2.initializeNewDatabase(path: storePath)
            probe2.close()
            let service = try openTomStore(bridge: bridge, storeDirectory: storeDirectory)
            _ = try service.restoreJson(text: text)
            onRecovered(AppModel(bridge: bridge, service: service))
        } catch {
            self.error = "\(error)"
        }
    }
}
