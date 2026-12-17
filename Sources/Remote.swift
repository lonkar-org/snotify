// Remote.swift - posts made on another machine, shown here (docs/remote.md).
//
// The resident Snotify keeps one ssh connection to each host in
// `snotify config remote` and forwards a unix socket onto it:
//   ssh -N -R $XDG_RUNTIME_DIR/snotify/mac-NAME.sock:~/.local/state/snotify/remote/HOST.sock HOST
// linux/snotify-app on the host, with `banners remote` (or `auto` and no
// display), writes its history file as always and then hands the file to every
// mac-*.sock it finds: the file's name, a newline, the file. This end writes
// its own copy under the same name with `remote.host` and `remote.received`,
// posts the banner, and answers `ok`. Nothing here listens on a port and the
// mesh VPN's own client is never run; ssh reaches the host however the ssh
// config says to.
//
// On every connect the posts made while the link was down are copied across
// without banners: `snotify history --since T --paths` on the host, T the
// newest post already here from it, each file sent back length-prefixed.
//
// A link is started at launch, on wake, when the network path comes back and
// once more 30 seconds after ssh exits. Nothing else retries, per mucus.md's
// "never polling". The state of each link is a file beside its socket, so
// `snotify config remote` in another process can say it.
//
// A remote post's on_click is never run here: it was written for the other
// machine. Its click opens Info until tmux-companion has `host goto`.

import AppKit
import Network

enum Remote {
    static var dir: String { stateDir + "/remote" }

    static var hosts: [String] {
        get { Config.defaults.stringArray(forKey: "remote") ?? [] }
        set { Config.defaults.set(newValue, forKey: "remote"); Config.defaults.synchronize() }
    }

    static func localSocket(_ host: String) -> String { dir + "/" + host + ".sock" }
    static func stateFile(_ host: String) -> String { dir + "/" + host + ".state" }
    static func pidFile(_ host: String) -> String { dir + "/" + host + ".pid" }

    static func state(_ host: String) -> String {
        let s = (try? String(contentsOfFile: stateFile(host), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (s?.isEmpty ?? true) ? "not running" : s!
    }

    /// This Mac's name on the other end: the short hostname, lowercased, so
    /// two Macs on one host get a socket each.
    static let macName: String = {
        var buf = [CChar](repeating: 0, count: 256)
        var n = gethostname(&buf, 256) == 0 ? String(cString: buf).lowercased() : "mac"
        if let dot = n.firstIndex(of: ".") { n = String(n[..<dot]) }
        n = String(n.unicodeScalars.filter { ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" }.map(Character.init))
        return n.isEmpty ? "mac" : n
    }()

    /// An ssh alias or user@host; nothing ssh would read as an option or a
    /// shell would split.
    static func validHost(_ h: String) -> Bool {
        !h.isEmpty && !h.hasPrefix("-") && h.unicodeScalars.allSatisfy {
            ("a"..."z").contains($0) || ("A"..."Z").contains($0) || ("0"..."9").contains($0) || ".-_@".unicodeScalars.contains($0)
        }
    }

    /// A history file's name as both builds make them:
    /// 2026-10-10T19-08-33.512-3fa9c1.md. No slash, so it can't leave the directory.
    static func validName(_ n: String) -> Bool {
        n.hasSuffix(".md") && !n.hasPrefix(".") && n.count < 80 && n.unicodeScalars.allSatisfy {
            ("0"..."9").contains($0) || ("a"..."f").contains($0) || "T-.dm".unicodeScalars.contains($0)
        }
    }

    static let sshOptions = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=10"]

    /// `snotify config remote add|remove HOST`. Returns what to print, or an
    /// error as the second value.
    static func configure(_ verb: String, _ host: String) -> (String, String?) {
        guard validHost(host) else { return ("", "\(host) is not an ssh host name") }
        var list = hosts
        switch verb {
        case "add":
            if !list.contains(host) { list.append(host); hosts = list }
            var out = "remote: " + list.joined(separator: ", ")
            // The link lives in the resident instance, which the LaunchAgent runs.
            if !LoginAgent.installed {
                if let err = LoginAgent.install() { return ("", "the link needs the resident Snotify: " + err) }
                out += "\nlogin: on, so the resident Snotify keeps the link"
            }
            IPC.post(IPC.settings)
            return (out, nil)
        case "remove":
            list.removeAll { $0 == host }
            hosts = list
            for f in [stateFile(host), localSocket(host), pidFile(host)] { try? FileManager.default.removeItem(atPath: f) }
            IPC.post(IPC.settings)
            return ("remote: " + (list.isEmpty ? "none" : list.joined(separator: ", ")), nil)
        default:
            return ("", "usage: snotify config remote [add|remove HOST]")
        }
    }

    /// A host's colour in the history: the same host gets the same colour in
    /// every run, so posts from one machine read as one at a glance. FNV-1a
    /// over the name, since Swift's hashValue is seeded per process. Six hues
    /// that stay apart from each other: no red or pink, which the list uses
    /// for a failed post, no green, the usual "done" icon, and no cyan or
    /// mint, which teal is too close to (compute2 and compute3 came out teal
    /// and cyan on the first try and read as one).
    static func color(_ host: String) -> NSColor {
        let palette: [NSColor] = [.systemBlue, .systemPurple, .systemOrange, .systemTeal, .systemBrown, .systemIndigo]
        var h: UInt32 = 2166136261
        for b in host.lowercased().utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return palette[Int(h % UInt32(palette.count))]
    }

    static func describe() -> String {
        hosts.isEmpty ? "none" : hosts.map { "\($0) (\(state($0)))" }.joined(separator: ", ")
    }

    struct Result { var status: Int32; var stdout: Data; var stderr: String }

    /// One ssh command to completion, or killed after `timeout` seconds.
    /// Blocks; call it off the main thread.
    static func ssh(_ host: String, _ command: String, timeout: TimeInterval) -> Result? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = sshOptions + [host, command]
        let out = Pipe(), err = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        do { try p.run() } catch { return nil }
        let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
        var errData = Data()
        let reader = DispatchQueue.global()
        let group = DispatchGroup()
        group.enter()
        reader.async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        group.wait()
        p.waitUntilExit()
        killer.cancel()
        return Result(status: p.terminationStatus, stdout: data, stderr: String(decoding: errData, as: UTF8.self))
    }

    static func lastLine(_ s: String) -> String? {
        s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.last { !$0.isEmpty }
    }
}

/// The links of the resident instance, and what they hand in.
final class RemoteHub {
    private var links: [String: RemoteLink] = [:]
    private let monitor = NWPathMonitor()
    private var pathSeen = false
    private var pathUp = true
    private var signals: [DispatchSourceSignal] = []
    /// Posts a received entry's banner; the entry is already written.
    let deliver: (HistoryEntry) -> Void

    init(deliver: @escaping (HistoryEntry) -> Void) {
        self.deliver = deliver
        try? FileManager.default.createDirectory(atPath: Remote.dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.kick()
        }
        // The first update is the path as it stands; a later one that comes
        // back up is a network that changed under a link.
        monitor.pathUpdateHandler = { [weak self] path in
            DispatchQueue.main.async {
                guard let self = self else { return }
                let up = path.status == .satisfied
                defer { self.pathSeen = true; self.pathUp = up }
                if self.pathSeen && up { self.kick() }
            }
        }
        monitor.start(queue: DispatchQueue.global(qos: .utility))
        // launchd's bootout and a plain kill send SIGTERM, which ends the
        // process without applicationWillTerminate: the ssh children would
        // outlive it and keep the forward. Stop them first, then go.
        for sig in [SIGTERM, SIGINT, SIGHUP] {
            signal(sig, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: sig, queue: .main)
            s.setEventHandler { [weak self] in
                self?.stopAll()
                exit(0)
            }
            s.resume()
            signals.append(s)
        }
        reload()
    }

    /// The hosts in the config, after `snotify config remote add|remove`.
    func reload() {
        let want = Set(Remote.hosts)
        for (h, l) in links where !want.contains(h) {
            l.stop()
            links[h] = nil
        }
        for h in Remote.hosts where links[h] == nil {
            let l = RemoteLink(host: h, hub: self)
            links[h] = l
            l.start()
        }
    }

    func kick() { links.values.forEach { $0.startIfDown() } }

    /// The menu's "reconnect" on a down host.
    func reconnect(_ host: String) { links[host]?.startIfDown() }

    func stopAll() { links.values.forEach { $0.stop() } }

    /// The newest post already here from this host, as the host wrote its
    /// time: what the catch-up asks for everything since.
    func newest(from host: String) -> String? {
        HistoryEntry.all().first { $0["remote.host"] == host }?["time"]
    }

    /// One file from a host: written here under its own name, with a banner
    /// unless it is a catch-up. True when this end has it, so the sender
    /// hears `ok`; a file already here counts.
    func receive(name: String, text: String, host: String, catchup: Bool) -> Bool {
        guard Remote.validName(name), var e = HistoryEntry.parse(text, path: historyDir + "/" + name) else {
            NSLog("Snotify: %@ sent something that is not a history file (%@)", host, name)
            return false
        }
        if FileManager.default.fileExists(atPath: e.path) { return true }
        e.set("remote.host", host)
        e.set("remote.received", HistoryEntry.iso.string(from: Date()))
        if catchup { e.set("remote.catchup", "true") }
        e.set("status", catchup ? "kept: copied on reconnect" : "posting")
        e.write()
        if !catchup { deliver(e) }
        return true
    }
}

/// One host: the local socket its posts arrive on, and the ssh that forwards
/// the host's end of it here.
final class RemoteLink {
    let host: String
    private weak var hub: RemoteHub?
    private let queue: DispatchQueue
    private var acceptSource: DispatchSourceRead?
    private var ssh: Process?
    private var connecting = false
    private var retried = false
    private var stopped = false

    init(host: String, hub: RemoteHub) {
        self.host = host
        self.hub = hub
        queue = DispatchQueue(label: "org.lonkar.snotify.remote." + host)
    }

    func start() {
        stopped = false
        listen()
        connect()
    }

    func startIfDown() {
        guard !stopped, !connecting, !(ssh?.isRunning ?? false) else { return }
        connect()
    }

    func stop() {
        stopped = true
        ssh?.terminationHandler = nil
        ssh?.terminate()
        ssh = nil
        acceptSource?.cancel()
        acceptSource = nil
        unlink(Remote.localSocket(host))
        try? FileManager.default.removeItem(atPath: Remote.stateFile(host))
        try? FileManager.default.removeItem(atPath: Remote.pidFile(host))
    }

    private func setState(_ s: String) {
        try? (s + "\n").write(toFile: Remote.stateFile(host), atomically: true, encoding: .utf8)
    }

    // MARK: the local socket

    private func listen() {
        let path = Remote.localSocket(host)
        unlink(path)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { setState("down: no socket: " + String(cString: strerror(errno))); return }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: addr.sun_path) else {
            close(fd)
            setState("down: socket path too long: " + path)
            return
        }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            bytes.withUnsafeBytes { raw.copyMemory(from: $0) }
        }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, Darwin.listen(fd, 8) == 0 else {
            setState("down: cannot listen on \(path): " + String(cString: strerror(errno)))
            close(fd)
            return
        }
        chmod(path, 0o600)
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in
            let c = accept(fd, nil, nil)
            if c >= 0 { self?.serve(c) }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        acceptSource = source
    }

    /// One post: read to the end, write it here, answer ok.
    private func serve(_ c: Int32) {
        defer { close(c) }
        var tv = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buf = [UInt8](repeating: 0, count: 65536)
        while data.count < 16 << 20 {
            let n = read(c, &buf, buf.count)
            if n <= 0 { break }
            data.append(buf, count: n)
        }
        guard let nl = data.firstIndex(of: 10) else { return }
        let name = String(decoding: data[data.startIndex..<nl], as: UTF8.self)
        let text = String(decoding: data[data.index(after: nl)...], as: UTF8.self)
        var ok = false
        DispatchQueue.main.sync { ok = self.hub?.receive(name: name, text: text, host: self.host, catchup: false) ?? false }
        if ok { _ = "ok\n".withCString { write(c, $0, 3) } }
    }

    // MARK: the ssh

    private func connect() {
        guard !stopped, !connecting else { return }
        connecting = true
        setState("connecting")
        let host = self.host
        // The host's end: its runtime dir, with this Mac's socket from a
        // dropped connection removed, since sshd won't bind over it unless
        // its config says StreamLocalBindUnlink.
        let prep = "d=\"${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/snotify\"; mkdir -p \"$d\" && chmod 700 \"$d\" && rm -f \"$d/mac-\(Remote.macName).sock\" && printf '%s\\n' \"$d\""
        queue.async { [weak self] in
            let r = Remote.ssh(host, prep, timeout: 30)
            DispatchQueue.main.async {
                guard let self = self else { return }
                guard let r = r, r.status == 0,
                      let dir = Remote.lastLine(String(decoding: r.stdout, as: UTF8.self)), dir.hasPrefix("/") else {
                    self.connecting = false
                    self.exited(r.flatMap { Remote.lastLine($0.stderr) } ?? "cannot run ssh")
                    return
                }
                self.forward(remoteSocket: dir + "/mac-" + Remote.macName + ".sock")
            }
        }
    }

    private func forward(remoteSocket: String) {
        guard !stopped else { connecting = false; return }
        killStale()
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = Remote.sshOptions + ["-N", "-o", "ExitOnForwardFailure=yes", "-o", "ServerAliveInterval=30",
                                           "-o", "ServerAliveCountMax=3", "-R", remoteSocket + ":" + Remote.localSocket(host), host]
        let err = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        p.standardError = err
        p.terminationHandler = { [weak self] proc in
            let why = Remote.lastLine(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            DispatchQueue.main.async {
                guard let self = self, self.ssh === proc else { return }
                self.ssh = nil
                self.connecting = false
                try? FileManager.default.removeItem(atPath: Remote.pidFile(self.host))
                self.exited(why ?? "ssh exited \(proc.terminationStatus)")
            }
        }
        do { try p.run() } catch {
            connecting = false
            exited("cannot run ssh: " + error.localizedDescription)
            return
        }
        ssh = p
        try? "\(p.processIdentifier)\n".write(toFile: Remote.pidFile(host), atomically: true, encoding: .utf8)
        // ssh -N says nothing when the forward is up; still running after a
        // few seconds with ExitOnForwardFailure means it is.
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self = self, self.ssh === p, p.isRunning else { return }
            self.connecting = false
            self.retried = false
            self.setState("connected")
            self.catchUp()
        }
    }

    /// An ssh this link started before the resident instance was killed
    /// still holds the forward; it goes before a new one starts.
    private func killStale() {
        guard let s = try? String(contentsOfFile: Remote.pidFile(host), encoding: .utf8),
              let pid = pid_t(s.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 0,
              let k = Sender.kinfo(pid), Sender.comm(k) == "ssh" else { return }
        kill(pid, SIGTERM)
    }

    private func exited(_ why: String) {
        guard !stopped else { return }
        setState("down: " + why)
        if !retried {
            retried = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.startIfDown() }
        }
    }

    // MARK: the catch-up

    private func catchUp() {
        // The host's own time format; a first connect takes the last day.
        // A host on a build from before 2026-12 takes only whole days, so
        // that is the fallback: a day or two too much, and this end skips the
        // files it already has.
        let since = hub?.newest(from: host) ?? "1d"
        guard since.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789T:+-.Zd").contains($0) }) else { return }
        let days = HistoryEntry.iso.date(from: since).map { Int(-$0.timeIntervalSinceNow / 86400) + 1 } ?? 1
        let script = "s=$(command -v snotify || printf '%s' \"$HOME/.local/bin/snotify\"); "
            + "{ \"$s\" history --since \(since) --limit 0 --paths 2>/dev/null"
            + " || \"$s\" history --since \(max(days, 1))d --limit 0 --paths; }"
            + " | while IFS= read -r p; do "
            + "printf '%s %s\\n' \"$(wc -c < \"$p\" | tr -d ' ')\" \"${p##*/}\"; cat \"$p\"; done"
        let host = self.host
        queue.async { [weak self] in
            guard let r = Remote.ssh(host, script, timeout: 120), r.status == 0 else { return }
            let files = RemoteLink.split(r.stdout)
            DispatchQueue.main.async {
                guard let hub = self?.hub else { return }
                let got = files.filter { hub.receive(name: $0.name, text: $0.text, host: host, catchup: true) }.count
                if got > 0 { NSLog("Snotify: %d from %@ while the link was down", got, host) }
            }
        }
    }

    /// "LENGTH NAME\n" then LENGTH bytes, repeated.
    static func split(_ data: Data) -> [(name: String, text: String)] {
        var out: [(name: String, text: String)] = []
        var i = data.startIndex
        while i < data.endIndex, let nl = data[i...].firstIndex(of: 10) {
            let header = String(decoding: data[i..<nl], as: UTF8.self).split(separator: " ", maxSplits: 1)
            guard header.count == 2, let n = Int(header[0]), n >= 0 else { break }
            let start = data.index(after: nl)
            guard let end = data.index(start, offsetBy: n, limitedBy: data.endIndex) else { break }
            out.append((String(header[1]), String(decoding: data[start..<end], as: UTF8.self)))
            i = end
        }
        return out
    }
}
