import Foundation
import Testing
@testable import CodeIsland
@testable import CodeIslandCore

struct SessionCardTitleTests {
    @Test func cardUsesSessionNameAndFallsBackToProject() {
        var session = SessionSnapshot()
        session.cwd = "/Users/test/workspace"
        session.sessionTitle = "  会话名称  "
        #expect(session.cardTitle == "会话名称")
        session.sessionTitle = "  "
        #expect(session.cardTitle == "workspace")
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
    @MainActor @Test func idleCardsRefreshFromLiveClaudeAndCodexNames() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let registry = home.appendingPathComponent(".claude/sessions")
        let projects = home.appendingPathComponent(".claude/projects/-shared")
        let codex = home.appendingPathComponent(".codex")
        for directory in [registry, projects, codex] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let record = registry.appendingPathComponent("\(getpid()).json")
        let index = codex.appendingPathComponent("session_index.jsonl")
        func writeNames(_ name: String, source: String = "user") throws {
            let metadata: [String: Any] = ["pid": getpid(), "sessionId": "a", "name": name, "nameSource": source]
            try JSONSerialization.data(withJSONObject: metadata).write(to: record, options: .atomic)
            let row = ["id": "c", "thread_name": name]
            try JSONSerialization.data(withJSONObject: row).write(to: index, options: .atomic)
        }
        for id in ["a", "b"] {
            let line = #"{"type":"custom-title","customTitle":"Stored-\#(id)"}"#
            try line.write(to: projects.appendingPathComponent(id + ".jsonl"), atomically: true, encoding: .utf8)
        }
        let state = AppState(titleStore: SessionTitleStore(home: home))
        defer { state.stopSessionDiscovery() }
        for id in ["a", "b", "c"] {
            var session = SessionSnapshot()
            session.cwd = "/shared"
            session.providerSessionId = id
            session.source = id == "c" ? "codex" : "claude"
            state.sessions["tracked-" + id] = session
        }
        var remote = SessionSnapshot()
        remote.source = "claude"
        remote.remoteHostId = "remote"
        remote.providerSessionId = "a"
        remote.sessionTitle = "Remote name"
        state.sessions["remote"] = remote

        try writeNames("Original")
        state.refreshTrackedSessionTitles()
        #expect(state.sessions["tracked-a"]?.cardTitle == "Original")
        #expect(state.sessions["tracked-c"]?.cardTitle == "Original")

        try writeNames("Renamed")
        state.refreshTrackedSessionTitles()
        #expect(state.sessions["tracked-a"]?.cardTitle == "Renamed")
        #expect(state.sessions["tracked-b"]?.cardTitle == "Stored-b")
        #expect(state.sessions["tracked-c"]?.cardTitle == "Renamed")
        #expect(state.sessions["remote"]?.cardTitle == "Remote name")

        try writeNames("Generated CLI nickname", source: "derived")
        state.refreshTrackedSessionTitles()
        #expect(state.sessions["tracked-a"]?.cardTitle == "Stored-a")
    }
}
