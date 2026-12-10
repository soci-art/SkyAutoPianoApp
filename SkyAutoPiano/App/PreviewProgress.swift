import Combine
import Foundation
import SwiftUI

/// The preview player's progress, on its own (build 15): the
/// position publishes 5 times a second while a song plays, and
/// every page that observes the preview store re-evaluates on
/// each publish — the Library re-runs its list, the Play page
/// re-runs its cards, the Queue re-runs its rows — while the
/// user is scrolling. Only the Player's progress bar reads the
/// position, so it gets its own object, exactly like the key
/// lights in build 14: only the progress bar observes it, and a
/// progress tick can no longer re-render a page. The store
/// drives it (set on the throttled tick, reset on select /
/// pause / natural end); nothing else writes to it.
@available(iOS 17.4, *)
@MainActor
final class PreviewProgress: ObservableObject {
    @Published private(set) var positionMs: Double = 0

    func set(_ value: Double) {
        positionMs = value
    }
}
