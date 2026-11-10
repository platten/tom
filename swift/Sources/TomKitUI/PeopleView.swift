import SwiftUI
import TomKit

/// The people list — Task 10 ports its body and flow tests; for now it is the
/// identified heading marking where the list lands.
@MainActor
public struct PeopleView: View {
    public init() {}

    public var body: some View {
        Text("People")
            .font(.title)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding()
            .accessibilityIdentifier(TomIdentifiers.people)
    }
}
