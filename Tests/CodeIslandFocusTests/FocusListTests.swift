import Foundation
import Testing
@testable import CodeIsland
@testable import CodeIslandCore

/// The focus page's store and order. Swift Testing rather than XCTest: the
/// XCTest suites need Xcode, and this target runs on the command-line tools.
@MainActor
struct FocusListTests {

    // MARK: - Store

    private func makeDefaults() -> UserDefaults {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func focusRoundTrips() {
        let defaults = makeDefaults()
        let store = FocusStore(defaults: defaults)

        store.assign(.muted, to: "s1")
        store.assign(.priority(index: 0), to: "s2")
        store.assign(.priority(index: 2), to: "s3")

        #expect(FocusStore(defaults: defaults).entries == store.entries)
        #expect(store.entries["s2"] == .priority(index: 0))
        #expect(store.entries["s3"] == .priority(index: 2))
        #expect(store.entries["s1"] == .muted)
        #expect(store.entries["nope"] == nil)
    }

    @Test func removingAnEntryLeavesTheOthersRanksAlone() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.priority(index: 1), to: "b")
        store.assign(.priority(index: 2), to: "c")

        store.remove("b")

        #expect(store.entries["a"] == .priority(index: 0))
        #expect(store.entries["c"] == .priority(index: 2))
        #expect(store.entries["b"] == nil)
    }

    @Test func entryValueParsesEveryForm() {
        #expect(FocusEntry(stored: "star") == .starred)
        #expect(FocusEntry(stored: "muted") == .muted)
        #expect(FocusEntry(stored: "priority:3") == .priority(index: 3))
        #expect(FocusEntry(stored: "priority:-1") == nil)
        #expect(FocusEntry(stored: "priority:two") == nil)
        #expect(FocusEntry(stored: "") == nil)
        #expect(FocusEntry(stored: "shiny") == nil)
        #expect(FocusEntry.starred.stored == "star")
        #expect(FocusEntry.priority(index: 12).stored == "priority:12")
    }

    @Test func corruptEntriesLoadAsNothing() {
        let name = UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defaults.set(["broken": "what", "good": "priority:1", "alsoGood": "muted"],
                     forKey: FocusStore.key)
        defer { defaults.removePersistentDomain(forName: name) }

        #expect(FocusStore(defaults: defaults).entries == ["good": .priority(index: 1), "alsoGood": .muted])
    }

    @Test func assigningRankShiftsTheChain() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "p0")
        store.assign(.priority(index: 1), to: "p1")
        store.assign(.priority(index: 2), to: "p2")

        store.assignRank(1, to: "p2")

        #expect(store.sortedEntryIds == ["p0", "p2", "p1"])
        #expect(store.entries["p0"] == .priority(index: 0))
        #expect(store.entries["p1"] == .priority(index: 2))
        #expect(store.entries["p2"] == .priority(index: 1))
    }

    @Test func assigningRankAtTheEndAppends() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")

        store.assignRank(1, to: "b")
        store.assignRank(2, to: "c")

        #expect(store.sortedEntryIds == ["a", "b", "c"])
        #expect(store.entries["c"] == .priority(index: 2))
    }

    @Test func assigningRankToARankedEntryMovesIt() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.priority(index: 1), to: "b")
        store.assign(.priority(index: 2), to: "c")

        store.assignRank(0, to: "c")

        #expect(store.sortedEntryIds == ["c", "a", "b"])
        #expect(store.entries["c"] == .priority(index: 0))
        #expect(store.entries["a"] == .priority(index: 1))
        #expect(store.entries["b"] == .priority(index: 2))
    }

    @Test func rankBeyondTheChainClampsToTheEnd() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")

        store.assignRank(99, to: "b")

        #expect(store.sortedEntryIds == ["a", "b"])
    }

    @Test func appendingARankedSessionKeepsItLast() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.starred, to: "s")

        store.appendToRank("b")

        #expect(store.sortedEntryIds == ["a", "b", "s"])
        #expect(store.entries["b"] == .priority(index: 1))
    }

    @Test func sortedEntryIdsIsRankOrderThenStars() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 2), to: "late")
        store.assign(.priority(index: 0), to: "first")
        store.assign(.muted, to: "quiet")
        store.assign(.priority(index: 1), to: "middle")
        store.assign(.starred, to: "star")

        #expect(store.sortedEntryIds == ["first", "middle", "late", "star"])
        #expect(store.isMuted("quiet"))
        #expect(!store.isMuted("first"))
    }

    @Test func removingTheLastEntryLeavesNoEmptyDictionary() {
        let defaults = makeDefaults()
        let store = FocusStore(defaults: defaults)
        store.assign(.starred, to: "s")
        store.remove("s")

        #expect(defaults.dictionary(forKey: FocusStore.key) == nil)
        #expect(store.entries.isEmpty)
    }

    // MARK: - Display order

    private func session(
        _ status: AgentStatus = .idle,
        lastActivityMinutesAgo: Double,
        startMinutesAgo: Double = 10
    ) -> SessionSnapshot {
        var s = SessionSnapshot(startTime: Date().addingTimeInterval(-startMinutesAgo * 60))
        s.status = status
        s.lastActivity = Date().addingTimeInterval(-lastActivityMinutesAgo * 60)
        return s
    }

    private func isStopped(_ s: SessionSnapshot) -> Bool { s.status != .running && s.status != .processing }

    private func order(_ store: FocusStore, _ sessions: [String: SessionSnapshot]) -> [String] {
        FocusDisplayOrder.order(store: store, sessions: sessions, isStopped: isStopped)
    }

    @Test func onlyFocusedSessionsAreListedAndMutedOnesAreNot() {
        let sessions = [
            "a": session(lastActivityMinutesAgo: 1),
            "b": session(lastActivityMinutesAgo: 2),
            "c": session(lastActivityMinutesAgo: 3),
        ]
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "c")
        store.assign(.muted, to: "a")

        #expect(order(store, sessions) == ["c"])
    }

    @Test func aStoppedSessionComesFirstEvenWhenUnranked() {
        let sessions = [
            "low": session(.running, lastActivityMinutesAgo: 0.5),
            "high": session(.running, lastActivityMinutesAgo: 30),
            "stoppedHigh": session(.idle, lastActivityMinutesAgo: 40),
            "stoppedLow": session(.idle, lastActivityMinutesAgo: 0.1),
        ]

        let store = FocusStore(defaults: makeDefaults())
        for id in sessions.keys { store.assign(.starred, to: id) }
        store.assignRank(0, to: "low")
        store.assignRank(1, to: "high")

        // Both stopped ones are unranked, so recency breaks the tie between
        // them; they still sit above the ranked running sessions.
        #expect(order(store, sessions) == ["stoppedLow", "stoppedHigh", "low", "high"])
    }

    @Test func priorityBeatsRecencyAmongRunningSessions() {
        let sessions = [
            "fresh": session(.running, lastActivityMinutesAgo: 0.2),
            "old": session(.running, lastActivityMinutesAgo: 120),
        ]
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.starred, to: "fresh")
        store.assign(.starred, to: "old")
        store.assignRank(0, to: "old")
        store.assignRank(1, to: "fresh")

        #expect(order(store, sessions) == ["old", "fresh"])
    }

    @Test func aWorkingSessionIsNeverStoppedWhateverTheInterruptFlag() {
        var s = session(.running, lastActivityMinutesAgo: 1)
        s.interrupted = true
        #expect(!isStopped(s))
        #expect(isStopped(session(.waitingQuestion, lastActivityMinutesAgo: 1)))
        #expect(isStopped(session(.idle, lastActivityMinutesAgo: 1)))
    }

    @Test func unrankedFocusOrdersStoppedThenRecent() {
        let sessions = [
            "old": session(.running, lastActivityMinutesAgo: 120),
            "new": session(.processing, lastActivityMinutesAgo: 1),
            "stoppedOld": session(.idle, lastActivityMinutesAgo: 200),
            "stoppedNew": session(.waitingApproval, lastActivityMinutesAgo: 20),
        ]

        let store = FocusStore(defaults: makeDefaults())
        for id in sessions.keys { store.assign(.starred, to: id) }

        #expect(order(store, sessions) == ["stoppedNew", "stoppedOld", "new", "old"])
    }

    @Test func missingSessionsAreSkipped() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "gone")
        store.assign(.priority(index: 1), to: "here")

        #expect(order(store, ["here": session(lastActivityMinutesAgo: 1)]) == ["here"])
    }

    @Test func emptyFocusRendersNothing() {
        #expect(order(FocusStore(defaults: makeDefaults()),
                      ["a": session(lastActivityMinutesAgo: 1)]) == [])
    }

    // MARK: - Moving rows

    @Test func movingARankedSessionAboveAnotherRepositionsTheChain() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.priority(index: 1), to: "b")
        store.assign(.priority(index: 2), to: "c")

        store.moveInRank("c", before: "a")

        #expect(store.sortedEntryIds == ["c", "a", "b"])
        #expect(store.entries["a"] == .priority(index: 1))
        #expect(store.entries["b"] == .priority(index: 2))
    }

    @Test func movingASessionToTheEnd() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.priority(index: 1), to: "b")

        store.moveInRank("a", before: nil)

        #expect(store.sortedEntryIds == ["b", "a"])
    }

    @Test func movingAPlainStarIntoTheChainGivesItAPlace() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.starred, to: "s")

        store.moveInRank("s", before: "a")

        #expect(store.sortedEntryIds == ["s", "a"])
        #expect(store.entries["s"] == .priority(index: 0))
        #expect(store.entries["a"] == .priority(index: 1))
    }

    @Test func movingAfterAnUnknownTargetLandsAtTheEnd() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.starred, to: "s")

        store.moveInRank("s", before: "gone")

        #expect(store.sortedEntryIds == ["a", "s"])
    }

    @Test func droppingASessionOnItsOwnPlaceKeepsIt() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.priority(index: 0), to: "a")
        store.assign(.priority(index: 1), to: "b")

        store.moveInRank("a", before: "a")

        #expect(store.sortedEntryIds == ["a", "b"])
    }

    @Test func unhidingMakesAMutedSessionVisibleAgainWithoutAPlace() {
        let store = FocusStore(defaults: makeDefaults())
        store.assign(.muted, to: "x")
        store.assign(.starred, to: "y")

        store.assign(.starred, to: "x")

        #expect(store.sortedEntryIds == ["x", "y"])
        #expect(!store.isMuted("x"))
    }

    // MARK: - Copy

    @Test func localizationHasTheFocusCopyInEveryLanguage() {
        let keys = [
            "group_focus", "focus_empty", "focus_add", "focus_remove", "focus_hide",
            "focus_unhide", "focus_priority", "focus_clear_rank", "focus_unranked_hint",
            "focus_drag_hint", "open_project_folder",
        ]
        for (lang, table) in L10n.strings {
            for key in keys {
                #expect(!(table[key] ?? "").isEmpty, "\(lang) has no \(key)")
            }
        }
    }

    @Test func everyPixelGlyphTheFocusTabDrawsExists() {
        for label in [FocusTabLayout.fullLabel, FocusTabLayout.shortLabel] {
            for ch in label {
                #expect(PixelText.glyphs[ch] != nil, "the pixel font can't draw \(ch) in \(label)")
            }
        }
    }
}
