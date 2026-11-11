import Foundation
import Perception

/// Records that the user chose “Set Up Later” on a first-run setup page.
/// Once deferred, the setup flow no longer gates the app: the home tabs show
/// right away, and anything that needs pairing degrades with its own error
/// until the user finishes setup from Settings.
@Perceptible
final class SetupDeferral {
    static let shared = SetupDeferral()

    private enum Key {
        static let isDeferred = "setupDeferred"
    }

    var isDeferred: Bool {
        didSet { PreferenceStore.shared.set(isDeferred, for: Key.isDeferred) }
    }

    private init() {
        isDeferred = PreferenceStore.shared.value(Bool.self, for: Key.isDeferred) ?? false
    }

    func deferSetup() {
        isDeferred = true
    }
}
