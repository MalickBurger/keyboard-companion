import AppKit
import CompanionCore
import SwiftUI

/// The newest download, for the last of the recent copies in the clipboard popup. The folder is only looked at while the popup
/// is open, and not at all until this is switched on: macOS asks the first time.
@MainActor
final class NewestDownload: ObservableObject {
    enum Found: Equatable {
        case looking, nothing, denied, file(Downloads.Newest)

        var newest: Downloads.Newest? { if case let .file(newest) = self { newest } else { nil } }
    }

    @Published private(set) var isOn: Bool
    @Published private(set) var isDenied = false
    /// What the last look found, for the popup.
    private(set) var found = Found.looking
    var changed: () -> Void = {}

    /// nil for a test or a preview, which mustn't look into the real one.
    private let folder: URL?
    private let remembers: Bool
    private var look: Task<Void, Never>?

    static var real: NewestDownload {
        NewestDownload(folder: FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first,
                       on: UserDefaults.standard.bool(forKey: "newestDownload"), remembers: true)
    }

    init(folder: URL? = nil, on: Bool = false, remembers: Bool = false, found: Found = .looking) {
        self.folder = folder
        self.remembers = remembers
        self.found = found
        isOn = on
    }

    func setOn(_ on: Bool) {
        if remembers { UserDefaults.standard.set(on, forKey: "newestDownload") }
        isOn = on
        if on { refresh() } else { isDenied = false }
    }

    /// Looks again, away from the app's own thread: macOS may be asking you whether it may.
    func refresh() {
        guard isOn, let folder, look == nil else { return }
        found = .looking
        look = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated) { () -> Found in
                do { return try Downloads.newest(in: folder).map(Found.file) ?? .nothing } catch { return Self.isRefusal(error) ? .denied : .nothing }
            }.value
            guard let self else { return }
            look = nil
            found = result
            if isDenied != (result == .denied) { isDenied = result == .denied }
            changed()
        }
    }

    /// Waits for the look that is going on, but not for you to answer macOS.
    func newest() async -> Downloads.Newest? {
        for _ in 0..<40 where found == .looking { try? await Task.sleep(for: .milliseconds(25)) }
        return found.newest
    }

    private nonisolated static func isRefusal(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError
    }

    static func openPrivacySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_FilesAndFolders") { NSWorkspace.shared.open(url) }
    }
}

struct DownloadCard: View {
    @ObservedObject var download: NewestDownload
    let key: String
    /// It is a key of the popup, so not without the history.
    let isOn: Bool

    var body: some View {
        Card(title: "Newest download") {
            Toggle("Show the newest download in the popup", isOn: Binding(get: { download.isOn && isOn }, set: { download.setOn($0) }))
                .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(!isOn)
        } content: {
            Text("The popup's last key, \(key), pastes the file you downloaded last, as if you had copied it in Finder: into Claude, a mail or a chat as the file, and into a terminal as its path. The popup shows which file it is. The search still finds the copy that was on that key.\n\nmacOS asks once whether the app may look in your Downloads folder.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
