import SwiftUI
import TomKit

/// The calendar feeds screen — Tasks 14–15 port its body and flow tests; for
/// now it is the identified heading marking where they land. The heading
/// identifier "feeds" is the Dart key carried verbatim.
@MainActor
public struct FeedsView: View {
    public init() {}

    public var body: some View {
        Text("Feeds")
            .font(.title)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding()
            .accessibilityIdentifier(TomIdentifiers.feeds)
    }
}
