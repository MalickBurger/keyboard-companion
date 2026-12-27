import Foundation

/// The newest thing in the Downloads folder, as a copy that can be pasted.
public enum Downloads {
    public struct Newest: Equatable, Sendable {
        public let clip: Clip
        public let addedAt: Date

        public init(clip: Clip, addedAt: Date) {
            self.clip = clip
            self.addedAt = addedAt
        }
    }

    /// What browsers call a download that isn't finished.
    static let unfinished: Set<String> = ["crdownload", "download", "part", "partial", "opdownload"]

    /// By when it arrived in the folder: a downloaded file can carry the date it was made. nil when there is
    /// nothing in it; throws when macOS doesn't let this app look.
    public static func newest(in folder: URL) throws -> Newest? {
        let wanted: Set<URLResourceKey> = [.addedToDirectoryDateKey, .creationDateKey, .fileSizeKey, .isRegularFileKey]
        let found = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(wanted), options: .skipsHiddenFiles)
        let dated = found.compactMap { url -> (url: URL, at: Date)? in
            guard !unfinished.contains(url.pathExtension.lowercased()), let about = try? url.resourceValues(forKeys: wanted),
                  let at = about.addedToDirectoryDate ?? about.creationDate else { return nil }
            // Firefox holds the name with an empty file until the download is done.
            return about.isRegularFile == true && about.fileSize == 0 ? nil : (url, at)
        }
        guard let last = dated.max(by: { $0.at < $1.at }) else { return nil }
        return clip(of: last.url).map { Newest(clip: $0, addedAt: last.at) }
    }

    /// As Finder copies a file: the file, and its name for what only takes text.
    public static func clip(of file: URL) -> Clip? {
        Clip(items: [[Clip.file: Data(file.absoluteString.utf8), Clip.plain: Data(file.lastPathComponent.utf8)]], app: "Downloads")
    }
}
