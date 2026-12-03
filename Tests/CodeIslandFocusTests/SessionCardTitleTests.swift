import Foundation
import Testing
@testable import CodeIsland
@testable import CodeIslandCore

struct SessionCardTitleTests {
    @Test func cardUsesSessionNameAndFallsBackToProject() {
        var session = SessionSnapshot()
        session.cwd = "/Users/test/workspace"
        session.sessionTitle = "  会话名称  "
        #expect(session.cardHeadline(showProjectName: true).text == "会话名称")
        session.sessionTitle = "  "
        #expect(session.cardHeadline(showProjectName: true).text == "workspace")
    }

    @Test func codexUsesLatestRenameWithFractionalTimestamps() throws {
        let index = [
            #"{"id":"id","thread_name":"最新","updated_at":"2026-12-03T09:45:26.811323Z"}"#,
            #"{"id":"id","thread_name":"旧名","updated_at":"2026-12-03T09:44:26Z"}"#,
        ].joined(separator: "\n")
        let name = try SessionTitleStore.codexThreadName(sessionId: "id", indexContents: index)
        #expect(name == "最新")
    }

    @Test func claudeEscapesPunctuationAndUnicodeInProjectPaths() {
        let path = "/Users/a.b/team_1/研究 🐈"
        #expect(path.claudeProjectDirEncoded() == "-Users-a-b-team-1------")
        #expect(path.flatStoreProjectDirEncoded() == "-Users-a.b-team_1-----")
    }

    @Test func titleSurvivesLargeTranscriptsAndTracksRenamesAndReplacement() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let largeLine = String(repeating: "中", count: 24000) + "\n"
        let custom = #"{"type":"custom-title","customTitle":"  调试  "}"#
        let ai = #"{"type":"ai-title","aiTitle":"Generated"}"#
        try (largeLine + custom + "\n" + largeLine + ai + "\n").write(to: file, atomically: true, encoding: .utf8)

        let store = ClaudeTranscriptTitles()
        #expect(store.title(at: file.path) == ResolvedSessionTitle(title: "调试", source: .claudeCustomTitle))
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(#"{"type":"custom-title","customTitle":"#.utf8))
        #expect(store.title(at: file.path)?.title == "调试")
        try handle.write(contentsOf: Data("\"Renamed\"}\n".utf8))
        #expect(store.title(at: file.path)?.title == "Renamed")

        try ai.write(to: file, atomically: true, encoding: .utf8)
        #expect(store.title(at: file.path) == ResolvedSessionTitle(title: "Generated", source: .claudeAiTitle))
    }
}

extension SessionCardTitleTests {
    @MainActor @Test func idleCardsRefreshFromTheirOwnProvidersAndRoots() async throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let registry = home.appendingPathComponent("sessions")
        let codex = home.appendingPathComponent("extra-codex")
        for dir in [registry, codex] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        let pid = getpid()
        let start = try #require(ProcessTable.getProcessStartTime(pid))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE MMM d HH:mm:ss yyyy"
        func rename(_ name: String, source: String = "user") throws {
            let metadata: [String: Any] = ["pid": pid, "procStart": formatter.string(from: start),
                                             "sessionId": "a", "name": name, "nameSource": source]
            try JSONSerialization.data(withJSONObject: metadata)
                .write(to: registry.appendingPathComponent("\(pid).json"), options: .atomic)
            let thread = ["id": "c", "thread_name": name]
            try JSONSerialization.data(withJSONObject: thread)
                .write(to: codex.appendingPathComponent("session_index.jsonl"), options: .atomic)
        }

        let live = ClaudeLiveSessionNames()
        let state = AppState()
        defer { state.stopSessionDiscovery() }
        state.storeReaders = .inert
        state.storeReaders.title = { lookup in
            if lookup.provider == "claude",
               let name = live.title(for: lookup.sessionId, roots: [home.path]) {
                return ResolvedSessionTitle(title: name, source: .claudeCustomTitle)
            }
            if lookup.provider == "codex",
               let name = SessionTitleStore.codexThreadName(sessionId: lookup.sessionId, roots: [home.path, codex.path]) {
                return ResolvedSessionTitle(title: name, source: .codexThreadName)
            }
            return nil
        }
        for id in ["a", "b", "c"] {
            var card = SessionSnapshot()
            card.cwd = "/shared"
            card.providerSessionId = id
            card.source = id == "c" ? "codex" : "claude"
            state.sessions["tracked-" + id] = card
        }
        var remote = SessionSnapshot()
        remote.source = "claude"
        remote.remoteHostId = "remote"
        remote.providerSessionId = "a"
        remote.sessionTitle = "Remote name"
        state.sessions["remote"] = remote

        for name in ["Original", "Renamed"] {
            try rename(name)
            // A cleanup tick ("refreshTrackedSessionTitles") runs every three
            // seconds, after the short cache shared by the previous tick expires.
            try await Task.sleep(for: .milliseconds(550))
            state.refreshTrackedSessionTitles()
            for _ in 0..<100 {
                if state.sessions["tracked-a"]?.sessionLabel == name,
                   state.sessions["tracked-c"]?.sessionLabel == name { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(state.sessions["tracked-a"]?.sessionLabel == name)
            #expect(state.sessions["tracked-c"]?.sessionLabel == name)
            #expect(state.sessions["tracked-b"]?.sessionLabel == nil)
            #expect(state.sessions["remote"]?.sessionLabel == "Remote name")
        }

        try rename("Generated nickname", source: "derived")
        #expect(ClaudeLiveSessionNames().title(for: "a", roots: [home.path]) == nil)
    }
}
