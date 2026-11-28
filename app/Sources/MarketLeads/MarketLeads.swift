// A window over the npm steps: runs each one as `node src/<step>.ts`, shows its output, and polls
// data/leads.db (read-only) for what is waiting. The scripts stay the source of truth.
import SwiftUI
import SQLite3

struct Action: Identifiable, Sendable {
    let label: String
    let args: [String]
    var confirm = false
    var id: String { label }
}

struct Step: Identifiable, Sendable {
    let id: String
    let title: String
    let blurb: String
    let actions: [Action]
}

let steps: [Step] = [
    Step(id: "login", title: "Log in", blurb: "Opens Chrome on Instagram's login page. Use the personal account, never the business one, then close the window.",
         actions: [Action(label: "Open login", args: ["src/login.ts"])]),
    // --max 50 keeps sessions at the size CLAUDE.md asks for.
    Step(id: "fetch", title: "Fetch", blurb: "Visits up to 50 due accounts in a visible Chrome window (about 20 minutes). Leave it open behind other windows. If Instagram asks for a check, it stops: log in again and fetch later.",
         actions: [Action(label: "Fetch 50", args: ["src/fetch.ts", "--max", "50"])]),
    Step(id: "extract", title: "Extract", blurb: "Reads each new post on-device with Vision and Foundation Models.",
         actions: [Action(label: "Extract new", args: ["src/extract.ts"]), Action(label: "Retry errors too", args: ["src/extract.ts", "--retry"])]),
    Step(id: "enrich", title: "Enrich", blurb: "Looks up each new lead's website in a visible Chrome window and fills in missing details.",
         actions: [Action(label: "Enrich", args: ["src/enrich.ts"])]),
    Step(id: "leads", title: "Leads", blurb: "Lists the upcoming leads.",
         actions: [Action(label: "List leads", args: ["src/leads.ts"])]),
    Step(id: "send", title: "Send", blurb: "Posts the upcoming leads to the roundup at ROUNDUP_URL in .env.",
         actions: [Action(label: "Preview", args: ["src/send.ts", "--dry-run"]),
                   Action(label: "Send", args: ["--env-file-if-exists=.env", "src/send.ts"], confirm: true)]),
]

struct Counts { var due = 0, never = 0, new = 0, errors = 0, failed = 0, extracted = 0, skipped = 0 }

@MainActor @Observable final class Runner {
    var logs: [String: String] = [:]
    var lastLine: [String: String] = [:]
    var running: [String: Process] = [:]
    var counts = Counts()
    let repo: URL
    let node: String

    init() {
        guard let repo = Bundle.main.object(forInfoDictionaryKey: "RepoPath") as? String,
              let node = Bundle.main.object(forInfoDictionaryKey: "NodePath") as? String
        else { fatalError("Build the app with app/build.sh so it knows the repo and node paths") }
        self.repo = URL(fileURLWithPath: repo)
        self.node = node
    }

    // Login and fetch share one Chrome profile.
    func blocked(_ id: String) -> Bool {
        (id == "fetch" && running["login"] != nil) || (id == "login" && running["fetch"] != nil)
    }

    func run(_ id: String, _ args: [String]) {
        guard running[id] == nil, !blocked(id) else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: node)
        p.arguments = args
        p.currentDirectoryURL = repo
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = (node as NSString).deletingLastPathComponent + ":/usr/bin:/bin:/usr/sbin:/sbin"
        p.environment = env
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        logs[id] = "$ node \(args.joined(separator: " "))\n"
        lastLine[id] = nil
        pipe.fileHandleForReading.readabilityHandler = { h in
            let data = h.availableData
            if data.isEmpty { h.readabilityHandler = nil; return }
            let text = String(decoding: data, as: UTF8.self)
            Task { @MainActor in self.append(id, text) }
        }
        p.terminationHandler = { p in
            let code = p.terminationStatus
            Task { @MainActor in
                self.running[id] = nil
                self.append(id, "\n[\(code == 0 ? "done" : "exited with \(code)")]\n")
                self.refresh()
            }
        }
        do { try p.run(); running[id] = p } catch { append(id, "Could not start node: \(error)\n") }
    }

    func stop(_ id: String) { running[id]?.terminate() }
    func stopAll() { running.values.forEach { $0.terminate() } }

    private func append(_ id: String, _ text: String) {
        var log = (logs[id] ?? "") + text
        if log.count > 300_000 { log = String(log.suffix(200_000)) }
        logs[id] = log
        if let line = text.split(separator: "\n").last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty && !$0.hasPrefix("[done") && !$0.hasPrefix("[exited") }) {
            lastLine[id] = String(line)
        }
    }

    func refresh() {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(repo.appending(path: "data/leads.db").path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(db, 2000)
        func count(_ sql: String) -> Int {
            var st: OpaquePointer?
            defer { sqlite3_finalize(st) }
            guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, sqlite3_step(st) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(st, 0))
        }
        // Same rule as fetch.ts's --recent 7.
        let weekAgo = Int(Date().timeIntervalSince1970) - 7 * 86400
        counts.due = count("SELECT count(*) FROM accounts WHERE status = 'watched' AND (last_checked IS NULL OR last_checked < \(weekAgo))")
        counts.never = count("SELECT count(*) FROM accounts WHERE status = 'watched' AND last_checked IS NULL")
        counts.new = count("SELECT count(*) FROM posts WHERE status = 'new'")
        counts.errors = count("SELECT count(*) FROM posts WHERE status = 'error'")
        counts.failed = count("SELECT count(*) FROM posts WHERE status = 'failed'")
        counts.extracted = count("SELECT count(*) FROM posts WHERE status = 'extracted'")
        counts.skipped = count("SELECT count(*) FROM posts WHERE status = 'skipped'")
    }

    func badge(_ id: String) -> String? {
        switch id {
        case "fetch": "\(counts.due) due"
        case "extract": counts.errors > 0 ? "\(counts.new) new · \(counts.errors) err" : "\(counts.new) new"
        default: nil
        }
    }

    // Only the URL is read from .env; the key never leaves the file.
    var roundupURL: String {
        let env = (try? String(contentsOf: repo.appending(path: ".env"), encoding: .utf8)) ?? ""
        return env.split(separator: "\n").first { $0.hasPrefix("ROUNDUP_URL=") }.map { String($0.dropFirst("ROUNDUP_URL=".count)) } ?? "(not set)"
    }
}

@main struct MarketLeadsApp: App {
    @State private var runner = Runner()
    var body: some Scene {
        Window("Market Leads", id: "main") {
            ContentView()
                .environment(runner)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in runner.stopAll() }
                .frame(minWidth: 700, minHeight: 400)
        }
        .defaultSize(width: 1000, height: 650)
    }
}

struct ContentView: View {
    @Environment(Runner.self) private var runner
    @State private var selection: String? = "fetch"

    var body: some View {
        NavigationSplitView {
            List(steps, selection: $selection) { step in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(step.title)
                        Spacer()
                        if runner.running[step.id] != nil {
                            ProgressView().controlSize(.small)
                        } else if let badge = runner.badge(step.id) {
                            Text(badge).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                    if let line = runner.lastLine[step.id] {
                        Text(line).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .tag(step.id)
            }
            .safeAreaInset(edge: .bottom) {
                let c = runner.counts
                Text("\(c.never) accounts never checked\n\(c.extracted) posts extracted · \(c.skipped) skipped · \(c.failed) failed")
                    .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 260)
        } detail: {
            if let step = steps.first(where: { $0.id == selection }) { StepView(step: step) }
        }
        .task {
            while !Task.isCancelled {
                runner.refresh()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }
}

struct StepView: View {
    @Environment(Runner.self) private var runner
    let step: Step
    @State private var confirming: Action?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(step.blurb).foregroundStyle(.secondary)
            HStack {
                if runner.running[step.id] != nil {
                    Button("Stop", role: .destructive) { runner.stop(step.id) }
                } else {
                    ForEach(step.actions) { action in
                        Button(action.label) {
                            if action.confirm { confirming = action } else { runner.run(step.id, action.args) }
                        }
                        .disabled(runner.blocked(step.id))
                    }
                }
            }
            ScrollViewReader { proxy in
                ScrollView {
                    Text(runner.logs[step.id] ?? "No output yet.")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                    Color.clear.frame(height: 1).id("end")
                }
                .background(.background.secondary, in: .rect(cornerRadius: 6))
                .onChange(of: runner.logs[step.id]) { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
        .padding()
        .navigationTitle(step.title)
        .confirmationDialog("Send leads to \(runner.roundupURL)?", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { action in
            Button("Send") { runner.run(step.id, action.args) }
        }
    }
}
