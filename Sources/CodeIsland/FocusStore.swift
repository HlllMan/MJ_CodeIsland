import SwiftUI
import CodeIslandCore

/// A session the user singled out on the "Focus" page of the expanded list.
///
/// A muted session is left off that page. A starred one is followed without
/// a place of its own. A ranked one is followed with a place: ranks are a
/// chain, so a session keeps its place even after another focused session
/// disappears.
enum FocusEntry: Equatable {
    case muted
    case starred
    case priority(index: Int)

    /// The value written to `FocusStore`.
    var stored: String {
        switch self {
        case .muted: return "muted"
        case .starred: return "star"
        case .priority(let index): return "priority:\(index)"
        }
    }

    /// Unknown or malformed values read as "not focused": a stray value left
    /// in defaults drops the session out of the page instead of crashing.
    init?(stored: String) {
        switch stored {
        case "muted":
            self = .muted
        case "star":
            self = .starred
        default:
            guard stored.hasPrefix("priority:"),
                  let index = Int(stored.dropFirst("priority:".count)),
                  index >= 0 else { return nil }
            self = .priority(index: index)
        }
    }

    var isMuted: Bool { self == .muted }

    var rank: Int? {
        if case .priority(let index) = self { return index }
        return nil
    }
}

/// The Focus page's per-session state, kept in the app's defaults under one
/// key so a session's mark survives a restart.
///
/// Dumped whole on every change: the store holds one small value per session
/// the user singled out, and these edits are a click each.
@MainActor
@Observable
final class FocusStore {
    static let key = "focusEntries"
    /// The store the panel's header tab and list share.
    static let shared = FocusStore()

    private(set) var entries: [String: FocusEntry]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.entries = Self.load(from: defaults)
    }

    private static func load(from defaults: UserDefaults) -> [String: FocusEntry] {
        guard let raw = defaults.dictionary(forKey: key) else { return [:] }
        return raw.compactMapValues { value in
            guard let stored = value as? String else { return nil }
            return FocusEntry(stored: stored)
        }
    }

    private func persist() {
        if entries.isEmpty {
            defaults.removeObject(forKey: Self.key)
        } else {
            defaults.set(entries.mapValues(\.stored), forKey: Self.key)
        }
    }

    // MARK: Reads

    func entry(for sessionId: String) -> FocusEntry? { entries[sessionId] }

    func isMuted(_ sessionId: String) -> Bool { entries[sessionId]?.isMuted == true }

    /// The rank chain, in rank order.
    var rankedIds: [String] {
        var ranked: [(id: String, place: Int)] = []
        for (id, entry) in entries {
            if let place = entry.rank { ranked.append((id, place)) }
        }
        ranked.sort { $0.place == $1.place ? $0.id < $1.id : $0.place < $1.place }
        return ranked.map(\.id)
    }

    /// Every followed session, muted ones left out: ranked ones in rank
    /// order, then plain stars.
    var sortedEntryIds: [String] {
        rankedIds + entries.keys
            .filter { entries[$0] == .starred }
            .sorted()
    }

    // MARK: Writes

    func assign(_ entry: FocusEntry, to sessionId: String) {
        entries[sessionId] = entry
        persist()
    }

    func remove(_ sessionId: String) {
        entries.removeValue(forKey: sessionId)
        persist()
    }

    /// Follow `sessionId` at the end of the rank chain.
    func appendToRank(_ sessionId: String) {
        assignRank(rankedIds.count, to: sessionId)
    }

    /// Put `sessionId` at `rank`, sliding the ranked entries at and past that
    /// point one down. A plain star at that spot has no place to move to and
    /// stays a star.
    func assignRank(_ rank: Int, to sessionId: String) {
        var chain = rankedIds
        chain.removeAll { $0 == sessionId }
        let slot = max(0, min(rank, chain.count))
        chain.insert(sessionId, at: slot)
        for (index, id) in chain.enumerated() {
            entries[id] = .priority(index: index)
        }
        persist()
    }

    // MARK: Moving rows

    /// Move `sessionId` directly above `target` in the rank chain; nil (or a
    /// target that isn't ranked) puts it at the end. A row dropped on its
    /// own place keeps it.
    func moveInRank(_ sessionId: String, before target: String?) {
        guard target != sessionId else { return }
        var chain = rankedIds
        chain.removeAll { $0 == sessionId }
        let index = target.flatMap { chain.firstIndex(of: $0) } ?? chain.count
        chain.insert(sessionId, at: index)
        for (offset, id) in chain.enumerated() {
            entries[id] = .priority(index: offset)
        }
        persist()
    }
}

/// The Focus page's order: stopped sessions first (their turn ended and
/// nothing is running — the thing the user comes back for), then each stop
/// tier by rank, then recent activity.
enum FocusDisplayOrder {
    @MainActor
    static func order(
        store: FocusStore,
        sessions: [String: SessionSnapshot],
        isStopped: (SessionSnapshot) -> Bool
    ) -> [String] {
        let visible = store.sortedEntryIds.filter { sessions[$0] != nil }
        guard !visible.isEmpty else { return [] }

        let rank = Dictionary(uniqueKeysWithValues: visible.map { ($0, store.entry(for: $0)?.rank) })
        let stopped = Dictionary(uniqueKeysWithValues: visible.map { ($0, sessions[$0].map(isStopped) ?? false) })

        return visible.sorted { a, b in
            let sa = stopped[a] ?? false, sb = stopped[b] ?? false
            if sa != sb { return sa }
            let ra = rank[a] ?? nil, rb = rank[b] ?? nil
            switch (ra, rb) {
            case let (ra?, rb?):
                if ra != rb { return ra < rb }
            case (.some, nil):
                return true
            case (nil, .some):
                return false
            case (nil, nil):
                break
            }
            let aa = sessions[a]?.lastActivity ?? .distantPast
            let ab = sessions[b]?.lastActivity ?? .distantPast
            if aa != ab { return aa > ab }
            return a < b
        }
    }
}

/// Header tab labels. The expanded header has room for the short pair; both
/// are drawn in the 5×7 pixel font, which is Latin capitals only.
enum FocusTabLayout {
    static let fullLabel = "FOCUS"
    static let shortLabel = "FOC"
}
