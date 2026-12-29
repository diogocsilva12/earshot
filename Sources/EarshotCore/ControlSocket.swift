import Foundation

/// The private socket between the command-line tool and the app, which holds the Bluetooth permission.
/// A request is one line of tab-separated words. A reply is `0` or `1` for success or failure, then text.
public enum ControlSocket {
    private static let folder = URL.applicationSupportDirectory.appending(path: "Earshot")
    private static let longestRequest = 1024

    public static func listen() -> Int32? {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        unlink(path)
        guard let handle = open({ bind($0, $1, $2) }) else { return nil }
        guard chmod(path, 0o600) == 0, Darwin.listen(handle, 4) == 0 else { close(handle); return nil }
        return handle
    }

    /// Sends a request and waits for the reply. Nil when the app is not running.
    public static func request(_ words: [String]) -> (succeeded: Bool, text: String)? {
        guard let handle = open({ connect($0, $1, $2) }) else { return nil }
        defer { close(handle) }
        write(words.joined(separator: "\t") + "\n", to: handle)
        var reply = Data()
        var chunk = [UInt8](repeating: 0, count: 4096)
        while case let count = read(handle, &chunk, chunk.count), count > 0 { reply.append(contentsOf: chunk[0..<count]) }
        let text = String(decoding: reply, as: UTF8.self)
        return (text.hasPrefix("0"), String(text.dropFirst()))
    }

    public static func readRequest(from handle: Int32) -> [String]? {
        var limit = timeval(tv_sec: 2, tv_usec: 0)
        setsockopt(handle, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while line.count < longestRequest, read(handle, &byte, 1) == 1 {
            if byte == 0x0A { return String(decoding: line, as: UTF8.self).split(separator: "\t").map(String.init) }
            line.append(byte)
        }
        return nil
    }

    public static func write(_ text: String, to handle: Int32) {
        let bytes = Array(text.utf8)
        var sent = 0
        while sent < bytes.count {
            let count = bytes[sent...].withUnsafeBytes { Darwin.write(handle, $0.baseAddress, $0.count) }
            guard count > 0 else { return }
            sent += count
        }
    }

    private static var path: String { folder.appending(path: "control.sock").path(percentEncoded: false) }

    private static func open(_ attach: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { target in bytes.withUnsafeBytes { target.copyMemory(from: $0) } }
        let handle = socket(AF_UNIX, SOCK_STREAM, 0)
        guard handle >= 0 else { return nil }
        var noSignal: Int32 = 1
        setsockopt(handle, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { attach(handle, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard result == 0 else { close(handle); return nil }
        return handle
    }
}
