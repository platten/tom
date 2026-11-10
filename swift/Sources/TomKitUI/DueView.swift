import SwiftUI
import TomKit

/// The due queue — Dart's home screen. Task 9 ports its body and flow tests;
/// for now it is the identified heading marking where the queue lands.
@MainActor
public struct DueView: View {
    public init() {}

    public var body: some View {
        Text("Due")
            .font(.title)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding()
            .accessibilityIdentifier(TomIdentifiers.due)
    }
}
