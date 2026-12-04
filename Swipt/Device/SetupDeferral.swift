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
        static let tutorialDone = "tutorialDone"
    }

    var isDeferred: Bool {
        didSet { PreferenceStore.shared.set(isDeferred, for: Key.isDeferred) }
    }

    /// The first-run tutorial (spec item 8) has been finished or
    /// skipped. Until then, entering the main app routes through it
    /// once (after the setup pages); it stays re-enterable from
    /// Settings afterwards.
    var tutorialDone: Bool {
        didSet { PreferenceStore.shared.set(tutorialDone, for: Key.tutorialDone) }
    }

    private init() {
        isDeferred = PreferenceStore.shared.value(Bool.self, for: Key.isDeferred) ?? false
        tutorialDone = PreferenceStore.shared.value(Bool.self, for: Key.tutorialDone) ?? false
    }

    func markTutorialDone() {
        tutorialDone = true
    }

    func deferSetup() {
        isDeferred = true
    }

    /// Undo a deferral: the first-run gate in HomeView takes over
    /// again and walks the user through the remaining setup.
    func resumeSetup() {
        isDeferred = false
    }
}
