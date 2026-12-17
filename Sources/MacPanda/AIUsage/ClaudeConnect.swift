import AppKit

/// "Sign in with Claude" for AI Usage.
///
/// MacPanda never handles your Claude password or sign-in tokens. It asks Claude Code, Anthropic's
/// own app, to sign you in (`claude auth login`): your browser opens claude.ai, you approve, and
/// Claude Code stores the sign-in in its own config folder. MacPanda then reads only the account's
/// email/organization and the official usage numbers Claude Code hands to its status line.
/// (Anthropic doesn't allow third-party apps to offer claude.ai login themselves, so this is the
/// supported way to connect a Pro/Max account.)
///
/// Each account lives in its own Claude Code folder: the first in ~/.claude, then ~/.claude-account2, …
@MainActor
enum ClaudeCLI {
    /// Where Anthropic's installer puts `claude`, plus the usual package-manager locations.
    static var candidates: [String] {
        let h = AIUsage.home
        return [h + "/.local/bin/claude", h + "/.claude/local/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude",
                h + "/.npm-global/bin/claude", h + "/.bun/bin/claude", h + "/.volta/bin/claude"]
    }

    /// Path to Claude Code, or nil if it isn't installed.
    static func find() -> String? {
        if let p = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) { return p }
        // Last resort: ask a login shell (covers nvm, asdf and custom PATHs).
        let out = run("/bin/zsh", ["-lc", "command -v claude"], timeout: 4).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: out) ? out : nil
    }

    static var environmentPath: String {
        let h = AIUsage.home
        return [h + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
    }

    /// Environment for running Claude Code against one account folder (nil = the default ~/.claude).
    static func environment(configDir: String?) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = environmentPath
        env.removeValue(forKey: "CLAUDE_CONFIG_DIR")
        if let configDir, configDir != AIUsage.home + "/.claude" { env["CLAUDE_CONFIG_DIR"] = configDir }
        return env
    }

    struct Result { var status: Int32; var output: String }

    /// Runs a short command synchronously (small outputs only).
    @discardableResult
    static func run(_ tool: String, _ args: [String], env: [String: String]? = nil, timeout: Double = 10) -> Result {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        if let env { p.environment = env }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return Result(status: -1, output: "") }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(50_000) }
        if p.isRunning { p.terminate() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        return Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    struct AuthStatus { var loggedIn: Bool; var email: String?; var method: String? }

    /// `claude auth status` for one account folder (JSON; never includes tokens).
    static func authStatus(claude: String, configDir: String?) -> AuthStatus {
        let r = run(claude, ["auth", "status"], env: environment(configDir: configDir), timeout: 10)
        let json = r.output.firstIndex(of: "{").map { String(r.output[$0...]) } ?? ""
        let o = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let loggedIn = (o?["loggedIn"] as? Bool) ?? (r.status == 0)
        let email = (o?["email"] as? String) ?? (o?["emailAddress"] as? String) ?? ((o?["account"] as? [String: Any])?["email"] as? String)
        return AuthStatus(loggedIn: loggedIn, email: email, method: o?["authMethod"] as? String)
    }

    /// Folder for a new account: ~/.claude if nobody is signed in there yet, otherwise the next free ~/.claude-accountN.
    static func folderForNewAccount(claude: String) -> String {
        let def = AIUsage.home + "/.claude"
        if !authStatus(claude: claude, configDir: def).loggedIn { return def }
        var n = 2
        while FileManager.default.fileExists(atPath: AIUsage.home + "/.claude-account\(n)") { n += 1 }
        return AIUsage.home + "/.claude-account\(n)"
    }
}

/// The "Connect Claude account" window.
@MainActor
final class ClaudeConnect: NSObject, NSWindowDelegate {
    static let shared = ClaudeConnect()

    enum State: Equatable {
        case intro(needsInstall: Bool)
        case installing
        case waiting(url: String?)
        case done(name: String)
        case failed(String)
    }

    private var window: NSWindow?
    private var state: State = .intro(needsInstall: false)
    private var process: Process?
    private var stdin: Pipe?
    private var configDir: String?
    private var loginURL: String?
    private var cancelled = false
    private let emailField = NSTextField()
    private let codeField = NSTextField()

    // MARK: Opening

    /// Opens the window. `configDir` signs in to that specific folder (e.g. "Sign in" on an existing
    /// card); nil picks the folder automatically (a new account).
    func start(configDir: String? = nil) {
        self.configDir = configDir
        cancelled = false
        if window == nil { buildWindow() }
        set(.intro(needsInstall: ClaudeCLI.find() == nil))
        window?.center()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        Motion.popIn(window)
    }

    private func buildWindow() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
                         styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isMovableByWindowBackground = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        window = w
    }

    func windowWillClose(_ notification: Notification) { cancel(closeWindow: false) }

    private func set(_ s: State) {
        state = s
        guard let window else { return }
        let content = Self.view(for: s, email: emailField, code: codeField, actions: self)
        let fx = NSVisualEffectView()
        fx.material = .windowBackground
        fx.state = .active
        content.translatesAutoresizingMaskIntoConstraints = false
        fx.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: fx.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: fx.trailingAnchor),
            content.topAnchor.constraint(equalTo: fx.topAnchor),
            content.bottomAnchor.constraint(equalTo: fx.bottomAnchor),
        ])
        window.contentView = fx
        Motion.reveal(content)
    }

    // MARK: Views (also used by the README demo)

    /// Builds the window content for a state. Pure view code, no side effects.
    static func view(for s: State, email: NSTextField = NSTextField(), code: NSTextField = NSTextField(), actions: ClaudeConnect? = nil) -> NSView {
        let tint = ModuleID.aiUsage.tint
        var rows: [NSView] = []
        let badge = IconBadge(symbol: "sparkles", tint: tint, size: 56)
        rows.append(badge)

        func title(_ t: String) -> NSTextField { let l = Kit.label(t, size: 21, weight: .bold); l.alignment = .center; return l }
        func body(_ t: String) -> NSTextField { let l = Kit.wrapping(t, size: 12.5, width: 400); l.alignment = .center; return l }

        switch s {
        case .intro(let needsInstall):
            rows.append(title("Connect your Claude account"))
            rows.append(body("Sign in with your Claude Pro or Max account. Your browser opens claude.ai; approve, and you're connected. MacPanda then shows your 5-hour and weekly limits and daily usage."))
            email.placeholderString = "Email (optional, pre-fills the sign-in page)"
            email.bezelStyle = .roundedBezel
            email.font = .systemFont(ofSize: 13)
            email.translatesAutoresizingMaskIntoConstraints = false
            email.widthAnchor.constraint(equalToConstant: 320).isActive = true
            rows.append(email)
            let b = Kit.button(needsInstall ? "Install Claude Code & Sign in" : "Sign in with Claude", symbol: "person.crop.circle.badge.checkmark", prominent: true) { actions?.signIn() }
            b.controlSize = .large
            b.keyEquivalent = "\r"
            rows.append(b)
            rows.append(Kit.hstack([Kit.symbol("lock.shield", size: 12, color: .tertiaryLabelColor),
                                    Kit.wrapping(needsInstall
                                        ? "Sign-in is done by Claude Code, Anthropic's official app, which is installed first from claude.ai (about a minute). MacPanda never sees your password or tokens."
                                        : "Sign-in is done by Claude Code, Anthropic's official app. MacPanda never sees your password or tokens.",
                                                 size: 11, color: .tertiaryLabelColor, width: 360)], spacing: 6, align: .top))
        case .installing:
            rows.append(title("Installing Claude Code…"))
            rows.append(body("Downloading Anthropic's official installer from claude.ai. This takes about a minute."))
            rows.append(spinner())
            rows.append(Kit.button("Cancel") { actions?.cancel() })
        case .waiting(let url):
            rows.append(title("Approve in your browser"))
            rows.append(body("A claude.ai page opened. Choose your account and press Authorize. This window updates by itself."))
            rows.append(spinner())
            var links: [NSView] = []
            if url != nil { links.append(Kit.button("Open the page again", symbol: "safari") { actions?.reopen() }) }
            links.append(Kit.button("Cancel") { actions?.cancel() })
            rows.append(Kit.hstack(links, spacing: 10))
            code.placeholderString = "Shown a code instead? Paste it here"
            code.bezelStyle = .roundedBezel
            code.translatesAutoresizingMaskIntoConstraints = false
            code.widthAnchor.constraint(equalToConstant: 250).isActive = true
            rows.append(Kit.hstack([code, Kit.button("Submit") { actions?.submitCode() }], spacing: 6))
        case .done(let name):
            rows[0] = IconBadge(symbol: "checkmark", tint: .systemGreen, size: 56)
            rows.append(title("Connected"))
            rows.append(body("\(name) is connected and live limits are on. Your 5-hour and weekly usage appear after your next Claude Code message; daily history is already counted."))
            let b = Kit.button("Done", prominent: true) { actions?.window?.close() }
            b.controlSize = .large
            b.keyEquivalent = "\r"
            rows.append(b)
        case .failed(let message):
            rows[0] = IconBadge(symbol: "exclamationmark.triangle", tint: .systemOrange, size: 56)
            rows.append(title("Couldn't connect"))
            rows.append(body(message))
            rows.append(Kit.hstack([Kit.button("Try again", prominent: true) { actions?.start(configDir: actions?.configDir) },
                                    Kit.button("Close") { actions?.window?.close() }], spacing: 10))
        }
        let stack = Kit.vstack(rows, spacing: 14, align: .centerX)
        stack.edgeInsets = NSEdgeInsets(top: 44, left: 40, bottom: 30, right: 40)
        let root = NSView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 500),
            root.heightAnchor.constraint(equalToConstant: 420),
        ])
        return root
    }

    private static func spinner() -> NSView {
        let p = NSProgressIndicator()
        p.style = .spinning
        p.controlSize = .regular
        p.startAnimation(nil)
        return p
    }

    // MARK: Flow

    fileprivate func signIn() {
        Task { @MainActor in
            var claude = ClaudeCLI.find()
            if claude == nil {
                set(.installing)
                claude = await install()
                guard !cancelled else { return }
                guard let claude else {
                    set(.failed("Claude Code couldn't be installed. Check your internet connection, or install it yourself from claude.ai/code and try again."))
                    return
                }
                Log.event("Claude Code installed at \(claude)")
            }
            guard let claude else { return }
            let dir = configDir ?? ClaudeCLI.folderForNewAccount(claude: claude)
            configDir = dir
            try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
            login(claude: claude, dir: dir)
        }
    }

    /// Runs Anthropic's official installer (`curl -fsSL https://claude.ai/install.sh | bash`).
    private func install() async -> String? {
        let env = ClaudeCLI.environment(configDir: nil)
        return await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/bin/bash")
            p.arguments = ["-c", "curl -fsSL https://claude.ai/install.sh | bash"]
            p.environment = env
            p.standardOutput = FileHandle.nullDevice
            p.standardError = FileHandle.nullDevice
            p.terminationHandler = { _ in
                Task { @MainActor in cont.resume(returning: ClaudeCLI.find()) }
            }
            process = p
            if (try? p.run()) == nil { cont.resume(returning: nil) }
        }
    }

    private func login(claude: String, dir: String) {
        var args = ["auth", "login", "--claudeai"]
        let email = emailField.stringValue.trimmingCharacters(in: .whitespaces)
        if email.contains("@") { args += ["--email", email] }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: claude)
        p.arguments = args
        p.environment = ClaudeCLI.environment(configDir: dir)
        let out = Pipe(), inp = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = inp
        stdin = inp
        loginURL = nil
        out.fileHandleForReading.readabilityHandler = { h in
            let s = String(decoding: h.availableData, as: UTF8.self)
            guard let r = s.range(of: #"https://claude\.ai/oauth/authorize\S+"#, options: .regularExpression) else { return }
            let url = String(s[r])
            Task { @MainActor in
                ClaudeConnect.shared.loginURL = url
                if case .waiting = ClaudeConnect.shared.state { ClaudeConnect.shared.set(.waiting(url: url)) }
            }
        }
        p.terminationHandler = { proc in
            out.fileHandleForReading.readabilityHandler = nil
            let status = proc.terminationStatus
            Task { @MainActor in ClaudeConnect.shared.loginEnded(status: status, claude: claude, dir: dir) }
        }
        process = p
        do { try p.run() } catch {
            set(.failed("Claude Code didn't start: \(error.localizedDescription)"))
            return
        }
        set(.waiting(url: nil))
        Log.event("Claude sign-in started for \((dir as NSString).abbreviatingWithTildeInPath)")
    }

    private func loginEnded(status: Int32, claude: String, dir: String) {
        process = nil
        stdin = nil
        guard !cancelled else { return }
        let auth = ClaudeCLI.authStatus(claude: claude, configDir: dir)
        guard auth.loggedIn else {
            set(.failed(status == 0 ? "The sign-in didn't finish. Try again, and press Authorize on the claude.ai page."
                                    : "The sign-in was cancelled or didn't finish (code \(status)). Try again."))
            return
        }
        if let e = StatusBridge.install(configDir: dir) { Log.event("live limits not turned on: \(e)") }
        AIUsage.shared.discover()
        AIUsage.shared.refreshHistory(force: true)
        let name = auth.email ?? AIUsage.accountInfo(configDir: dir).label
        Log.event("Claude account connected (\((dir as NSString).abbreviatingWithTildeInPath))")
        set(.done(name: name))
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
        NotificationCenter.default.post(name: AIUsage.didChange, object: nil)
    }

    fileprivate func reopen() {
        if let u = loginURL.flatMap(URL.init(string:)) { NSWorkspace.shared.open(u) }
    }

    fileprivate func submitCode() {
        let code = codeField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty, let stdin else { return }
        stdin.fileHandleForWriting.write(Data((code + "\n").utf8))
        codeField.stringValue = ""
    }

    fileprivate func cancel(closeWindow: Bool = true) {
        cancelled = true
        if let p = process, p.isRunning { p.terminate() }
        process = nil
        stdin = nil
        if closeWindow { window?.close() }
    }

    /// Signs an account out of Claude Code (its folder and history stay).
    static func signOut(configDir: String) {
        guard let claude = ClaudeCLI.find() else { return }
        ClaudeCLI.run(claude, ["auth", "logout"], env: ClaudeCLI.environment(configDir: configDir), timeout: 15)
        _ = StatusBridge.uninstall(configDir: configDir)
        AIUsage.shared.discover()
        NotificationCenter.default.post(name: AIUsage.didChange, object: nil)
    }
}
