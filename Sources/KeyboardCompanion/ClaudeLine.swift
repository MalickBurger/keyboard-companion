import CompanionCore
import Foundation

/// Between the small program that Claude Code runs when it asks something, and the app: a socket in the
/// app's own folder, which no other user, machine or web page can reach. The line stays open until there is
/// an answer; when either end goes, the other knows.
enum ClaudeLine {
    static let place = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("PiantorCompanion/claude.sock")
    private static let most = 1 << 20

    private static func with<T>(_ place: URL, _ call: (UnsafePointer<sockaddr>, socklen_t) -> T) -> T? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(place.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { call($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }

    private static func write(_ data: Data, to socket: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var at = 0
            while at < bytes.count {
                let sent = send(socket, bytes.baseAddress! + at, bytes.count - at, 0)
                if sent <= 0 { return false }
                at += sent
            }
            return true
        }
    }

    // MARK: The program's end

    /// Hands over what Claude asks, waits for as long as it takes, and prints the answer. Without the app,
    /// or when that has nothing to say, it prints nothing, and Claude's own window is all there is.
    static func ask(at place: URL = place) {
        guard let asked = try? FileHandle.standardInput.readToEnd(), !asked.isEmpty, asked.count < most else { return }
        let line = socket(AF_UNIX, SOCK_STREAM, 0)
        guard line >= 0, with(place, { connect(line, $0, $1) }) == 0 else { return }
        var yes: Int32 = 1
        setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        let size = withUnsafeBytes(of: UInt32(asked.count).littleEndian) { Data($0) }
        guard write(size + asked, to: line) else { return }
        guard let answer = try? FileHandle(fileDescriptor: line).readToEnd() else { return }
        FileHandle.standardOutput.write(answer)
    }

    // MARK: The app's end

    @MainActor
    final class Caller {
        var hungUp: () -> Void = {}
        private let socket: Int32
        private var source: DispatchSourceRead?
        private var said = Data()

        fileprivate init(_ socket: Int32, heard: @escaping (Data, Caller) -> Void) {
            self.socket = socket
            let source = DispatchSource.makeReadSource(fileDescriptor: socket, queue: .main)
            source.setCancelHandler { close(socket) }
            source.setEventHandler { [self] in MainActor.assumeIsolated { read(heard) } }  // held until it has hung up
            self.source = source
            source.resume()
        }

        private func read(_ heard: (Data, Caller) -> Void) {
            var some = [UInt8](repeating: 0, count: 65_536)
            let got = recv(socket, &some, some.count, MSG_DONTWAIT)
            if got < 0, errno == EAGAIN || errno == EINTR { return }
            guard got > 0, said.count + got <= most + 4 else {
                hangUp()
                return hungUp()
            }
            let before = said.count
            said.append(contentsOf: some[..<got])
            guard said.count >= 4 else { return }
            let size = said.prefix(4).enumerated().reduce(0) { $0 + Int($1.element) << (8 * $1.offset) }
            if before < 4 + size, said.count >= 4 + size { heard(said.dropFirst(4).prefix(size), self) }
        }

        /// False if there is nobody at the other end any more.
        func say(_ answer: Data) -> Bool { source != nil && ClaudeLine.write(answer, to: socket) }

        func hangUp() {
            source?.cancel()
            source = nil
        }
    }

    @MainActor
    final class Listener {
        private let source: DispatchSourceRead
        private let place: URL

        init?(at place: URL, heard: @escaping (Data, Caller) -> Void) {
            let door = socket(AF_UNIX, SOCK_STREAM, 0)
            guard door >= 0 else { return nil }
            try? FileManager.default.createDirectory(at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
            unlink(place.path)  // what an app that didn't end well left behind
            guard with(place, { bind(door, $0, $1) }) == 0, chmod(place.path, 0o600) == 0, listen(door, 16) == 0 else {
                close(door)
                return nil
            }
            self.place = place
            source = DispatchSource.makeReadSource(fileDescriptor: door, queue: .main)
            source.setCancelHandler { close(door) }
            source.setEventHandler {
                let line = accept(door, nil, nil)
                guard line >= 0 else { return }
                var yes: Int32 = 1, patience = timeval(tv_sec: 2, tv_usec: 0), user = uid_t.max, group = gid_t.max
                setsockopt(line, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
                setsockopt(line, SOL_SOCKET, SO_SNDTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
                guard getpeereid(line, &user, &group) == 0, user == getuid() else { close(line); return }
                MainActor.assumeIsolated { _ = Caller(line, heard: heard) }
            }
            source.resume()
        }

        deinit {
            source.cancel()
            unlink(place.path)
        }
    }
}
