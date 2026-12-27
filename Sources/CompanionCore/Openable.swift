import Foundation

/// What a path or address picked on a terminal's screen stands for.
public enum Openable: Equatable, Sendable {
    /// A page on the web.
    case page(URL)
    /// A page that the machine itself serves, such as localhost:3000.
    case local(LocalPage)
    /// A file, as it was written: it may start with ~ or be relative.
    case path(String)

    public struct LocalPage: Equatable, Sendable {
        let parts: URLComponents
        public let port: UInt16
        public var name: String { "\(parts.host ?? "localhost"):\(port)" }
        /// The same page, when it is reached by another port.
        public func url(at other: UInt16? = nil) -> URL? {
            var parts = parts
            parts.port = Int(other ?? port)
            return parts.url
        }
    }

    /// Nil for text that is neither.
    public static func read(_ text: String) -> Openable? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096, !text.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { return nil }
        let start = text.prefix(8).lowercased()
        if start.hasPrefix("file://") { return URL(string: text).map(\.path).flatMap { $0.isEmpty ? nil : .path($0) } }
        let isBare = text.wholeMatch(of: #/(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\]):[0-9]+([/?#].*)?/#) != nil
        guard isBare || start.hasPrefix("http://") || start.hasPrefix("https://") else { return .path(text) }
        guard var parts = URLComponents(string: isBare ? "http://" + text : text), let host = parts.host?.trimmingCharacters(in: ["[", "]"]).lowercased(), !host.isEmpty else { return nil }
        guard ["localhost", "127.0.0.1", "0.0.0.0", "::", "::1"].contains(host) || host.hasSuffix(".localhost") else { return parts.url.map(Openable.page) }
        guard let port = UInt16(exactly: parts.port ?? (parts.scheme?.lowercased() == "https" ? 443 : 80)), port > 0 else { return nil }
        // What a server says it listens on isn't always an address to go to.
        if ["0.0.0.0", "::", "::1"].contains(host) { parts.host = "localhost" }
        return .local(LocalPage(parts: parts, port: port))
    }

    /// How to show a file so that nothing in it can run.
    public enum Way: Equatable, Sendable { case page, viewer, editor, finder }

    private static let viewed: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tif", "tiff", "bmp", "pdf",
        "csv", "tsv", "xlsx", "docx", "pptx", "numbers", "pages", "key",
        "mp4", "m4v", "mov", "mp3", "m4a", "wav",
    ]
    /// These are text too, but they are shown as pages, and pages can run scripts.
    private static let pages: Set<String> = ["html", "htm", "xhtml", "xht", "shtml", "mht", "mhtml", "webarchive", "svg"]

    /// `start`: the first part of what is in it. Any other text goes to the text editor by name, so a
    /// script is something to read there and never started.
    public static func way(toShow name: String, start: Data) -> Way {
        let ending = (name as NSString).pathExtension.lowercased()
        if viewed.contains(ending) { return .viewer }
        return !pages.contains(ending) && isText(start) ? .editor : .finder
    }

    public static func isText(_ start: Data) -> Bool {
        guard !start.contains(0) else { return false }
        // The last letter may have been cut in half.
        return (0..<4).contains { $0 <= start.count && String(data: start.dropLast($0), encoding: .utf8) != nil }
    }
}

/// What goes in alacritty.toml: for Cmd + O, and for the keys that jump a word.
public enum Alacritty {
    /// Addresses first, then anything with a slash in it, then file names on their own.
    public static let hint = #"https?://[^\s<>"`{}|\\^]+|(localhost|127\.0\.0\.1|0\.0\.0\.0):[0-9]+([/?#][^\s<>"`{}|\\^]*)?|[^\s<>"\x27`{}|\\^:,;*?$&=()\[\]/]*/[^\s<>"\x27`{}|\\^:,;*?$&=]+|[^\s<>"\x27`{}|\\^:,;*?$&=()\[\]/]+\.(png|jpe?g|gif|webp|heic|svg|pdf|md|txt|log|csv|tsv|json|ya?ml|toml|html?|xlsx|docx|pptx|mp4|mov)"#

    public static func lines(program: String) -> String {
        """
        # Cmd + O, then a letter: opens a path or address on the screen with Keyboard Companion
        [[hints.enabled]]
        regex = '\(hint)'
        hyperlinks = true
        post_processing = true
        command = { program = "\(program)", args = ["--open"] }
        binding = { key = "O", mods = "Command" }

        # Alacritty's own hint, which a list like this one replaces: click a web address to open it
        [[hints.enabled]]
        regex = "(ipfs:|ipns:|magnet:|mailto:|gemini://|gopher://|https://|http://|news:|file:|git://|ssh:|ftp://)[^\\u0000-\\u001F\\u007F-\\u009F<>\\"\\\\s{-}\\\\^⟨⟩`\\\\\\\\]+"
        hyperlinks = true
        post_processing = true
        command = "open"
        mouse = { enabled = true }
        binding = { key = "O", mods = "Control|Shift" }

        # Option + Left and Right: a word back or on, in shells that don't know those keys, over ssh too
        [[keyboard.bindings]]
        key = "ArrowLeft"
        mods = "Alt"
        chars = "\\u001Bb"

        [[keyboard.bindings]]
        key = "ArrowRight"
        mods = "Alt"
        chars = "\\u001Bf"
        """
    }
}
