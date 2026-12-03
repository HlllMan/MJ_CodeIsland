import Foundation
import CodeIslandCore

struct ResolvedSessionTitle: Sendable, Equatable {
    let title: String
    let source: SessionTitleSource
}

enum SessionTitleStore {
    private static let liveNames = ClaudeLiveSessionNames()
    private static let transcripts = ClaudeTranscriptTitles()
    private static let indexLock = NSLock()
    nonisolated(unsafe) private static var indexes: [String: (SDKMessagesCache.Stamp, [String: String])] = [:]

    static func supports(provider: String) -> Bool {
        switch provider {
        case "codex", "claude":
            return true
        default:
            return false
        }
    }

    static func title(
        for sessionId: String,
        provider: String,
        cwd: String? = nil,
        transcriptPath: String? = nil,
        claudeDesktopSessionId: String? = nil,
        desktopTitles: ClaudeDesktopTitles = .shared
    ) -> ResolvedSessionTitle? {
        switch provider {
        case "codex":
            guard let title = codexThreadName(sessionId: sessionId) else { return nil }
            return ResolvedSessionTitle(title: title, source: .codexThreadName)
        case "claude":
            // A Code-tab session's title is what the Claude app's sidebar
            // shows. For a terminal session, /rename takes effect in the live
            // registry before the transcript catches up.
            if let claudeDesktopSessionId,
               let title = desktopTitles.title(hostSessionId: claudeDesktopSessionId, cliSessionId: sessionId) {
                return ResolvedSessionTitle(title: title, source: .claudeDesktopTitle)
            }
            if let title = liveNames.title(for: sessionId, roots: ClaudeConfigPaths.allConfigDirs()) {
                return ResolvedSessionTitle(title: title, source: .claudeCustomTitle)
            }
            return claudeTitle(sessionId: sessionId, cwd: cwd, transcriptPath: transcriptPath)
        default:
            return nil
        }
    }

    static func codexThreadName(sessionId: String, roots: [String] = SessionDiscovery.codexStateRoots()) -> String? {
        // Each Codex root (CODEX_HOME / account) keeps its own thread index.
        for root in roots {
            let path = root + "/session_index.jsonl"
            let name = indexLock.withLock { () -> String? in
                guard let stamp = SDKMessagesCache.Stamp(path: path) else { return nil }
                if let (cachedStamp, names) = indexes[path], cachedStamp == stamp {
                    return names[sessionId]
                }
                guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
                let names = codexThreadNames(indexContents: contents)
                indexes[path] = (stamp, names)
                return names[sessionId]
            }
            if let name { return name }
        }
        return nil
    }

    static func codexThreadName(sessionId: String, indexContents: String) throws -> String? {
        codexThreadNames(indexContents: indexContents)[sessionId]
    }

    private static func codexThreadNames(indexContents: String) -> [String: String] {
        struct Entry: Decodable {
            let id: String
            let thread_name: String?
            let updated_at: String?
        }

        let decoder = JSONDecoder()
        let iso8601 = ISO8601DateFormatter()
        let fractionalISO8601 = ISO8601DateFormatter()
        fractionalISO8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var latest: [String: (updatedAt: Date, title: String)] = [:]

        for line in indexContents.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let entry = try? decoder.decode(Entry.self, from: data),
                  let rawTitle = entry.thread_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty
            else {
                continue
            }

            let updatedAt = entry.updated_at.flatMap {
                fractionalISO8601.date(from: $0) ?? iso8601.date(from: $0)
            } ?? .distantPast
            if let previous = latest[entry.id], previous.updatedAt > updatedAt {
                continue
            }

            latest[entry.id] = (updatedAt, rawTitle)
        }

        return latest.mapValues { $0.title }
    }

    static func claudeTitle(sessionId: String, cwd: String?, transcriptPath: String? = nil) -> ResolvedSessionTitle? {
        // The hook's transcript_path first: a session whose cwd changed keeps
        // its transcript under the project dir it started in.
        let path: String?
        if let transcriptPath, FileManager.default.fileExists(atPath: transcriptPath) {
            path = transcriptPath
        } else if let cwd {
            // The transcript sits under whichever config dir (account) ran it.
            path = ClaudeConfigPaths.transcriptPath(projectDir: cwd.claudeProjectDirEncoded(), sessionId: sessionId)
        } else {
            path = nil
        }
        guard let path else { return nil }
        return transcripts.title(at: path)
    }
}

/// All cards on a refresh tick share one scan of Claude's small live registry.
/// Trust a user-set name only while the record belongs to the running process.
final class ClaudeLiveSessionNames: @unchecked Sendable {
    private let lock = NSLock()
    private var scannedRoots: [String] = []
    private var expires: TimeInterval = 0
    private var names: [String: String] = [:]

    func title(for id: String, roots: [String], now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if scannedRoots == roots && now < expires { return names[id] }
        var latest: [String: (since: Double, title: String)] = [:]
        for root in roots {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: root + "/sessions")) ?? []
            for file in files where file.hasSuffix(".json") {
                guard let pid = Int32(file.dropLast(5)), pid > 0,
                      let start = ProcessTable.getProcessStartTime(pid),
                      let data = ClaudeDiscovery.readSessionRecord(atPath: ClaudeConfigPaths.sessionRecordPath(configDir: root, pid: pid)),
                      let sessionId = ClaudeDiscovery.recordedSessionId(inRecord: data, pid: pid, processStart: start),
                      let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      fields["nameSource"] as? String == "user",
                      let title = (fields["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else { continue }
                let since = fields["nameSince"] as? Double ?? 0
                if let previous = latest[sessionId], previous.since >= since { continue }
                latest[sessionId] = (since, title)
            }
        }
        scannedRoots = roots
        names = latest.mapValues { $0.title }
        expires = now + 0.5
        return names[id]
    }
}

/// Claude transcripts are append-only between compactions. Remember complete
/// lines already inspected so a hook only has to read the newly appended bytes.
final class ClaudeTranscriptTitles: @unchecked Sendable {
    private let lock = NSLock()
    private final class Reader {
        let lock = NSLock()
        var entry: Entry?
    }

    private struct Entry {
        let inode: ino_t
        var offset: off_t = 0
        var fileSize: off_t = -1
        var modified = timespec()
        var title: ResolvedSessionTitle?

        init(inode: ino_t) { self.inode = inode }
    }

    private let readers = NSCache<NSString, Reader>()

    init() { readers.countLimit = 128 }

    func title(at path: String) -> ResolvedSessionTitle? {
        let key = path as NSString
        let reader = lock.withLock {
            if let cached = readers.object(forKey: key) { return cached }
            let newReader = Reader()
            readers.setObject(newReader, forKey: key)
            return newReader
        }
        // A slow transcript on another volume must not stall other cards.
        reader.lock.lock()
        defer { reader.lock.unlock() }
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        guard let file = fdopen(fd, "r") else { close(fd); return nil }
        defer { fclose(file) }
        var info = stat()
        guard fstat(fileno(file), &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }

        var entry: Entry
        if let cached = reader.entry, cached.inode == info.st_ino,
           info.st_size >= cached.fileSize {
            if info.st_size == cached.fileSize,
               info.st_mtimespec.tv_sec == cached.modified.tv_sec,
               info.st_mtimespec.tv_nsec == cached.modified.tv_nsec {
                return cached.title
            }
            entry = info.st_size > cached.fileSize ? cached : Entry(inode: info.st_ino)
        } else {
            entry = Entry(inode: info.st_ino)
        }

        guard fseeko(file, entry.offset, SEEK_SET) == 0 else { return nil }
        var line: UnsafeMutablePointer<CChar>?
        var capacity = 0
        defer { free(line) }
        while true {
            let count = getline(&line, &capacity, file)
            guard count > 0, let line else { break }
            if line[count - 1] == 10 { entry.offset = ftello(file) }

            // Avoid decoding tool results and chat messages, which can span megabytes.
            guard strstr(line, #""customTitle""#) != nil || strstr(line, #""aiTitle""#) != nil,
                  let json = try? JSONSerialization.jsonObject(with: Data(bytes: line, count: count)) as? [String: Any]
            else { continue }

            switch json["type"] as? String {
            case "custom-title":
                if let title = trimmedTitle(json["customTitle"]) {
                    entry.title = ResolvedSessionTitle(title: title, source: .claudeCustomTitle)
                }
            case "ai-title" where entry.title?.source != .claudeCustomTitle:
                if let title = trimmedTitle(json["aiTitle"]) {
                    entry.title = ResolvedSessionTitle(title: title, source: .claudeAiTitle)
                }
            default:
                break
            }
        }
        guard ferror(file) == 0 else { return nil }
        entry.fileSize = info.st_size
        entry.modified = info.st_mtimespec
        reader.entry = entry
        return entry.title
    }

    private func trimmedTitle(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
