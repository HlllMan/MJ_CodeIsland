import Foundation
import CodeIslandCore

struct ResolvedSessionTitle: Sendable, Equatable {
    let title: String
    let source: SessionTitleSource
}

enum SessionTitleStore {
    static func supports(provider: String) -> Bool {
        switch provider {
        case "codex", "claude":
            return true
        default:
            return false
        }
    }

    @MainActor
    static func title(for sessionId: String, provider: String, cwd: String? = nil) -> ResolvedSessionTitle? {
        switch provider {
        case "codex":
            guard let title = codexThreadName(sessionId: sessionId) else { return nil }
            return ResolvedSessionTitle(title: title, source: .codexThreadName)
        case "claude":
            return claudeTitle(sessionId: sessionId, cwd: cwd)
        default:
            return nil
        }
    }

    static func codexThreadName(sessionId: String) -> String? {
        let path = NSHomeDirectory() + "/.codex/session_index.jsonl"
        guard let contents = try? String(contentsOfFile: path, encoding: .utf8) else {
            return nil
        }
        return try? codexThreadName(sessionId: sessionId, indexContents: contents)
    }

    static func codexThreadName(sessionId: String, indexContents: String) throws -> String? {
        struct Entry: Decodable {
            let id: String
            let thread_name: String?
            let updated_at: String?
        }

        let decoder = JSONDecoder()
        let iso8601 = ISO8601DateFormatter()
        let fractionalISO8601 = ISO8601DateFormatter()
        fractionalISO8601.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var latestMatch: (updatedAt: Date, title: String)?

        for line in indexContents.split(whereSeparator: \.isNewline) {
            guard let data = String(line).data(using: .utf8),
                  let entry = try? decoder.decode(Entry.self, from: data),
                  entry.id == sessionId,
                  let rawTitle = entry.thread_name?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawTitle.isEmpty
            else {
                continue
            }

            let updatedAt = entry.updated_at.flatMap {
                fractionalISO8601.date(from: $0) ?? iso8601.date(from: $0)
            } ?? .distantPast
            if let latestMatch, latestMatch.updatedAt > updatedAt {
                continue
            }

            latestMatch = (updatedAt, rawTitle)
        }

        return latestMatch?.title
    }

    @MainActor
    private static let claudeTitles = ClaudeTranscriptTitles()

    @MainActor
    static func claudeTitle(sessionId: String, cwd: String?) -> ResolvedSessionTitle? {
        guard let cwd else { return nil }
        let path = FileManager.default.homeDirectoryForCurrentUser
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
