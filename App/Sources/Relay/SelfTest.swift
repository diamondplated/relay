import Security
import AppKit
import RelayCore

/// `Relay --self-test`: proves, from inside the signed and sandboxed app, that
/// the Keychain round-trips and the bundled helper starts and answers. Prints
/// one line per check and exits 0 only if all pass. Touches no real pairing.
enum SelfTest {
    static func silentWAV(seconds: Int = 1, rate: Int = 8000) -> Data {
        let samples = seconds * rate
        var data = Data()
        func add(_ string: String) { data.append(contentsOf: Array(string.utf8)) }
        func add32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        func add16(_ value: Int) { withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) } }
        add("RIFF"); add32(36 + samples * 2); add("WAVE")
        add("fmt "); add32(16); add16(1); add16(1); add32(rate); add32(rate * 2); add16(2); add16(16)
        add("data"); add32(samples * 2)
        data.append(Data(count: samples * 2))
        return data
    }

    @MainActor
    static func run() async {
        var ok = true
        func check(_ name: String, _ passed: Bool, _ detail: String = "") {
            print("\(passed ? "PASS" : "FAIL") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
            ok = ok && passed
        }

        let vault = KeychainSessionStore(account: "self-test")
        do {
            try vault.save("probe-1")
            try vault.save("probe-2")
            // What actually sits in the login Keychain must not be the session itself.
            var raw: CFTypeRef?
            let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                        kSecAttrService as String: vault.service,
                                        kSecAttrAccount as String: vault.account,
                                        kSecReturnData as String: true]
            SecItemCopyMatching(query as CFDictionary, &raw)
            let stored = (raw as? Data) ?? Data()
            check("session sealed to this Mac's Secure Enclave",
                  KeychainSessionStore.sealsToThisMac && !stored.isEmpty && stored.range(of: Data("probe-2".utf8)) == nil)
            let read = try vault.load()
            try vault.delete()
            let gone = try vault.load()
            check("keychain", read == "probe-2" && gone == nil)
        } catch {
            check("keychain", false, error.localizedDescription)
        }

        do {
            let transport = try ProcessTransport(executable: AppDelegate.helperURL()) { _ in }
            let connection = HelperConnection(transport: transport)
            await connection.run()
            struct Status: Decodable { var paired: Bool; var connected: Bool }
            let status = try await connection.request("status", as: Status.self, timeout: .seconds(10))
            check("helper status", !status.paired && !status.connected)
            do {
                try await connection.call("conversations.list", timeout: .seconds(10))
                check("helper refuses unpaired calls", false, "answered")
            } catch let error as HelperError {
                check("helper refuses unpaired calls", error.code == "not_paired" || error.code == "bad_request", error.code)
            }
            await connection.close()
        } catch {
            check("helper status", false, error.localizedDescription)
        }

        let home = NSHomeDirectory()
        // A second of silence as WAV, played through the in-memory loader: it
        // must become playable without any file appearing in the container.
        let tmpBefore = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        let playback = MemoryPlayback(data: SelfTest.silentWAV(), mime: "audio/wav")
        var playable = false
        for _ in 0..<150 where !playable {
            try? await Task.sleep(for: .milliseconds(100))
            playable = playback.player.currentItem?.status == .readyToPlay
        }
        let tmpAfter = (try? FileManager.default.contentsOfDirectory(atPath: NSTemporaryDirectory())) ?? []
        check("plays media from memory", playable,
              "status \(playback.player.currentItem?.status.rawValue ?? -1) \(playback.player.currentItem?.error?.localizedDescription ?? "")")
        let added = Set(tmpAfter).subtracting(tmpBefore)
        check("playback wrote no file", added.isEmpty, added.sorted().joined(separator: ", "))

        check("sandboxed", home.contains("/Library/Containers/io.github.diamondplated.Relay"), home)
        fflush(stdout)
        exit(ok ? 0 : 1)
    }
}

/// `Relay --demo --snapshot=out.png [--dark] [--size=1040x700]`: renders the
/// demo window into a PNG without needing Screen Recording permission (the app
/// draws its own window), then quits. The window sits off-screen meanwhile.
enum Snapshot {
    @MainActor
    static func runIfAsked() {
        let args = CommandLine.arguments
        // `--snapshot=path`: a bare path argument would make AppKit treat it as
        // a document to open, and SwiftUI then skips the main window.
        guard let arg = args.first(where: { $0.hasPrefix("--snapshot=") }) else { return }
        let out = URL(fileURLWithPath: String(arg.dropFirst("--snapshot=".count)))
        NSApp.appearance = NSAppearance(named: args.contains("--dark") ? .darkAqua : .aqua)
        var size = CGSize(width: 1040, height: 700)
        if let arg = args.first(where: { $0.hasPrefix("--size=") }) {
            let parts = arg.dropFirst("--size=".count).split(separator: "x").compactMap { Double($0) }
            if parts.count == 2 { size = CGSize(width: parts[0], height: parts[1]) }
        }
        Task { @MainActor in
            var found: NSWindow?
            for _ in 0..<50 where found == nil {
                try? await Task.sleep(for: .milliseconds(200))
                found = NSApp.windows.first { $0.canBecomeMain && $0.contentView != nil }
            }
            guard let window = found else {
                print("no window; windows: \(NSApp.windows.map { "\(type(of: $0)) main=\($0.canBecomeMain) visible=\($0.isVisible)" })")
                exit(2)
            }
            window.setFrame(CGRect(x: -6000, y: 200, width: size.width, height: size.height), display: true)
            try? await Task.sleep(for: .seconds(2.5))
            guard let view = window.contentView?.superview ?? window.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { exit(3) }
            view.cacheDisplay(in: view.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: out)
            print("wrote \(out.path)")
            exit(0)
        }
    }
}
