import Perception
import SwiftUI
import UIKit

/// Wireless pairing, moved out of the removed first-run setup flow
/// into Settings (NATIVE-PLAN §2 item 28). The flow itself is the
/// existing one from PairingSetupView: start the PairingSession
/// responder, send the user to Settings › Privacy & Security ›
/// Developer Mode, and let the system present the 6-digit code in
/// the Live Activity (the session's ContinuedTask, §8 item 3 —
/// A-tier, no new extension target) while they type it there.
@available(iOS 17.4, *)
struct PairingSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var alert: AlertState?

    private let pairing = PairingStore.shared
    private let session = Platform.shared.device.pairingSession

    var body: some View {
        WithPerceptionTracking {
            Form {
                Section {
                    LabeledContentCompat {
                        Text(verbatim: pairing.isPaired
                            ? (pairing.device?.name ?? String(localized: "Paired"))
                            : String(localized: "Not Paired"))
                    } label: {
                        Text("Pairing File")
                    }
                }
                if #available(iOS 27, *) {
                    Section {
                        PairingGuideView(hostName: session.hostName)
                        VStack(alignment: .leading, spacing: 10) {
                            SetupStepLine(number: 1, text: Text("Go to Settings › Privacy & Security › Developer Mode."))
                            SetupStepLine(number: 2, text: Text("Tap “\("Pair with \(session.hostName)")”."))
                            SetupStepLine(number: 3, text: Text("Enter the pairing code shown in the Live Activity."))
                        }
                        switch session.state {
                        case .code(let pin):
                            Text(verbatim: PairingSession.grouped(pin))
                                .font(.system(size: 40, weight: .semibold, design: .monospaced))
                                .minimumScaleFactor(0.5)
                                .lineLimit(1)
                                .textSelection(.enabled)
                                .padding(.vertical, 4)
                        case .waiting:
                            InlineProgress("Waiting for Settings")
                        case .idle, .failed:
                            EmptyView()
                        }
                        if session.isInProgress {
                            Button(role: .destructive) {
                                session.cancel()
                            } label: {
                                Text("Cancel")
                            }
                        } else {
                            Button {
                                pairInSettings()
                            } label: {
                                Text("Pair in Settings")
                                    .fontWeight(.semibold)
                            }
                        }
                    }
                } else {
                    Section {
                        Text("Wireless pairing needs iOS 27 or later. On this device, import a pairing file instead.")
                    }
                }
            }
            .navigationTitle("Wireless Pairing")
            .alert(problemAlert)
            .onChangeCompat(of: pairing.revision) {
                if pairing.isPaired {
                    dismiss()
                }
            }
        }
    }

    private var problemAlert: Binding<AlertState?> {
        Binding {
            if let alert {
                return alert
            }
            if case .failed(let problem) = session.state {
                return AlertState(problem.title, errorMessage: problem.message)
            }
            return nil
        } set: { state in
            guard state == nil else { return }
            alert = nil
            session.acknowledgeFailure()
        }
    }

    private func pairInSettings() {
        session.start()
        AppLogLine("Pairing", "wireless pairing start, in progress: \(session.isInProgress)")
        guard session.isInProgress else { return }
        Task {
            if let url = URL(string: "App-Prefs:"), await UIApplication.shared.open(url) { return }
            if let url = URL(string: UIApplication.openSettingsURLString) {
                _ = await UIApplication.shared.open(url)
            }
        }
    }
}
