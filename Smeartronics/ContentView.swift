//
//  ContentView.swift
//  Smeartronics
//
//  Created by Ric Messier on 9/11/26.
//

import AudioToolbox
import SwiftUI

/// The containing app exists to host the Audio Unit extension and to answer one
/// question: is the plugin installed and working? It deliberately does not embed the
/// plugin's own interface — that belongs in a DAW, and showing it here made the
/// window look like a screenshot of something rather than a status report.
struct ContentView: View {
    let hostModel: AudioUnitHostModel
    @State private var isLogPresented = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Divider()
            statusList
            Divider()
            footer
        }
        .padding(22)
        .frame(minWidth: 460, idealWidth: 500, minHeight: 400)
        .sheet(isPresented: $isLogPresented) {
            ValidationLogView(log: hostModel.currentValidationData,
                              isPresented: $isLogPresented)
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 14) {
            Image("LargeIcon")
                .resizable()
                .interpolation(.high)
                .frame(width: 60, height: 60)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text("Smeartronics")
                    .font(.title2.weight(.semibold))
                Text("Audio Unit effect · \(hostModel.auValString)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
    }

    // MARK: - Status

    private var statusList: some View {
        VStack(alignment: .leading, spacing: 12) {
            if hostModel.audioUnitCrashed {
                StatusRow(state: .bad,
                          title: "The Audio Unit crashed",
                          detail: "Quit and relaunch this app to try again.")
            }

            StatusRow(state: installedState,
                      title: installedTitle,
                      detail: installedDetail)

            StatusRow(state: loadedState,
                      title: "Loads into a host",
                      detail: loadedDetail)

            StatusRow(state: validationState,
                      title: "Passes auval validation",
                      detail: validationDetail,
                      action: hostModel.currentValidationData == nil ? nil : ("View log", { isLogPresented = true }))

            // A single plain-language summary under the list, so the window always
            // states where it got to without having to read the icons.
            Text(hostModel.stage.label)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.top, 2)
        }
    }

    // Exactly one row shows a spinner: the step actually in progress. Steps not yet
    // reached stay dashed rather than claiming a result they do not have.

    private var installedState: StatusRow.State {
        if hostModel.installed != nil { return .good }
        switch hostModel.stage {
        case .searching:    return .working
        case .notInstalled: return .bad
        default:            return .unknown
        }
    }

    private var installedTitle: String {
        if hostModel.installed != nil { return "Installed" }
        return hostModel.stage == .searching
            ? "Checking whether the Audio Unit is installed"
            : "Not registered with the system"
    }

    private var installedDetail: String {
        if let installed = hostModel.installed {
            return "\(installed.name) · version \(installed.version)"
                + (installed.isSandboxSafe ? " · sandbox safe" : "")
        }
        if hostModel.stage == .searching {
            return "Asking the system what it has registered for \(hostModel.auValString)."
        }
        return "macOS registers the extension when this app is launched from its build location. "
             + "If you have just moved or rebuilt it, run it once more from Xcode."
    }

    private var loadedState: StatusRow.State {
        if hostModel.viewModel.viewController != nil { return .good }
        switch hostModel.stage {
        case .loading:            return .working
        case .failed:             return .bad
        case .notInstalled:       return .unknown
        case .ready, .validating: return .bad
        case .searching:          return .unknown
        }
    }

    private var loadedDetail: String {
        if hostModel.viewModel.viewController != nil {
            return "Instantiated successfully with its interface."
        }
        if case .failed(let reason) = hostModel.stage { return reason }
        if hostModel.stage == .loading { return "Creating an instance of the plugin." }
        if hostModel.stage == .notInstalled { return "Waiting until the plugin is installed." }
        return hostModel.viewModel.message
    }

    private var validationState: StatusRow.State {
        if let result = hostModel.validationResult {
            return result == .passed ? .good : .bad
        }
        return hostModel.stage == .validating ? .working : .unknown
    }

    private var validationDetail: String {
        guard let result = hostModel.validationResult else {
            return hostModel.stage == .validating
                ? "Running Apple's validation suite. This takes a few seconds."
                : "Not run yet."
        }
        return result == .passed
            ? "Apple's validation suite reports no problems."
            : "Validation reported problems. Open the log for details."
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            if hostModel.installed != nil {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Where to find it")
                        .font(.callout.weight(.semibold))
                    Text("In your DAW, look under Audio Units → WasHere Associates → Smeartronics.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                if hostModel.viewModel.showAudioControls {
                    Button {
                        hostModel.isPlaying ? hostModel.stopPlaying() : hostModel.startPlaying()
                    } label: {
                        Label(hostModel.isPlaying ? "Stop test audio" : "Play test audio",
                              systemImage: hostModel.isPlaying ? "stop.fill" : "play.fill")
                    }
                    .disabled(hostModel.viewModel.viewController == nil)
                }

                Button("Check again") {
                    hostModel.refreshInstallationStatus()
                }

                Spacer(minLength: 0)
            }

            if hostModel.viewModel.showMIDIContols {
                Text("MIDI input enabled.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// One line of the status list: a state dot, a title, a supporting sentence, and an
/// optional button.
struct StatusRow: View {
    enum State {
        case good, bad, working, unknown
    }

    let state: State
    let title: String
    let detail: String
    var action: (String, () -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            indicator
                .frame(width: 18, height: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 0)

            if let action {
                Button(action.0, action: action.1)
                    .controlSize(.small)
            }
        }
    }

    @ViewBuilder
    private var indicator: some View {
        switch state {
        case .good:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .bad:
            Image(systemName: "xmark.circle.fill").foregroundStyle(.red)
        case .working:
            ProgressView().controlSize(.small)
        case .unknown:
            Image(systemName: "circle.dashed").foregroundStyle(.secondary)
        }
    }
}

#Preview {
    ContentView(hostModel: AudioUnitHostModel())
}
