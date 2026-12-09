import SwiftUI
import AppKit
import ServiceManagement
import UserNotifications
import Sparkle
import YTArrCore

/// Menu-bar host: runs the YTArr server in-process.
@main
struct MyApp: App {
    @State private var host = ServerHost()
    private let updater = Updater()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(host: host, updater: updater)
        } label: {
            Image("MenuBarIcon")
        }
        .menuBarExtraStyle(.menu)

        Window("YTArr Settings", id: "settings") { SettingsView() }
            .windowResizability(.contentSize)
    }
}

@MainActor
@Observable
final class ServerHost {
    var status: Engine.Status?
    var error: String?

    @ObservationIgnored let config: WebConfig
    @ObservationIgnored private let store = Store()
    @ObservationIgnored private let engine: Engine
    @ObservationIgnored private var serverTask: Task<Void, Never>?
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private var downloadActivity: NSObjectProtocol?

    var url: URL { URL(string: "http://\(config.bind == "0.0.0.0" ? "localhost" : config.bind):\(config.port)")! }

    init() {
        AppInfo.version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
        AppInfo.build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        ServerPrefs.migrateLegacyPassword()
        Notifier.requestAuthorization()
        let lan = ServerPrefs.listenOnLAN
        // LAN access without a password is never allowed.
        let pw = ServerPrefs.password
        let bindLAN = lan && !pw.isEmpty
        config = WebConfig(bind: bindLAN ? "0.0.0.0" : "127.0.0.1", port: ServerPrefs.port, password: pw.isEmpty ? nil : pw, username: ServerPrefs.username)
        engine = Engine(store: store)
        // Stay responsive for scheduled checks (no App Nap) but still let the Mac idle-sleep.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep, .automaticTerminationDisabled, .suddenTerminationDisabled],
            reason: "YTArr scheduled downloads")
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [engine] _ in
            // Stop yt-dlp children before we exit (wait briefly; the engine is its own actor).
            let sem = DispatchSemaphore(value: 0)
            Task.detached { await engine.stop(); sem.signal() }
            _ = sem.wait(timeout: .now() + 2)
        }
        start()
    }

    private func start() {
        let (store, engine, config) = (store, engine, config)
        serverTask = Task {
            await engine.setNotifier { notice in Notifier.send(notice) }
            await engine.start()
            do { try await runWebServer(store: store, engine: engine, config: config) }
            catch { await MainActor.run { self.error = "Server stopped: \(error.localizedDescription)" } }
        }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let s = await engine.status()
                await MainActor.run { self?.status = s; self?.updateSleepAssertion(busy: s.running != nil || s.updating) }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    /// While a download is running, keep the Mac from idle-sleeping so it finishes.
    private func updateSleepAssertion(busy: Bool) {
        if busy, downloadActivity == nil {
            downloadActivity = ProcessInfo.processInfo.beginActivity(options: [.idleSystemSleepDisabled], reason: "YTArr downloading")
        } else if !busy, let a = downloadActivity {
            ProcessInfo.processInfo.endActivity(a); downloadActivity = nil
        }
    }

    func checkAll() { Task { await engine.checkAll() } }
    func pauseDownloads() { Task { await engine.pauseDownloads(minutes: nil) } }
    func resumeDownloads() { Task { await engine.resumeDownloads() } }
    func updateYtDlp() { Task { await engine.updateYtDlpNow() } }
    func openUI() { NSWorkspace.shared.open(url) }
}

struct MenuContent: View {
    let host: ServerHost
    let updater: Updater
    @Environment(\.openWindow) private var openWindow
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @AppStorage(Updater.betaKey) private var betaUpdates = false

    var body: some View {
        if let e = host.error { Text(e) }
        if let s = host.status {
            if s.updating { Text("Updating yt-dlp...") }
            else if let r = s.running { Text("Downloading: \(r)"); if !s.progress.isEmpty { Text(s.progress) } }
            else { Text("Idle") }
            if !s.queued.isEmpty { Text("Queued: \(s.queued.count)") }
            Text("YTArr \(AppInfo.display)")
            Text(s.ytdlpVersion.map { "yt-dlp \($0)" } ?? "yt-dlp not installed yet")
            if s.ffmpegDir == nil { Text("Warning: ffmpeg not found (brew install ffmpeg)") }
        }
        Divider()
        Button("Open Web UI") { host.openUI() }.keyboardShortcut("o")
        if host.status?.downloadsPaused == true {
            Button("Resume Downloads") { host.resumeDownloads() }
        } else {
            Button("Pause Downloads") { host.pauseDownloads() }
        }
        Button("Check All Sources Now") { host.checkAll() }
        Button("Update yt-dlp Now") { host.updateYtDlp() }
        Button("Check for YTArr Updates...") { updater.checkForUpdates() }
            .disabled(!updater.isConfigured)
        Toggle("Get Beta Updates", isOn: $betaUpdates)
            .disabled(!updater.isConfigured)
            .help("Also offer test builds from open pull requests. Turn it off to wait for the next release.")
        Button("Settings...") { NSApplication.shared.activate(ignoringOtherApps: true); openWindow(id: "settings") }.keyboardShortcut(",")
        Divider()
        Toggle("Launch at Login", isOn: $launchAtLogin)
            .onChange(of: launchAtLogin) { _, on in
                do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                catch { launchAtLogin = SMAppService.mainApp.status == .enabled }
            }
        Divider()
        Button("Quit YTArr") { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
    }
}

/// Posts system notifications for the engine's notices (new downloads, sources that start failing).
enum Notifier {
    static var enabled: Bool { UserDefaults.standard.object(forKey: "notify") as? Bool ?? true }

    static func requestAuthorization() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func send(_ notice: Engine.Notice) {
        guard enabled else { return }
        let c = UNMutableNotificationContent()
        c.title = notice.title
        c.body = notice.body
        if notice.kind == .problem { c.sound = .default }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }
}

/// Sparkle self-updater. It only starts when a real public key is in Info.plist (SUPublicEDKey),
/// so a build made before the key is set up doesn't show update errors.
final class Updater {
    /// UserDefaults key for the menu's "Get Beta Updates" toggle.
    static let betaKey = "BetaUpdates"
    let controller: SPUStandardUpdaterController
    let isConfigured: Bool
    private let feeds = FeedChooser()

    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        // Debug builds (run from Xcode) never self-update: Sparkle would replace the build product
        // Xcode is debugging with the released app, which breaks the build folder and the debugger.
        #if DEBUG
        isConfigured = false
        #else
        isConfigured = !key.isEmpty && !key.hasPrefix("REPLACE")
        #endif
        // Sparkle keeps a weak reference to its delegate; `feeds` is owned here.
        controller = SPUStandardUpdaterController(startingUpdater: isConfigured, updaterDelegate: feeds, userDriverDelegate: nil)
    }

    func checkForUpdates() { controller.checkForUpdates(nil) }
}

/// With beta updates on, Sparkle reads the beta feed (the newest pull-request build or release, published by the
/// Beta build and Release workflows) instead of SUFeedURL, which only ever lists full releases.
final class FeedChooser: NSObject, SPUUpdaterDelegate {
    static let betaFeed = "https://github.com/bigdoodr/ytarr/releases/download/beta-feed/appcast-beta.xml"
    func feedURLString(for updater: SPUUpdater) -> String? {
        UserDefaults.standard.bool(forKey: Updater.betaKey) ? Self.betaFeed : nil
    }
}
