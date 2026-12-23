import Darwin
import Foundation

/// Discord Rich Presence over the local IPC socket: "Listening to Velvet"
/// with song, artist, album art, a live progress bar, and a Get Velvet
/// button (Discord hides buttons on your own profile; others see them).
/// Connects lazily, reconnects with backoff, sends only on real changes
/// (track, play/pause, seek) — Discord throttles at ~5 updates per 20s.
final class DiscordPresence: @unchecked Sendable {
    static let shared = DiscordPresence()

    /// Application ID from discord.com/developers — its NAME renders as
    /// "Listening to <name>". Empty disables the whole service.
    private static let clientID = "1585249015635910678"

    static let settingKey = "velvet.discordPresence"

    private let queue = DispatchQueue(label: "velvet.discord-ipc")
    private var fd: Int32 = -1
    private var ready = false
    private var readSource: DispatchSourceRead?
    private var readBuffer = Data()
    private var lastConnectAttempt = Date.distantPast
    private var lastSignature = ""

    private init() {}

    // MARK: - Public surface (call from anywhere)

    /// Mirror of the Now Playing updates; computes its own debounce.
    func update(track: Track?, isPlaying: Bool, position: Double, duration: Double) {
        guard !Self.clientID.isEmpty,
              UserDefaults.standard.object(forKey: Self.settingKey) == nil
                || UserDefaults.standard.bool(forKey: Self.settingKey)
        else { return }
        queue.async { [self] in
            guard let track, isPlaying else {
                if lastSignature != "cleared" {
                    lastSignature = "cleared"
                    send(activity: nil)
                }
                return
            }
            let now = Date().timeIntervalSince1970
            let start = now - position
            // Seek detection: bucket the start timestamp so drift within
            // 5s doesn't resend, a real seek does.
            let signature = "\(track.id)|\(Int(start / 5))"
            guard signature != lastSignature else { return }
            lastSignature = signature

            var activity: [String: Any] = [
                "type": 2,
                "details": String(track.title.prefix(120)),
                "state": String(track.artist.prefix(120)),
                "assets": [
                    "large_image": track.art(300)?.absoluteString
                        ?? "https://i.ytimg.com/vi/\(track.id)/hqdefault.jpg",
                    "large_text": "Velvet",
                ],
                "buttons": [["label": "Get Velvet",
                             "url": "https://notaaryansh.github.io/velvet/"]],
            ]
            if duration > 1 {
                activity["timestamps"] = ["start": Int(start * 1000),
                                          "end": Int((start + duration) * 1000)]
            }
            send(activity: activity)
        }
    }

    func clear() {
        queue.async { [self] in
            lastSignature = "cleared"
            send(activity: nil)
        }
    }

    // MARK: - IPC plumbing (queue-confined)

    private func send(activity: [String: Any]?) {
        if fd < 0 || !ready { connectIfSensible() }
        guard fd >= 0, ready else { return }
        let payload: [String: Any] = [
            "cmd": "SET_ACTIVITY",
            "nonce": UUID().uuidString,
            "args": [
                "pid": Int(ProcessInfo.processInfo.processIdentifier),
                "activity": activity as Any,
            ],
        ]
        write(op: 1, json: payload)
    }

    private func connectIfSensible() {
        guard fd < 0, Date().timeIntervalSince(lastConnectAttempt) > 15 else { return }
        lastConnectAttempt = Date()

        let dirs = [ProcessInfo.processInfo.environment["TMPDIR"], "/tmp/"]
            .compactMap { $0 }
        for dir in dirs {
            for i in 0..<10 {
                let path = (dir as NSString).appendingPathComponent("discord-ipc-\(i)")
                guard FileManager.default.fileExists(atPath: path) else { continue }
                if open(path: path) { break }
            }
            if fd >= 0 { break }
        }
        guard fd >= 0 else { return }

        startReading()
        write(op: 0, json: ["v": 1, "client_id": Self.clientID])
        // READY arrives async; mark optimistically — a failed handshake
        // closes the socket and resets everything.
        ready = true
    }

    private func open(path: String) -> Bool {
        let sock = socket(AF_UNIX, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else {
            close(sock)
            return false
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { dst in
            for (i, b) in bytes.enumerated() { dst[i] = b }
        }
        let len = socklen_t(MemoryLayout<sockaddr_un>.size)
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(sock, $0, len)
            }
        }
        guard result == 0 else { close(sock); return false }
        fd = sock
        return true
    }

    private func startReading() {
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.drainSocket() }
        source.resume()
        readSource = source
    }

    private func drainSocket() {
        var chunk = [UInt8](repeating: 0, count: 4096)
        let n = read(fd, &chunk, chunk.count)
        guard n > 0 else { teardown(); return }
        readBuffer.append(contentsOf: chunk[0..<n])

        while readBuffer.count >= 8 {
            let op = readBuffer.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
            let len = readBuffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
            let total = 8 + Int(UInt32(littleEndian: len))
            guard readBuffer.count >= total else { break }
            let body = readBuffer.subdata(in: 8..<total)
            readBuffer.removeSubrange(0..<total)
            handle(op: UInt32(littleEndian: op), body: body)
        }
    }

    private func handle(op: UInt32, body: Data) {
        switch op {
        case 3:  // Ping → Pong, same payload
            writeRaw(op: 4, body: body)
        case 2:  // Close
            teardown()
        default:
            break  // READY / command acks need no action
        }
    }

    private func write(op: UInt32, json: [String: Any]) {
        guard let body = try? JSONSerialization.data(withJSONObject: json) else { return }
        writeRaw(op: op, body: body)
    }

    private func writeRaw(op: UInt32, body: Data) {
        guard fd >= 0 else { return }
        var frame = Data()
        var o = op.littleEndian
        var l = UInt32(body.count).littleEndian
        frame.append(Data(bytes: &o, count: 4))
        frame.append(Data(bytes: &l, count: 4))
        frame.append(body)
        let result = frame.withUnsafeBytes { ptr -> Int in
            Darwin.send(fd, ptr.baseAddress, frame.count, 0)
        }
        if result < 0 { teardown() }
    }

    private func teardown() {
        readSource?.cancel()
        readSource = nil
        if fd >= 0 { close(fd) }
        fd = -1
        ready = false
        readBuffer.removeAll()
        lastSignature = ""
    }
}
