import Foundation
import CodeIslandCore

struct ResolvedSessionTitle: Sendable, Equatable {
    let title: String
    let source: SessionTitleSource
}

final class SessionTitleStore {
    private let home: URL
    private let claudeTitles = ClaudeTranscriptTitles()
    private var liveClaudeNames: [String: String] = [:]
    private var codexIndexStamp: FileStamp?
    private var codexNames: [String: String] = [:]

    private struct FileStamp: Equatable {
        let inode: ino_t
        let size: off_t
        let seconds: Int
        let nanoseconds: Int
    }

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
    }

    /// Claude publishes /rename in the running CLI's small registry file, even
    /// when the transcript has not yet been updated or the session is idle.
    func refreshLiveClaudeNames() {
        struct Record: Decodable {
            let pid: Int32
            let sessionId: String
            let name: String
            let nameSource: String
            let nameSince: Double?
        }

        let dir = home.appendingPathComponent(".claude/sessions")
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var latest: [String: Record] = [:]
        let decoder = JSONDecoder()
        for file in files where file.hasSuffix(".json") {
            guard let pid = Int32(file.dropLast(5)), pid > 0, kill(pid, 0) == 0,
                  let data = try? Data(contentsOf: dir.appendingPathComponent(file)),
                  let record = try? decoder.decode(Record.self, from: data),
                  record.pid == pid, record.nameSource == "user",
                  !record.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else { continue }
            if let previous = latest[record.sessionId], (previous.nameSince ?? 0) >= (record.nameSince ?? 0) { continue }
            latest[record.sessionId] = record
        }
        liveClaudeNames = latest.mapValues { $0.name.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    static func supports(provider: String) -> Bool {
        switch provider {
        case "codex", "claude":
            return true
        default:
            return false
        }
    }

    func title(for sessionId: String, provider: String, cwd: String? = nil) -> ResolvedSessionTitle? {
        switch provider {
        case "codex":
            guard let title = codexThreadName(sessionId: sessionId) else { return nil }
            return ResolvedSessionTitle(title: title, source: .codexThreadName)
        case "claude":
            if let title = liveClaudeNames[sessionId] {
                return ResolvedSessionTitle(title: title, source: .claudeCustomTitle)
            }
            return claudeTitle(sessionId: sessionId, cwd: cwd)
        default:
            return nil
        }
    }

    private func codexThreadName(sessionId: String) -> String? {
        let path = home.appendingPathComponent(".codex/session_index.jsonl").path
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        let stamp = FileStamp(inode: info.st_ino, size: info.st_size,
                              seconds: info.st_mtimespec.tv_sec, nanoseconds: info.st_mtimespec.tv_nsec)
        if stamp != codexIndexStamp {
            guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
            codexNames = Self.codexThreadNames(indexContents: contents)
            codexIndexStamp = stamp
        }
        return codexNames[sessionId]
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

    private func claudeTitle(sessionId: String, cwd: String?) -> ResolvedSessionTitle? {
        guard let cwd else { return nil }
        let path = home
            .appendingPathComponent(".claude/projects")
            .appendingPathComponent(cwd.claudeProjectDirEncoded())
            .appendingPathComponent("\(sessionId).jsonl").path
        return claudeTitles.title(at: path)
    }
}

/// Claude transcripts are append-only between compactions. Remember complete
/// lines already inspected so a hook only has to read the newly appended bytes.
final class ClaudeTranscriptTitles {
    private final class Entry {
        let inode: ino_t
        var offset: off_t = 0
        var fileSize: off_t = -1
        var modified = timespec()
        var title: ResolvedSessionTitle?

        init(inode: ino_t) { self.inode = inode }
    }

    private let entries = NSCache<NSString, Entry>()

    init() { entries.countLimit = 128 }

    func title(at path: String) -> ResolvedSessionTitle? {
        guard let file = fopen(path, "r") else { return nil }
        defer { fclose(file) }
        var info = stat()
        guard fstat(fileno(file), &info) == 0 else { return nil }

        let key = path as NSString
        let entry: Entry
        if let cached = entries.object(forKey: key), cached.inode == info.st_ino,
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
        entries.setObject(entry, forKey: key)
        return entry.title
    }

    private func trimmedTitle(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
