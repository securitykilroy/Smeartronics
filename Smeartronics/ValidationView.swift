//
//  ValidationView.swift
//  Smeartronics
//
//  Created by Ric Messier on 9/11/26.
//

import SwiftUI
import AudioToolbox

/// The raw auval output, shown on demand. It is long and technical, so it stays
/// behind a button rather than occupying the main window.
struct ValidationLogView: View {
    let log: String?
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Validation log")
                    .font(.headline)
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }

            ScrollView {
                Text(log ?? "Validation produced no output, which usually means it crashed.")
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        }
        .padding(18)
        .frame(minWidth: 560, minHeight: 420)
    }
}
