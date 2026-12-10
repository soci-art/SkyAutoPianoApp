import Combine
import Foundation
import QuartzCore
import SwiftUI

/// The preview player's key lights, on their own: per-key light
/// intensity, 15 entries (1 = lit, 0.35 = afterglow, 0 = dark).
///
/// This lives apart from PreviewStore on purpose (build 14): the
/// store's @Published values are observed wholesale by the
/// Library, Queue, Player and Play pages, so every key-light
/// publish — a strike lights its key at once, ~8–10 a second in
/// a dense song, plus the 100 ms decay sweep — re-evaluated
/// every page, and the Library re-grouped 1093 songs each time.
/// The lights are the only state that ticks that fast, so they
/// get their own object: only StageKeyGrid, ConsoleMiniKeys and
/// the music bar's mini keys observe it, and a light tick can no
/// longer re-render a page. The store drives it (strike on note,
/// decay on the tick, reset on select / pause / natural end);
/// nothing else writes to it.
@available(iOS 17.4, *)
@MainActor
final class PreviewKeyLights: ObservableObject {
    @Published private(set) var levels: [Double] = Array(repeating: 0, count: 15)

    private var firedAt: [CFTimeInterval] = Array(repeating: 0, count: 15)
    /// Last time the decay sweep published (throttled to 100 ms;
    /// strikes light their key at once).
    private var lastPublish: CFTimeInterval = 0

    /// Light the key at once: the strike is the timing signal;
    /// the tick only decays, throttled to 100 ms.
    func strike(key: Int) {
        guard levels.indices.contains(key) else { return }
        levels[key] = 1
        firedAt[key] = CACurrentMediaTime()
    }

    /// The decay sweep: keys fade 1 → 0.35 → 0 by age since their
    /// strike. Publishes at most every 100 ms, and only when a
    /// level actually changed.
    func decayTick() {
        let now = CACurrentMediaTime()
        guard now - lastPublish >= 0.1 else { return }
        lastPublish = now
        var next = levels
        for key in 0 ..< 15 where firedAt[key] > 0 {
            let age = now - firedAt[key]
            next[key] = age < 0.08 ? 1 : age < 0.32 ? 0.35 : 0
        }
        if next != levels {
            levels = next
        }
    }

    /// All lights off at once (song switch / pause / natural
    /// end). `firedAt` is deliberately left alone, exactly as
    /// the store did before the split: a decay sweep after a
    /// resume within 0.32 s may briefly re-light a key, and the
    /// tick stops while paused anyway.
    func reset() {
        levels = Array(repeating: 0, count: 15)
    }
}
