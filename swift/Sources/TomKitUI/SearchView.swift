import SwiftUI
import TomKit

/// The search screen — Task 13 ports its body, its query field, and its flow
/// tests; for now it is the identified heading marking where they land. The
/// heading identifier "search" is the Dart key carried verbatim.
@MainActor
public struct SearchView: View {
    public init() {}

    public var body: some View {
        Text("Search")
            .font(.title)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding()
            .accessibilityIdentifier(TomIdentifiers.search)
    }
}
