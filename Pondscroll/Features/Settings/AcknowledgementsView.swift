//
//  AcknowledgementsView.swift
//  Pondscroll
//

import SwiftUI

/// Credits and the licence text for what ships inside the app.
struct AcknowledgementsView: View {

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Readability.js")
                        .font(.headline)
                    Text("Copyright (c) 2010 Arc90 Inc. Maintained by Mozilla. Used under the Apache License, Version 2.0.")
                        .font(.subheadline)
                    Text(AppContact.readabilityLicense() ?? "https://www.apache.org/licenses/LICENSE-2.0")
                        .font(.footnote)
                        .textSelection(.enabled)
                        .accessibilityIdentifier("settings.acknowledgements.license")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
            .navigationTitle("Acknowledgements")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .accessibilityIdentifier("settings.acknowledgements.done")
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 480)
        #endif
    }
}
