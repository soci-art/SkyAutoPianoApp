import Perception
import SwiftUI
import UIKit

// The first-run setup gate (the intercepting SetupView stack) was
// removed with the full native pass (NATIVE-PLAN §5 items 5–7): a
// fresh install now lands straight on the tabs, pairing lives in
// Settings ("Pairing & Connection"), and the home page's connection
// section shows the LocalDevVPN / pairing state. The automated
// `--setup` entry below is a test hook, not a user gate, and stays.

struct AutomatedSetupView: View {
    static let isRequested = ProcessInfo.processInfo.arguments.contains("--setup")

    let finished: () -> Void

    var body: some View {
        SetupPage("gearshape.2", Text("Setting Up SkyAutoPiano")) {
            ProgressView()
                .controlSize(.large)
        } actions: {
        }
        .task {
            Task {
                await SetupPermissions.request()
                finished()
            }
            do {
                try await Task.sleep(nanoseconds: 60_000_000_000)
                finished()
            } catch {}
        }
    }
}

struct LoopbackSetupView: View {
    let next: () -> Void
    var deferSetup: (() -> Void)? = nil

    private static let localDevVPN = URL(string: "localdevvpn://")!
    private static let localDevVPNStore = URL(string: "https://apps.apple.com/app/id6755608044")!

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var hasLocalDevVPN = false

    private let device = Platform.shared.device

    var body: some View {
        SetupPage(
            device.usesCellular ? "antenna.radiowaves.left.and.right.slash" : "network",
            device.usesCellular ? Text("Unsupported Network") : Text("Loopback VPN"),
            description: device.usesCellular
                ? Text("SkyAutoPiano only stops working on cellular data, due to Apple’s restrictions on developer services.")
                : Text("SkyAutoPiano needs a loopback VPN to connect to developer services.")
        ) {
        } actions: {
            if !device.usesCellular {
                if hasLocalDevVPN {
                    SetupPrimaryButton(title: Text("Open LocalDevVPN")) { openURL(Self.localDevVPN) }
                } else {
                    SetupPrimaryButton(title: Text("Get LocalDevVPN")) { openURL(Self.localDevVPNStore) }
                }
            }
            if let deferSetup {
                SetupSecondaryButton(title: Text("Set Up Later"), action: deferSetup)
            }
        }
        .onChangeCompat(of: scenePhase == .active, initial: true) { active in
            guard active else { return }
            hasLocalDevVPN = UIApplication.shared.canOpenURL(Self.localDevVPN)
        }
        .onChangeCompat(of: device.tunnelFound == true, initial: true) { found in
            if found {
                next()
            }
        }
    }
}
