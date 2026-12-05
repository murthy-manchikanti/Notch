import AppKit
import SwiftUI
import Combine
import ApplicationServices

enum NotchActivity {
    case playback, teams, printQueue, reminders, systemStatus
    case airPods(AirPodsStatus)
    case connection(ConnectionEvent)
}

enum DesktopPlaybackMode: String, CaseIterable, Identifiable {
    case off, on, alongsideDot, bothSidesFull

    var id: String { rawValue }
    var title: String {
        switch self {
        case .off: return "Off"
        case .on: return "On"
        case .alongsideDot: return "With the playback dot"
        case .bothSidesFull: return "When both notch sides are full"
        }
    }

    static func saved(in defaults: UserDefaults) -> Self {
        if let value = defaults.string(forKey: "desktopPlaybackMode"), let mode = Self(rawValue: value) {
            return mode
        }
        return defaults.bool(forKey: "desktopLyricsEnabled") ? .bothSidesFull : .off
    }
}

final class NotchState: ObservableObject {
    @Published var theme = NotchTheme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .blue {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    @Published var accentMode = AccentMode(rawValue: UserDefaults.standard.string(forKey: "accentMode") ?? "") ?? .preset {
        didSet {
            UserDefaults.standard.set(accentMode.rawValue, forKey: "accentMode")
            updateArtworkAccent()
        }
    }
    @Published private(set) var customAccent: NSColor = {
        guard let channels = UserDefaults.standard.array(forKey: "customSRGBAccent") as? [Double],
              channels.count == 3, channels.allSatisfy({ (0...1).contains($0) }) else { return NotchTheme.blue.nsColor }
        return NSColor(srgbRed: channels[0], green: channels[1], blue: channels[2], alpha: 1)
    }()
    @Published private var artworkAccent: NSColor?
    private weak var sampledArtwork: NSImage?

    func selectPreset(_ preset: NotchTheme) {
        theme = preset
        accentMode = .preset
    }

    func setCustomAccent(_ color: Color) {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return }
        let components = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent].map { min(1, max(0, $0)) }
        customAccent = NSColor(srgbRed: components[0], green: components[1], blue: components[2], alpha: 1)
        UserDefaults.standard.set(components.map(Double.init), forKey: "customSRGBAccent")
    }

    private func updateArtworkAccent() {
        guard accentMode == .artwork, let image = playback?.artwork else {
            sampledArtwork = nil
            if artworkAccent != nil { artworkAccent = nil }
            return
        }
        guard sampledArtwork !== image else { return }
        sampledArtwork = image
        artworkAccent = ArtworkAccent.color(for: image)
    }

    let reminders = RemindersActivity()
    let timeline = PlaybackTimeline()
    let volume = SystemVolume()
    @Published var desktopPlaybackMode = DesktopPlaybackMode.saved(in: .standard) {
        didSet {
            UserDefaults.standard.set(desktopPlaybackMode.rawValue, forKey: "desktopPlaybackMode")
            if desktopPlaybackMode == .on { showsPlaybackLyrics = false }
            desktopPlaybackModeChanged?()
        }
    }
    @Published var desktopPlaybackSize: Double = {
        let value = UserDefaults.standard.double(forKey: "desktopPlaybackSize")
        return value.isFinite ? min(1, max(0, value)) : 0
    }() {
        didSet {
            UserDefaults.standard.set(desktopPlaybackSize, forKey: "desktopPlaybackSize")
            desktopPlaybackSizeChanged?()
        }
    }
    var desktopPlaybackSizeChanged: (() -> Void)?
    @Published var desktopSnapBehavior = DesktopSnapBehavior(rawValue: UserDefaults.standard.string(forKey: "desktopSnapBehavior") ?? "") ?? .automatic {
        didSet {
            UserDefaults.standard.set(desktopSnapBehavior.rawValue, forKey: "desktopSnapBehavior")
            desktopSnapBehaviorChanged?()
        }
    }
    var desktopSnapBehaviorChanged: (() -> Void)?
    @Published var desktopPlaybackStacked = false
    var desktopPlaybackModeChanged: (() -> Void)?
    var usesDesktopForMusic: Bool { desktopPlaybackMode == .on }
    var bothMenuSidesOccupied = false
    var showsDesktopPlayback: Bool {
        guard playback != nil else { return false }
        switch desktopPlaybackMode {
        case .off:
            return false
        case .on:
            return true
        case .alongsideDot:
            guard notchIsVisible, showsDetachedDot, case .playback? = detachedActivity else { return false }
            return true
        case .bothSidesFull:
            return bothMenuSidesOccupied
        }
    }
    var notchIsVisible = true

    func updatePlaybackPolling() {
        if showsDesktopPlayback || (expanded && notchIsVisible && (!showsPlaybackPill || isMusicPill)) {
            timeline.start()
        } else {
            timeline.stop()
        }
        if expanded && notchIsVisible && !showsPlaybackPill {
            volume.start()
        } else {
            volume.stop()
        }
    }
    var skipTrack: ((TrackSkip) -> Void)?
    var togglePlayback: (() -> Void)?
    @Published var changingPlayback = false
    @Published var skippingTrack = false
    @Published var skipMessage = ""
    var hoverWork: DispatchWorkItem?
    var pinned = false
    @Published var hoverToOpen = UserDefaults.standard.bool(forKey: "hoverToOpen") {
        didSet { hoverWork?.cancel(); UserDefaults.standard.set(hoverToOpen, forKey: "hoverToOpen") }
    }
    @Published var opensPlaybackPillOnDotClick = UserDefaults.standard.bool(forKey: "opensPlaybackPillOnDotClick") {
        didSet { UserDefaults.standard.set(opensPlaybackPillOnDotClick, forKey: "opensPlaybackPillOnDotClick") }
    }
    @Published var lyricsPlaybackMode = LyricsPlaybackMode(rawValue: UserDefaults.standard.string(forKey: "lyricsPlaybackMode") ?? "") ?? .letterWithDots {
        didSet { UserDefaults.standard.set(lyricsPlaybackMode.rawValue, forKey: "lyricsPlaybackMode") }
    }
    @Published var playbackLyricsEnabled = UserDefaults.standard.bool(forKey: "playbackPillLyricsEnabled") {
        didSet {
            UserDefaults.standard.set(playbackLyricsEnabled, forKey: "playbackPillLyricsEnabled")
            if showsPlaybackPill && !playbackLyricsEnabled { showsPlaybackLyrics = false }
        }
    }
    @Published var hoverLyricsEnabled = UserDefaults.standard.bool(forKey: "hoverLyricsEnabled") {
        didSet {
            UserDefaults.standard.set(hoverLyricsEnabled, forKey: "hoverLyricsEnabled")
            if !showsPlaybackPill && !hoverLyricsEnabled { showsPlaybackLyrics = false }
        }
    }
    @Published var showsPlaybackLyrics = false
    var lyricsVisible: Bool {
        guard expanded, showsPlaybackLyrics, playback != nil, !usesDesktopForMusic else { return false }
        return showsPlaybackPill ? isMusicPill && playbackLyricsEnabled : hoverLyricsEnabled && !teamsAudio.isActive
    }
    var panelDepth: CGFloat { 480 + (!showsPlaybackPill && lyricsVisible ? PlaybackLyrics.height + 14 : 0) }
    static let playbackPillDurationRange: ClosedRange<Double> = 1...30
    @Published var playbackPillDuration = NotchState.savedPlaybackPillDuration() {
        didSet { UserDefaults.standard.set(playbackPillDuration, forKey: "playbackPillDuration") }
    }

    private static func savedPlaybackPillDuration() -> Double {
        let saved = UserDefaults.standard.object(forKey: "playbackPillDuration") as? Double ?? 7
        return playbackPillDurationRange.contains(saved) ? saved.rounded() : 7
    }
    @Published var printActivity: PrintActivity?
    @Published var printSide: PrintIndicatorSide?
    @Published var hasPhysicalNotch = true
    @Published var rendersNotch = false
    var hasCollapsedNotch: Bool { hasPhysicalNotch || rendersNotch }
    var showsPrintActivity: Bool { printActivity != nil && printSide != nil && !expanded }
    @Published var showingAirPodsNotice = false
    @Published var airPods: AirPodsStatus?
    @Published var airPodsMessage = "Checking AirPods…"
    @Published var rightMenuFree = false
    var rightMenuOccupied = false
    var refreshAirPods: (() -> Void)?
    var airPodsDots: [AirPodsDot] { showsPrintActivity || !showingAirPodsNotice || airPods == nil || expanded || mergesIndicatorsIntoNotch ? [] : AirPodsLayout.dots(leftFree: !crowded, rightFree: rightMenuFree) }
    @Published var battery: BatteryStatus?
    @Published var teamsAudio = TeamsAudioActivity()
    @Published var audioOutput = "Audio output unavailable"
    @Published var connection: ConnectionEvent?
    @Published var appName = "Notch"
    @Published var frontmostBundleIdentifier: String?
    var mergesIndicatorsIntoNotch: Bool {
        MenuSpacePolicy.mergesIndicatorsIntoNotch(bundleIdentifier: frontmostBundleIdentifier)
    }
    @Published var menus: [MenuEntry] = []
    @Published var menuPlacementStatus = "Checking app-menu space…"
    @Published var trusted = false
    @Published var resettingPermissions = false
    @Published var menuReadSucceeded = false
    @Published var menuAccessStatus = "Checking Accessibility and menu read…"
    @Published var expanded = false
    @Published var showsPlaybackPill = false
    @Published var pillActivity: NotchActivity?
    var isMusicPill: Bool {
        if case .playback? = pillActivity { return true }
        return false
    }
    var panelWidth: CGFloat { expanded ? (showsPlaybackPill ? 350 : 420) : compactWidth }
    let playbackPillGap: CGFloat = 16
    var playbackPillTop: CGFloat { notchHeight + playbackPillGap }
    @Published var playbackStatus = "Checking system Now Playing…"
    @Published var playback: NowPlayingTrack? {
        didSet { updateArtworkAccent() }
    }
    @Published var notchWidth: CGFloat = 190
    @Published var notchHeight: CGFloat = 32
    @Published var indicatorDiameter: CGFloat = 22
    @Published var compactWidth: CGFloat = 190
    @Published var crowded = true
    @Published var showsIdleSystemDot = UserDefaults.standard.bool(forKey: "showsIdleSystemDot") {
        didSet { UserDefaults.standard.set(showsIdleSystemDot, forKey: "showsIdleSystemDot") }
    }
    var detachedActivity: NotchActivity? {
        if teamsAudio.isActive && !crowded { return .teams }
        if let connection { return .connection(connection) }
        if playback != nil && !usesDesktopForMusic { return .playback }
        if (reminders.dueCount ?? 0) > 0 { return .reminders }
        return showsIdleSystemDot ? .systemStatus : nil
    }
    var dotOnRight: Bool {
        if case .connection? = detachedActivity { return true }
        return crowded
    }
    var showsDetachedDot: Bool {
        !showsPrintActivity && !mergesIndicatorsIntoNotch && detachedActivity != nil &&
        !(showingAirPodsNotice && airPods != nil) && !expanded &&
        MenuSpacePolicy.canShowDetachedDot(onRight: dotOnRight, rightFree: rightMenuFree)
    }
    var dotCenterX: CGFloat {
        let distance = notchWidth / 2 + 8 + 11
        return dotOnRight ? distance : -distance
    }
    var accentNSColor: NSColor {
        switch accentMode {
        case .preset: return theme.nsColor
        case .custom: return customAccent
        case .artwork: return artworkAccent ?? theme.nsColor
        }
    }
    var accent: Color { Color(nsColor: accentNSColor) }
}

final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class OverlayHost: NSHostingView<NotchView> {
    var state: NotchState?
    var checkingMenuSpace = false
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard !checkingMenuSpace, let state else { return nil }
        let local = convert(point, from: superview)
        let topDistance = isFlipped ? local.y : bounds.height - local.y
        if state.showsPrintActivity, let side = state.printSide,
           side.frame(centerX: bounds.midX, rowTop: 0, notchWidth: state.notchWidth,
                      rowHeight: state.notchHeight).contains(CGPoint(x: local.x, y: topDistance)) {
            return super.hitTest(point)
        }
        for dot in state.airPodsDots {
            let center = (state.notchWidth / 2 + 19) * (dot.onLeft ? -1 : 1)
            let dx = local.x - bounds.midX - center
            let dy = topDistance - state.notchHeight / 2
            if dx * dx + dy * dy <= pow(state.indicatorDiameter / 2, 2) { return super.hitTest(point) }
        }
        if state.showsDetachedDot {
            let dx = local.x - bounds.midX - state.dotCenterX
            let dy = topDistance - state.notchHeight / 2
            if dx * dx + dy * dy <= pow(state.indicatorDiameter / 2, 2) { return super.hitTest(point) }
        }
        guard state.expanded || state.hasCollapsedNotch else { return nil }
        let distanceFromCenter = abs(local.x - bounds.midX)
        if state.showsPlaybackPill {
            let hitsNotch = topDistance >= 0 && topDistance <= state.notchHeight &&
                distanceFromCenter <= state.notchWidth / 2
            let hitsPill = topDistance >= state.playbackPillTop && topDistance <= state.playbackPillTop + 150 + (state.lyricsVisible ? PlaybackLyrics.height + 8 : 0) &&
                distanceFromCenter <= state.panelWidth / 2
            guard hitsNotch || hitsPill else { return nil }
        } else {
            let height = state.notchHeight + (state.expanded ? state.panelDepth : 0)
            guard topDistance >= 0, topDistance <= height,
                  distanceFromCenter <= state.panelWidth / 2 else { return nil }
        }
        return super.hitTest(point)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSWindowDelegate {
    let state = NotchState()
    private var reminders: RemindersActivity { state.reminders }
    private var remindersTimer: Timer?
    var panel: NotchPanel!
    var status: NSStatusItem!
    var timer: Timer?
    private var printTimer: Timer?
    private var readingPrintQueue = false
    private var checkingForUpdates = false
    private var desktopLyricsWindow: DesktopPlaybackWindow?
    private let desktopPlacement = DesktopPlaybackPlacement()
    private var desktopLyricsFrame: NSRect?
    private var settingsWindow: NSWindow?
    private var settingsWindowOrigin: NSPoint?
    private var targetScreen: NSScreen?
    private var targetScreenFrame: CGRect?
    var bridge: NowPlayingMonitor?
    let airPodsMonitor = AirPodsMonitor()
    private var airPodsNotice = AirPodsConnectionNotice()
    private var airPodsNoticeExpiry: DispatchWorkItem?
    let systemStatus = SystemStatusMonitor()
    private let menuQueue = DispatchQueue(label: "notch.menu-reader")
    private var readingMenus = false
    private var menuPID: pid_t = 0
    var connectionQueue: [ConnectionEvent] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        panel = NotchPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        let host = OverlayHost(rootView: NotchView(
            state: state,
            reminders: reminders,
            resizePanel: { [weak self] in self?.refresh() },
            syncDesktopPlayback: { [weak self] in self?.syncDesktopPlayback() }
        ))
        host.state = state
        panel.contentView = host
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "rectangle.topthird.inset.filled", accessibilityDescription: "Notch")
        let menu = NSMenu()
        menu.addItem(withTitle: "Open on Hover", action: #selector(toggleHover), keyEquivalent: "")
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        menu.addItem(withTitle: "Show / Hide Notch", action: #selector(toggleVisible), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdates), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Notch", action: #selector(quit), keyEquivalent: "q")
        for item in menu.items { item.target = self }
        status.menu = menu
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(refresh), name: NSApplication.didBecomeActiveNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refresh), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in self?.refresh() }
        printTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.refreshPrintActivity() }
        printTimer?.tolerance = 0.3
        refreshPrintActivity()
        remindersTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { await self?.reminders.refresh() }
        }
        remindersTimer?.tolerance = 1
        Task { await reminders.refresh() }
        state.desktopPlaybackModeChanged = { [weak self] in self?.syncDesktopPlayback() }
        state.desktopPlaybackSizeChanged = { [weak self] in self?.resizeDesktopPlayback() }
        state.desktopSnapBehaviorChanged = { [weak self] in self?.reconcileDesktopPlayback(force: true) }
        bridge = NowPlayingMonitor { [weak self] playback in
            guard let self else { return }
            self.state.playback = playback
            self.state.timeline.update(playback)
            self.syncDesktopPlayback()
        }
        bridge?.status = { [weak self] message in
            guard let self, self.state.playbackStatus != message else { return }
            self.state.playbackStatus = message
        }
        bridge?.start()
        state.timeline.seekRequested = { [weak self] position, id, completion in
            guard let self, let bridge = self.bridge else { completion(false); return }
            bridge.seek(to: position, trackID: id, completion: completion)
        }
        state.skipTrack = { [weak self] direction in
            guard let self, let track = self.state.playback, let bridge = self.bridge, !self.state.skippingTrack, !self.state.changingPlayback else { return }
            self.state.skippingTrack = true
            self.state.skipMessage = ""
            bridge.skip(direction, trackID: track.id) { [weak self] success in
                self?.state.skippingTrack = false
                if !success { self?.state.skipMessage = "This player couldn’t change tracks" }
            }
        }
        state.togglePlayback = { [weak self] in
            guard let self, let track = self.state.playback,
                  let bridge = self.bridge, !self.state.changingPlayback, !self.state.skippingTrack else { return }
            self.state.changingPlayback = true
            self.state.skipMessage = ""
            bridge.togglePlayback(trackID: track.id) { [weak self] success in
                self?.state.changingPlayback = false
                if !success { self?.state.skipMessage = "This player couldn’t change playback" }
            }
        }
        systemStatus.update = { [weak self] snapshot, events in
            guard let self else { return }
            if self.state.battery != snapshot.battery { self.state.battery = snapshot.battery }
            if self.state.audioOutput != snapshot.audioName { self.state.audioOutput = snapshot.audioName }
            if self.state.teamsAudio != snapshot.teamsAudio { self.state.teamsAudio = snapshot.teamsAudio }
            self.airPodsMonitor.outputChanged(snapshot.audioName)
            self.connectionQueue.append(contentsOf: events)
            self.advanceConnection()
        }
        airPodsMonitor.update = { [weak self] status, message, authoritative in
            guard let self else { return }
            let connected = self.airPodsNotice.update(status, authoritative: authoritative)
            if self.state.airPods != status { self.state.airPods = status }
            if connected {
                self.airPodsNoticeExpiry?.cancel()
                self.state.showingAirPodsNotice = true
                let name = status?.name ?? ""
                let expiry = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.state.showingAirPodsNotice = false
                    // The AirPods notice already represented this output switch.
                    let routeTitle = "Audio → \(name)"
                    if self.state.connection?.title == routeTitle { self.state.connection = nil }
                    self.connectionQueue.removeAll { $0.title == routeTitle }
                }
                self.airPodsNoticeExpiry = expiry
                DispatchQueue.main.asyncAfter(deadline: .now() + 5, execute: expiry)
            } else if authoritative && status == nil {
                self.airPodsNoticeExpiry?.cancel()
                self.state.showingAirPodsNotice = false
            }
            if self.state.airPodsMessage != message { self.state.airPodsMessage = message }
        }
        state.refreshAirPods = { [weak self] in self?.airPodsMonitor.refresh() }
        airPodsMonitor.start()
        systemStatus.start()
        refresh()
        panel.orderFrontRegardless()
    }

    @objc func toggleHover() { state.hoverToOpen.toggle() }
    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleHover) { menuItem.state = state.hoverToOpen ? .on : .off }
        if menuItem.action == #selector(checkForUpdates) { return !checkingForUpdates }
        return true
    }

    @objc private func checkForUpdates() {
        guard !checkingForUpdates else { return }
        checkingForUpdates = true
        Task { @MainActor in
            defer { checkingForUpdates = false }
            let alert = NSAlert()
            var availableRelease: ReleaseUpdate?
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
            do {
                if let release = try await ReleaseUpdate.latest() {
                    guard let newer = ReleaseUpdate.isNewer(release.version, than: installed) else {
                        throw URLError(.cannotParseResponse)
                    }
                    if newer {
                        alert.messageText = "Notch \(release.version) is available"
                        alert.informativeText = "You’re running Notch \(installed)."
                        availableRelease = release
                    } else {
                        alert.messageText = "Notch is up to date"
                        alert.informativeText = "You’re running Notch \(installed)."
                    }
                } else {
                    alert.messageText = "No published Notch releases were found"
                }
            } catch {
                alert.messageText = "Couldn’t check for updates"
                alert.informativeText = error.localizedDescription
            }
            NSApp.activate(ignoringOtherApps: true)
            if let release = availableRelease {
                if let asset = release.installer {
                    alert.informativeText += " Notch will restart after installing the update."
                    alert.addButton(withTitle: "Install")
                    alert.addButton(withTitle: "Later")
                    if alert.runModal() == .alertFirstButtonReturn {
                        await installUpdate(release, asset: asset, installed: installed)
                    }
                } else {
                    alert.informativeText += " This release has no verifiable installer for in-app updates."
                    alert.addButton(withTitle: "Open Release")
                    alert.addButton(withTitle: "Later")
                    if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
                }
            } else {
                alert.addButton(withTitle: "OK")
                alert.runModal()
            }
        }
    }

    @MainActor private func installUpdate(_ release: ReleaseUpdate, asset: ReleaseUpdate.Asset, installed: String) async {
        let progress = NSAlert()
        progress.messageText = "Installing Notch \(release.version)…"
        progress.informativeText = "Downloading and verifying the update."
        let spinner = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 24, height: 24))
        spinner.style = .spinning
        spinner.startAnimation(nil)
        progress.accessoryView = spinner
        progress.layout()
        progress.buttons.forEach { $0.isHidden = true }
        progress.window.styleMask.remove(.closable)
        progress.window.center()
        progress.window.makeKeyAndOrderFront(nil)
        do {
            try await UpdateInstaller.install(release, asset: asset, installed: installed)
            progress.window.orderOut(nil)
            NSApp.terminate(nil)
        } catch {
            progress.window.orderOut(nil)
            let alert = NSAlert()
            alert.messageText = "Couldn’t install the update"
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: "Open Release")
            alert.addButton(withTitle: "OK")
            if alert.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(release.page) }
        }
    }

    private func refreshPrintActivity() {
        guard !readingPrintQueue else { return }
        readingPrintQueue = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let activity = PrintActivity.readQueue()
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.readingPrintQueue = false
                guard self.state.printActivity != activity else { return }
                self.state.printActivity = activity
                if activity == nil { self.state.printSide = nil }
                self.refresh()
            }
        }
    }

    func advanceConnection() {
        if let event = state.connection, event.expires > Date() { return }
        if connectionQueue.isEmpty { state.connection = nil; return }
        let next = connectionQueue.removeFirst()
        state.connection = ConnectionEvent(next.title, symbol: next.symbol, connected: next.connected)
    }

    private func openAccessibilitySettings() {
        refresh()
        guard !state.trusted,
              let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
    @objc private func showSettings() {
        if settingsWindow == nil {
            let content = NotchSettingsView(
                state: state,
                reminders: reminders,
                openAccessibilitySettings: { [weak self] in self?.openAccessibilitySettings() },
                copyAccessibilityDiagnostics: { [weak self] in self?.copyAccessibilityDiagnostics() },
                resetPermissions: { [weak self] in self?.resetPermissions() }
            )
            let availableHeight = NSScreen.main?.visibleFrame.height ?? 810
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: max(320, min(765, availableHeight - 35))),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            window.title = "Notch Settings"
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: content)
            if let settingsWindowOrigin {
                window.setFrameOrigin(settingsWindowOrigin)
            } else {
                window.center()
            }
            settingsWindow = window
        }
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        if let window = notification.object as? NSWindow, window === desktopLyricsWindow {
            if !desktopPlacement.isAttached { desktopLyricsFrame = window.frame }
            desktopLyricsWindow = nil
            state.desktopPlaybackMode = .off
            bridge?.setDesktopArtworkEnabled(false)
            state.updatePlaybackPolling()
            return
        }
        guard let window = notification.object as? NSWindow, window === settingsWindow else { return }
        settingsWindowOrigin = window.frame.origin
        settingsWindow = nil
    }

    private func resetPermissions() {
        guard !state.resettingPermissions, let bundleID = Bundle.main.bundleIdentifier else { return }

        let confirmation = NSAlert()
        confirmation.messageText = "Reset Notch’s permissions?"
        confirmation.informativeText = "macOS will forget permission choices for Notch, including Accessibility and Reminders. Your Notch preferences will stay saved."
        confirmation.addButton(withTitle: "Reset Permissions").hasDestructiveAction = true
        confirmation.addButton(withTitle: "Cancel").keyEquivalent = "\r"
        confirmation.buttons[0].keyEquivalent = ""
        guard confirmation.runModal() == .alertFirstButtonReturn else { return }

        state.resettingPermissions = true
        Task {
            defer { state.resettingPermissions = false }
            let reset = await Task.detached(priority: .utility) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
                process.arguments = ["reset", "All", bundleID]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                do {
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus == 0
                } catch {
                    return false
                }
            }.value

            let result = NSAlert()
            if reset {
                refresh()
                await reminders.refresh()
                result.messageText = "Notch’s permissions were reset"
                result.informativeText = "Quit and reopen Notch before granting access again. To request Reminders access, turn Show Reminders activity off and back on."
            } else {
                result.messageText = "Couldn’t reset Notch’s permissions"
                result.informativeText = "You can review Notch’s access in System Settings → Privacy & Security."
            }
            result.addButton(withTitle: "OK")
            result.runModal()
        }
    }

    private func copyAccessibilityDiagnostics() {
        let report = """
        Notch Accessibility diagnostics
        App: \(Bundle.main.bundleURL.path)
        Executable: \(Bundle.main.executableURL?.path ?? "Unknown")
        Bundle ID: \(Bundle.main.bundleIdentifier ?? "Unknown")
        PID: \(ProcessInfo.processInfo.processIdentifier)
        macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)
        Trust flag now: \(AXIsProcessTrusted())
        Active app: \(state.appName) (PID \(menuPID))
        \(state.menuAccessStatus)
        \(state.menuPlacementStatus)
        Menu rectangles: \(state.menus.count)
        Right dot area free: \(state.rightMenuFree)
        """
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
    }

    private func syncDesktopPlayback() {
        if state.showsDesktopPlayback != (desktopLyricsWindow != nil) {
            updateDesktopLyrics()
        }
    }

    private func updateDesktopLyrics() {
        guard state.showsDesktopPlayback else {
            if let window = desktopLyricsWindow {
                if !desktopPlacement.isAttached { desktopLyricsFrame = window.frame }
                window.orderOut(nil)
                desktopLyricsWindow = nil
                bridge?.setDesktopArtworkEnabled(false)
            }
            state.updatePlaybackPolling()
            return
        }
        guard desktopLyricsWindow == nil else { return }
        let screen = NSScreen.screens.first { screen in
            desktopLyricsFrame.map { screen.visibleFrame.intersects($0) } ?? false
        } ?? NSScreen.main
        guard let screen else { return }
        let window = DesktopPlaybackWindow(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                                           backing: .buffered, defer: false)
        window.title = "Notch Playback"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        window.hasShadow = false
        window.dragFinished = { [weak self, weak window] in
            guard let self, let window else { return }
            self.desktopPlacement.detach()
            self.desktopLyricsFrame = window.frame
            self.reconcileDesktopPlayback(force: true, allowEdgeSnap: self.state.desktopPlaybackSize < 1)
            if !self.desktopPlacement.isAttached, let screen = window.screen {
                let size = self.desktopPlaybackFrame(in: screen.visibleFrame).size
                let frame = NSRect(x: window.frame.minX, y: window.frame.maxY - size.height,
                                   width: size.width, height: size.height)
                let fitted = window.constrainFrameRect(frame, to: screen)
                window.setFrame(fitted, display: true)
                self.desktopLyricsFrame = fitted
            }
        }
        window.contentView = DesktopLyricsHost(rootView: DesktopLyricsView(state: state))
        desktopLyricsWindow = window
        let target = desktopLyricsFrame ?? desktopPlaybackFrame(in: screen.visibleFrame)
        window.setFrame(window.constrainFrameRect(target, to: screen), display: false)
        bridge?.setDesktopArtworkEnabled(true)
        state.updatePlaybackPolling()
        window.orderFrontRegardless()
        reconcileDesktopPlayback(force: true)
    }

    private func reconcileDesktopPlayback(force: Bool = false, allowEdgeSnap: Bool = false) {
        guard let window = desktopLyricsWindow, !window.isDragging, let screen = window.screen else { return }
        let preferred = desktopPlaybackFrame(in: screen.visibleFrame)
        let wasAttached = desktopPlacement.isAttached
        let frame = desktopPlacement.frame(for: window.frame, preferredSize: preferred.size, screen: screen,
                                           behavior: state.desktopSnapBehavior,
                                           force: force, allowEdgeSnap: allowEdgeSnap)
        if let frame {
            if frame != window.frame { window.setFrame(frame, display: true) }
        } else if wasAttached {
            window.setFrame(window.constrainFrameRect(desktopLyricsFrame ?? preferred, to: screen), display: true)
        }
        let stacked = desktopPlacement.isSideAttached
        if state.desktopPlaybackStacked != stacked { state.desktopPlaybackStacked = stacked }
    }

    private func resizeDesktopPlayback() {
        guard let window = desktopLyricsWindow, !window.isDragging,
              let screen = window.screen ?? NSScreen.main else { return }
        if state.desktopPlaybackSize == 1 { desktopPlacement.detach() }
        if !desktopPlacement.isAttached {
            window.setFrame(desktopPlaybackFrame(in: screen.visibleFrame), display: true)
            desktopLyricsFrame = window.frame
        }
        reconcileDesktopPlayback(force: true)
    }

    private func desktopPlaybackFrame(in area: NSRect) -> NSRect {
        let maxWidth = area.width - 16
        let maxHeight = area.height - 16
        let compactWidth = min(680, maxWidth)
        let compactHeight = min(330, maxHeight)
        let fraction = state.desktopPlaybackSize
        let width = compactWidth + (maxWidth - compactWidth) * fraction
        let height = compactHeight + (maxHeight - compactHeight) * fraction
        return NSRect(x: area.midX - width / 2, y: area.midY - height / 2, width: width, height: height)
    }

    @objc func toggleVisible() {
        state.notchIsVisible = !panel.isVisible
        if state.notchIsVisible { panel.orderFrontRegardless() } else { panel.orderOut(nil) }
        syncDesktopPlayback()
        state.updatePlaybackPolling()
    }
    func applicationWillTerminate(_ notification: Notification) { timer?.invalidate(); printTimer?.invalidate(); remindersTimer?.invalidate(); bridge?.stop(); state.timeline.stop(); state.volume.stop(); systemStatus.stop(); airPodsMonitor.stop(); airPodsNoticeExpiry?.cancel() }
    @objc func quit() { NSApp.terminate(nil) }

    func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result
    }

    private struct MenuReadResult {
        var entries: [MenuEntry] = []
        var error: AXError
        var geometryReadable = false
    }

    private func readMenus(pid: pid_t) -> MenuReadResult {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.5)
        var rawBar: CFTypeRef?
        let barError = AXUIElementCopyAttributeValue(element, kAXMenuBarAttribute as CFString, &rawBar)
        guard barError == .success else { return MenuReadResult(error: barError) }
        if let rawBar, CFGetTypeID(rawBar) == AXUIElementGetTypeID() {
            let bar = unsafeBitCast(rawBar, to: AXUIElement.self)
            AXUIElementSetMessagingTimeout(bar, 0.5)
            var rawChildren: CFTypeRef?
            let childError = AXUIElementCopyAttributeValue(bar, kAXChildrenAttribute as CFString, &rawChildren)
            guard childError == .success else { return MenuReadResult(error: childError) }
            let children = rawChildren as? [AXUIElement] ?? []
            var extras: [AXUIElement] = []
            if let rawExtras = attribute(element, kAXExtrasMenuBarAttribute), CFGetTypeID(rawExtras) == AXUIElementGetTypeID() {
                extras = attribute(unsafeBitCast(rawExtras, to: AXUIElement.self), kAXChildrenAttribute) as? [AXUIElement] ?? []
            }
            var entries: [MenuEntry] = []
            for child in children + extras.filter({ extra in !children.contains { CFEqual($0, extra) } }) {
                AXUIElementSetMessagingTimeout(child, 0.2)
                // Some menu items (including symbols) have no title but still occupy space.
                let title = attribute(child, kAXTitleAttribute) as? String ?? ""
                var point = CGPoint.zero
                var size = CGSize.zero
                if let raw = attribute(child, kAXPositionAttribute), CFGetTypeID(raw) == AXValueGetTypeID() { AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgPoint, &point) }
                if let raw = attribute(child, kAXSizeAttribute), CFGetTypeID(raw) == AXValueGetTypeID() { AXValueGetValue(unsafeBitCast(raw, to: AXValue.self), .cgSize, &size) }
                let extra = extras.contains { CFEqual($0, child) } || attribute(child, kAXSubroleAttribute) as? String == "AXMenuExtra"
                entries.append(MenuEntry(title: title, frame: CGRect(origin: point, size: size), isExtra: extra))
            }
            return MenuReadResult(entries: entries, error: .success,
                                  geometryReadable: MenuSpacePolicy.hasReadableGeometry(entries))
        }
        return MenuReadResult(error: .noValue)
    }

    // AX hit testing can synchronously call our own OverlayHost.hitTest.
    // Run it on the main actor so AppKit cannot reenter views on the worker.
    @MainActor
    private func menuSpaceIsFree(_ rect: CGRect, menus: [MenuEntry], allowsUnverifiedSpace: Bool = false) -> Bool {
        menuSpaceAvailability(rect, menus: menus, allowsUnverifiedSpace: allowsUnverifiedSpace) == true
    }

    @MainActor
    private func menuSpaceAvailability(_ rect: CGRect, menus: [MenuEntry], allowsUnverifiedSpace: Bool = false) -> Bool? {
        dispatchPrecondition(condition: .onQueue(.main))
        // Check menu rectangles first because AX can return our own overlay.
        guard !MenuSpacePolicy.dotOverlapsMenu(menus, dot: rect) else { return false }
        if let statusFrame = status.button?.window?.frame, let primary = NSScreen.screens.first {
            let statusRect = CGRect(x: statusFrame.minX, y: primary.frame.maxY - statusFrame.maxY,
                                    width: statusFrame.width, height: statusFrame.height)
            if rect.intersects(statusRect) { return false }
        }
        let host = panel.contentView as? OverlayHost
        host?.checkingMenuSpace = true
        defer { host?.checkingMenuSpace = false }
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.1)
        let steps = max(2, Int(ceil(rect.width / 8)))
        for step in 0...steps {
            let x = rect.minX + rect.width * CGFloat(step) / CGFloat(steps)
            var hit: AXUIElement?
            guard AXUIElementCopyElementAtPosition(system, Float(x), Float(rect.midY), &hit) == .success,
                  var current = hit else {
                if allowsUnverifiedSpace { continue }
                return nil
            }
            var pid: pid_t = 0
            AXUIElementGetPid(current, &pid)
            if pid == ProcessInfo.processInfo.processIdentifier { continue }
            for _ in 0..<5 {
                let role = attribute(current, kAXRoleAttribute) as? String ?? ""
                if [kAXMenuBarItemRole, kAXMenuItemRole, kAXButtonRole, kAXCheckBoxRole, kAXPopUpButtonRole].contains(role) { return false }
                if role == kAXMenuBarRole { break }
                guard let parent = attribute(current, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
                current = unsafeBitCast(parent, to: AXUIElement.self)
            }
        }
        return true
    }

    private func accessDescription(_ error: AXError, geometryReadable: Bool) -> String {
        let flag = state.trusted ? "ON" : "OFF"
        switch error {
        case .success:
            return geometryReadable ? "Accessibility check: \(flag) · app-menu geometry readable" : "Accessibility check: \(flag) · menu read succeeded but positions unavailable"
        case .apiDisabled: return "Accessibility check: \(flag) · Accessibility API disabled for this process (AX \(error.rawValue))"
        case .cannotComplete: return "Accessibility check: \(flag) · app did not answer the menu read (AX \(error.rawValue))"
        case .attributeUnsupported, .noValue: return "Accessibility check: \(flag) · this app did not expose menus (AX \(error.rawValue))"
        default: return "Accessibility check: \(flag) · menu read failed (AX \(error.rawValue))"
        }
    }

    @objc func refresh() {
        reconcileDesktopPlayback()
        advanceConnection()
        let trusted = AXIsProcessTrusted()
        if state.trusted != trusted { state.trusted = trusted }
        let screens = NSScreen.screens
        let openScreen = state.expanded ? screens.first { $0.frame == targetScreenFrame } : nil
        guard let screen = openScreen ?? screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) })
                ?? screens.first else { return }
        let hasPhysicalNotch = screen.safeAreaInsets.top > 0
        if targetScreenFrame != screen.frame {
            targetScreenFrame = screen.frame
            state.menus = []
            state.menuReadSucceeded = false
            state.rightMenuFree = false
            state.rightMenuOccupied = false
            state.printSide = nil
            state.rendersNotch = !hasPhysicalNotch
        }
        targetScreen = screen
        if state.hasPhysicalNotch != hasPhysicalNotch { state.hasPhysicalNotch = hasPhysicalNotch }
        if hasPhysicalNotch && state.rendersNotch { state.rendersNotch = false }
        let left = screen.auxiliaryTopLeftArea
        let right = screen.auxiliaryTopRightArea
        let notchGap = left.flatMap { leftArea in right.map { (leftArea.maxX, $0.minX) } }
        let physicalWidth = notchGap.map { $0.1 - $0.0 } ?? (state.hasPhysicalNotch ? 190 : 120)
        let notchWidth = physicalWidth > 0 ? physicalWidth : 190
        if state.notchWidth != notchWidth { state.notchWidth = notchWidth }
        let notchHeight = MenuSpacePolicy.indicatorRowHeight(
            safeAreaTop: screen.safeAreaInsets.top,
            visibleTopInset: screen.frame.maxY - screen.visibleFrame.maxY,
            fallback: NSStatusBar.system.thickness)
        if state.notchHeight != notchHeight { state.notchHeight = notchHeight }
        let diameter = MenuSpacePolicy.indicatorDiameter(rowHeight: notchHeight, hasNotch: hasPhysicalNotch)
        if state.indicatorDiameter != diameter { state.indicatorDiameter = diameter }

        if let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            let appName = app.localizedName ?? "Active app"
            if state.appName != appName { state.appName = appName }
            if state.frontmostBundleIdentifier != app.bundleIdentifier { state.frontmostBundleIdentifier = app.bundleIdentifier }
            if menuPID != app.processIdentifier {
                menuPID = app.processIdentifier
                state.menus = []
                state.menuReadSucceeded = false
                state.rightMenuFree = false
                state.rightMenuOccupied = false
                state.printSide = nil
                state.menuAccessStatus = "Accessibility check: \(state.trusted ? "ON" : "OFF") · reading \(state.appName) menus…"
            }
            // A non-prompting AX read verifies actual access even if the trust
            // check is stale. macOS still enforces the permission on this call.
            if !readingMenus {
                readingMenus = true
                let pid = app.processIdentifier
                let screenFrame = screen.frame
                let notchRight = notchGap?.1 ?? screenFrame.midX + state.notchWidth / 2
                let centerX = notchRight - state.notchWidth / 2
                let top = (NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY) - screen.frame.maxY
                let diameter = state.indicatorDiameter
                let rightDot = CGRect(x: notchRight + 19 - diameter / 2,
                                      y: top + (state.notchHeight - diameter) / 2,
                                      width: diameter, height: diameter)
                menuQueue.async { [weak self] in
                    guard let self else { return }
                    let result = self.readMenus(pid: pid)
                    DispatchQueue.main.async {
                        self.readingMenus = false
                        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                              self.targetScreenFrame == screenFrame else { return }
                        let trusted = AXIsProcessTrusted()
                        if self.state.trusted != trusted { self.state.trusted = trusted }
                        if self.state.menus != result.entries { self.state.menus = result.entries }
                        let readable = result.error == .success && result.geometryReadable
                        if self.state.menuReadSucceeded != readable { self.state.menuReadSucceeded = readable }
                        let rowHeight = self.state.notchHeight
                        let width = self.state.notchWidth
                        let menuEnd = MenuSpacePolicy.menuEnd(result.entries, screen: screenFrame,
                                                              primaryTop: top + screenFrame.maxY, menuHeight: rowHeight)
                        let verified = self.state.menuReadSucceeded && menuEnd != nil
                        let rightAvailable = readable ? self.menuSpaceAvailability(rightDot, menus: result.entries) : nil
                        self.state.rightMenuOccupied = rightAvailable == false
                        let rightFree = rightAvailable == true
                        if self.state.rightMenuFree != rightFree { self.state.rightMenuFree = rightFree }
                        if !self.state.hasPhysicalNotch {
                            let body = CGRect(x: centerX - width / 2, y: top, width: width, height: rowHeight)
                            // AX can expose app-menu frames only on the active display.
                            let rendersNotch = !MenuSpacePolicy.dotOverlapsMenu(result.entries, dot: body) &&
                                (!self.state.trusted ||
                                 self.menuSpaceIsFree(body, menus: result.entries, allowsUnverifiedSpace: true))
                            if self.state.rendersNotch != rendersNotch { self.state.rendersNotch = rendersNotch }
                        }
                        var printSide: PrintIndicatorSide?
                        if self.state.printActivity != nil, verified, !self.state.mergesIndicatorsIntoNotch {
                            printSide = PrintIndicatorSide.allCases.first { side in
                                let rect = side.frame(centerX: centerX, rowTop: top, notchWidth: width, rowHeight: rowHeight)
                                return rect.minX >= screenFrame.minX && rect.maxX <= screenFrame.maxX &&
                                    (side == .right || (menuEnd ?? .infinity) <= rect.minX - 4) &&
                                    self.menuSpaceIsFree(rect, menus: result.entries)
                            }
                        }
                        if self.state.printSide != printSide { self.state.printSide = printSide }
                        let accessStatus = self.accessDescription(result.error, geometryReadable: result.geometryReadable)
                        if self.state.menuAccessStatus != accessStatus { self.state.menuAccessStatus = accessStatus }
                        self.applyPlacement()
                    }
                }
            }
        }
        applyPlacement()
        let centerX = notchGap.map { ($0.0 + $0.1) / 2 } ?? screen.frame.midX

        let width: CGFloat = max(420, state.notchWidth + 100)
        let height = state.notchHeight + state.panelDepth
        let frame = NSRect(x: centerX - width / 2, y: screen.frame.maxY - height, width: width, height: height)
        if panel.frame != frame { panel.setFrame(frame, display: true) }
    }
    private func applyPlacement() {
        guard let screen = targetScreen else { return }
        let centerX = screen.auxiliaryTopLeftArea.flatMap { left in screen.auxiliaryTopRightArea.map { (left.maxX + $0.minX) / 2 } } ?? screen.frame.midX
        let notchLeft = centerX - state.notchWidth / 2
        let end = MenuSpacePolicy.menuEnd(state.menus, screen: screen.frame,
                                          primaryTop: NSScreen.screens.first?.frame.maxY ?? screen.frame.maxY,
                                          menuHeight: state.notchHeight)
        let crowded = MenuSpacePolicy.isCrowded(notchLeft: notchLeft, menuEnd: end,
                                                trusted: state.trusted || state.menuReadSucceeded, wasCrowded: state.crowded)
        if state.crowded != crowded { state.crowded = crowded }
        state.bothMenuSidesOccupied = state.menuReadSucceeded && end != nil && crowded && state.rightMenuOccupied
        syncDesktopPlayback()
        if state.compactWidth != state.notchWidth { state.compactWidth = state.notchWidth }
        let placement: String
        if state.mergesIndicatorsIntoNotch {
            placement = "Indicators hidden beside Numbers menus · click the notch to open"
        } else if state.dotOnRight && !state.rightMenuFree {
            placement = "Dot hidden · right-side menu space unavailable"
        } else if !state.trusted && !state.menuReadSucceeded {
            placement = "Right dot · app menu access has not been verified"
        } else if let end {
            let gap = Int((notchLeft - end).rounded())
            placement = state.crowded ? "Right dot · app menus leave \(gap) pt beside the notch" : "Left dot · \(gap) pt free beside the notch"
        } else {
            placement = "Right dot · menu positions unavailable on this display"
        }
        if state.menuPlacementStatus != placement { state.menuPlacementStatus = placement }
    }

}

struct NotchSettingsView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var reminders: RemindersActivity
    let openAccessibilitySettings: () -> Void
    let copyAccessibilityDiagnostics: () -> Void
    let resetPermissions: () -> Void

    var body: some View {
        ScrollView { settingsContent }
            .frame(width: 440)
    }

    private var settingsContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Accessibility").font(.title2.weight(.semibold))
            Text("Allow Notch to read menu bar positions so it can place indicators beside your app’s menus.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Label(state.trusted ? "Access granted" : "Access required",
                  systemImage: state.trusted ? "checkmark.circle.fill" : "exclamationmark.circle")
            if !state.trusted {
                Text("If Notch isn’t listed in System Settings, add Notch.app using the + button.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(state.menuAccessStatus)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Text(state.menuPlacementStatus)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                if !state.trusted {
                    Button("Open Accessibility Settings…", action: openAccessibilitySettings)
                }
                Button("Copy Accessibility Diagnostics", action: copyAccessibilityDiagnostics)
            }
            Divider()
            Toggle("Show Reminders activity", isOn: $reminders.enabled)
            Text(reminders.enabled ? reminders.message : "Show incomplete reminders due today or overdue.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            Toggle("Open an activity pill when clicking an indicator", isOn: $state.opensPlaybackPillOnDotClick)
            HStack(spacing: 16) {
                Text("Close after")
                    .fixedSize()
                    .accessibilityHidden(true)
                Slider(value: $state.playbackPillDuration, in: NotchState.playbackPillDurationRange, step: 1) {
                    Text("Close after")
                }
                .labelsHidden()
                .accessibilityValue("\(Int(state.playbackPillDuration)) seconds")
                Text("\(Int(state.playbackPillDuration)) s")
                    .monospacedDigit()
                    .frame(width: 36, alignment: .trailing)
                    .accessibilityHidden(true)
            }
            .disabled(!state.opensPlaybackPillOnDotClick)
            Toggle("Show Lyrics button in playback pill", isOn: $state.playbackLyricsEnabled)
                .disabled(state.usesDesktopForMusic)
            Toggle("Show Lyrics button in hover panel", isOn: $state.hoverLyricsEnabled)
                .disabled(state.usesDesktopForMusic)
            Picker("Lyrics playback", selection: $state.lyricsPlaybackMode) {
                ForEach(LyricsPlaybackMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("Desktop playback", selection: $state.desktopPlaybackMode) {
                ForEach(DesktopPlaybackMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            Picker("Snap behavior", selection: $state.desktopSnapBehavior) {
                ForEach(DesktopSnapBehavior.allCases) { behavior in
                    Text(behavior.title).tag(behavior)
                }
            }
            .disabled(state.desktopPlaybackMode == .off)
            VStack(alignment: .leading, spacing: 4) {
                Slider(value: $state.desktopPlaybackSize, in: 0...1) {
                    Text("Desktop player size")
                }
                .accessibilityValue(state.desktopPlaybackSize == 1 ? "Full desktop" :
                                    state.desktopPlaybackSize == 0 ? "Compact" :
                                    state.desktopPlaybackSize.formatted(.percent.precision(.fractionLength(0))))
                HStack {
                    Text("Compact")
                    Spacer()
                    Text("Full desktop")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            }
            .disabled(state.desktopPlaybackMode == .off)
            Toggle("Show Mac battery and audio dot when idle", isOn: $state.showsIdleSystemDot)
            Text("Lyrics uses LRCLIB and shares the track title, artist, and duration when displayed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 10) {
                GridRow {
                    Text("Accent color").accessibilityHidden(true)
                    Picker("Accent color", selection: $state.accentMode) {
                        ForEach(AccentMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                GridRow {
                    Text("Preset colors")
                    ThemeSwatches(selection: state.accentMode == .preset ? state.theme : nil, select: state.selectPreset)
                }
                if state.accentMode == .custom {
                    GridRow {
                        Text("Custom sRGB color").accessibilityHidden(true)
                        ColorPicker("Custom sRGB color", selection: Binding(
                            get: { Color(nsColor: state.customAccent) },
                            set: { state.setCustomAccent($0) }
                        ), supportsOpacity: false)
                        .labelsHidden()
                    }
                }
            }
            Divider()
            Button("Reset App Permissions…", action: resetPermissions)
                .disabled(state.resettingPermissions)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct NotchView: View {
    @ObservedObject var state: NotchState
    @ObservedObject var reminders: RemindersActivity
    let resizePanel: () -> Void
    let syncDesktopPlayback: () -> Void
    @Environment(\.accessibilityReduceMotion) var reduceMotion

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private struct PillTimeout: Equatable {
        let duration: Double
        let lyricsVisible: Bool
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    Color.clear.frame(width: state.notchWidth, height: state.notchHeight)
                        .background {
                            if state.showsPlaybackPill && state.rendersNotch {
                                UnevenNotch().fill(.black)
                            }
                        }
                        .contentShape(Rectangle()).onTapGesture(perform: toggleMusic)
                }
                if state.expanded && state.showsPlaybackPill {
                    activityPill
                        .frame(maxWidth: .infinity)
                        .background { playbackPillBackground }
                        .padding(.top, state.playbackPillGap)
                        .transition(reduceMotion ? .opacity : .offset(y: -state.playbackPillGap).combined(with: .opacity))
                        .task(id: PillTimeout(duration: state.playbackPillDuration, lyricsVisible: state.lyricsVisible)) {
                            guard !state.lyricsVisible else { return }
                            do {
                                try await Task.sleep(for: .seconds(state.playbackPillDuration))
                                guard !Task.isCancelled, state.showsPlaybackPill, !state.lyricsVisible else { return }
                                closeMenu()
                            } catch {
                                // Closing the pill cancels its timeout.
                            }
                        }
                } else if state.expanded {
                    if state.teamsAudio.isActive {
                        teamsAudioLabel.padding(.horizontal, 18).padding(.vertical, 14)
                    } else if let playback = state.playback {
                        HStack(spacing: 14) {
                            artwork(playback).frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(playback.title).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                                Text(playback.artist).font(.system(size: 11)).foregroundStyle(.gray).lineLimit(1)
                                transportControls(playing: playback.playing)
                            }
                            Spacer(minLength: 4)
                            MusicSpectrum(tint: state.accentNSColor, playing: playback.playing, reduceMotion: reduceMotion)
                                .frame(width: 26, height: 20)
                                .transaction { $0.animation = nil; $0.disablesAnimations = true }
                            if state.hoverLyricsEnabled && !state.usesDesktopForMusic { lyricsButton }
                            Button(action: closeMenu) { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)) }
                                .buttonStyle(.plain).foregroundStyle(.gray).help("Close music view")
                        }
                        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 18)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(state.appName).font(.system(size: 14, weight: .semibold))
                            Text(state.playbackStatus).font(.system(size: 11)).foregroundStyle(.gray)
                        }.padding(18)
                    }
                    StackedMusicSliders(timeline: state.timeline, volume: state.volume, accent: state.accent,
                                        trackAvailable: !state.teamsAudio.isActive)
                        .padding(.horizontal, 18).padding(.bottom, 14)
                    if state.lyricsVisible, let playback = state.playback {
                        lyricsView(playback)
                            .padding(.horizontal, 18)
                            .padding(.bottom, 14)
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        if let count = reminders.dueCount, count > 0 {
                            Button(action: RemindersActivity.openApp) {
                                Label(count == 1 ? "1 reminder due" : "\(count) reminders due", systemImage: "checklist")
                            }
                            .buttonStyle(.plain)
                            .foregroundStyle(state.accent)
                            .help("Open Reminders")
                        }
                        if let activity = state.printActivity {
                            HStack {
                                Label(activity.label, systemImage: "printer.fill")
                                Spacer()
                                if let progress = activity.progress {
                                    Text(progress, format: .percent.precision(.fractionLength(0)))
                                        .monospacedDigit()
                                }
                            }.foregroundStyle(state.accent)
                        }
                        if let event = state.connection {
                            Label(event.title, systemImage: event.symbol)
                                .foregroundStyle(event.connected ? .green : .orange).lineLimit(1)
                        }
                        HStack {
                            if let battery = state.battery {
                                Label("\(battery.percent)% · \(battery.description)", systemImage: battery.symbol)
                                    .foregroundStyle(battery.charging ? .green : .white)
                            } else { Label("Battery unavailable", systemImage: "battery.0").foregroundStyle(.gray) }
                            Spacer()
                        }
                        Label(state.audioOutput, systemImage: "speaker.wave.2").foregroundStyle(.gray).lineLimit(1)
                        HStack(spacing: 8) {
                            if let pods = state.airPods {
                                Label(pods.name, systemImage: pods.symbol).lineLimit(1)
                                Spacer()
                                Text(pods.details).foregroundStyle(.gray)
                            } else {
                                Text(state.airPodsMessage).foregroundStyle(.gray)
                                Spacer()
                            }
                            Button {
                                state.refreshAirPods?()
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Refresh AirPods battery")
                            .help("Refresh AirPods battery")
                        }
                        Divider().overlay(.white.opacity(0.12))
                        HStack {
                            Toggle("Open on hover", isOn: $state.hoverToOpen).toggleStyle(ThemeSwitchStyle(color: state.accent)).controlSize(.mini)
                            Spacer()
                            Button("Close", action: closeMenu).buttonStyle(.plain).foregroundStyle(.gray)
                        }
                    }.font(.system(size: 11)).padding(.horizontal, 18).padding(.bottom, 16)
                }
            }
            .frame(width: state.panelWidth)
            // The screen's exclusion rectangle isn't a trace of the camera's curved edge.
            // Leave it transparent when collapsed, exposing the real hardware outline.
            .background {
                if !state.showsPlaybackPill {
                    let shape = UnevenNotch()
                    shape.fill(state.expanded || state.rendersNotch ? Color.black : Color.clear)
                        .overlay {
                            if state.expanded, !state.teamsAudio.isActive, !reduceTransparency,
                               let image = state.playback?.artwork {
                                blurredAlbumArtwork(image, shade: 0.76)
                                    .clipShape(shape)
                            }
                        }
                }
            }
            .tint(state.accent)
            .accentColor(state.accent)
            .foregroundStyle(.white)
            .contentShape(Rectangle())
            .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: state.compactWidth)
            .onHover(perform: handleHover)
            Spacer(minLength: 0)
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: state.panelDepth) { _, _ in resizePanel() }
        .onChange(of: state.showsDesktopPlayback) { _, _ in syncDesktopPlayback() }
        .overlay(alignment: .top) {
            if state.showsPrintActivity, let activity = state.printActivity, let side = state.printSide {
                let rect = side.frame(centerX: 0, rowTop: 0, notchWidth: state.notchWidth, rowHeight: state.notchHeight)
                Button { clickIndicator(.printQueue) } label: {
                    PrintIndicator(activity: activity, side: side, accent: state.accent)
                        .frame(width: rect.width, height: rect.height)
                        .background(.black, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(activity.label)
                .accessibilityValue(activity.progress.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Progress unavailable")
                .help(activity.label)
                .onHover(perform: handleDotHover)
                .offset(x: rect.midX, y: rect.minY)
            }
            ForEach(state.airPodsDots) { dot in
                if let pods = state.airPods {
                    Button { clickIndicator(.airPods(pods)) } label: {
                        AirPodsDotView(pods: pods, battery: dot.isBattery, accent: state.accent, diameter: state.indicatorDiameter)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dot.isBattery ? "\(pods.name) battery: \(pods.percent.map { "\($0) percent" } ?? "unavailable")" : pods.name)
                    .help("\(pods.name) · \(pods.details)")
                    .onHover(perform: handleDotHover)
                    .offset(x: (state.notchWidth / 2 + 19) * (dot.onLeft ? -1 : 1),
                            y: (state.notchHeight - state.indicatorDiameter) / 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.7)))
                }
            }
            if state.showsDetachedDot, let activity = state.detachedActivity {
                Button { clickIndicator(activity) } label: {
                    Group {
                        switch activity {
                        case .teams:
                            teamsIcon(size: 15, microphoneBadge: true)
                        case .connection(let event):
                            Image(systemName: event.symbol).font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(event.connected ? .green : .orange)
                        case .playback:
                            if let playback = state.playback {
                                artwork(playback).frame(width: 12, height: 12).clipShape(Circle())
                            }
                        case .reminders:
                            Image(systemName: "checklist").foregroundStyle(state.accent)
                        case .systemStatus:
                            Image(systemName: state.battery?.symbol ?? "speaker.wave.2")
                                .resizable()
                                .scaledToFit()
                                .frame(width: 14, height: 10)
                                .foregroundStyle(state.accent)
                        case .printQueue, .airPods:
                            EmptyView()
                        }
                    }.frame(width: 22, height: 22)
                        .background(.black, in: Circle())
                        .overlay(Circle().stroke(state.accent.opacity(0.5), lineWidth: 0.5))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(indicatorLabel(activity))
                .help(indicatorLabel(activity))
                .onHover(perform: handleDotHover)
                .scaleEffect(state.indicatorDiameter / 22)
                .offset(x: state.dotCenterX, y: (state.notchHeight - 22) / 2)
                .transition(.opacity.combined(with: .scale(scale: 0.7)))
            }
        }
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: state.showsDetachedDot)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: state.dotCenterX)
        .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85), value: state.airPodsDots)
    }

    private var playbackPillBackground: some View {
        let shape = RoundedRectangle(cornerRadius: 24)
        return shape.fill(.black)
            .overlay {
                if state.isMusicPill, !reduceTransparency, let image = state.playback?.artwork {
                    blurredAlbumArtwork(image, shade: state.lyricsVisible ? 0.64 : 0.84)
                        .clipShape(shape)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private func blurredAlbumArtwork(_ image: NSImage, shade: Double) -> some View {
        GeometryReader { geometry in
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
                .scaleEffect(1.18)
                .blur(radius: 24, opaque: true)
                .overlay(.black.opacity(shade))
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var activityPill: some View {
        if state.isMusicPill {
            playbackPill
        } else if let activity = state.pillActivity {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 10) {
                    activityDetails(activity)
                    Spacer(minLength: 8)
                    pillCloseButton
                }
                switch activity {
                case .printQueue:
                    if let progress = state.printActivity?.progress {
                        ProgressView(value: progress).tint(state.accent)
                    }
                case .reminders:
                    Button("Open Reminders", action: RemindersActivity.openApp)
                case .teams:
                    ThemedSlider(value: .constant(0), range: 0...1, color: state.accent,
                                 label: "Track position", onEditingChanged: { _ in })
                        .frame(height: 18)
                        .disabled(true)
                default:
                    EmptyView()
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func activityDetails(_ activity: NotchActivity) -> some View {
        switch activity {
        case .airPods(let initial):
            let pods = state.airPods.flatMap { $0.identity == initial.identity ? $0 : nil }
            pillSummary(initial.name, detail: pods?.details ?? state.airPodsMessage, symbol: initial.symbol)
        case .printQueue:
            let printing = state.printActivity
            let detail = printing?.progress?.formatted(.percent.precision(.fractionLength(0))) ??
                (printing == nil ? "No active jobs reported" : "Progress unavailable")
            pillSummary(printing?.label ?? "Print queue", detail: detail, symbol: "printer.fill")
        case .reminders:
            let count = reminders.dueCount ?? 0
            let detail = count == 1 ? "1 reminder due" : count == 0 ? "No reminders due" : "\(count) reminders due"
            pillSummary("Reminders", detail: detail, symbol: "checklist")
        case .teams:
            if state.teamsAudio.isActive {
                teamsAudioLabel
            } else {
                pillSummary("Microsoft Teams", detail: "Audio inactive", symbol: "person.2.fill")
            }
        case .connection(let event):
            pillSummary(event.title, detail: event.symbol == "bolt.fill" || event.symbol == "powerplug"
                        ? state.battery.map { "\($0.percent)% · \($0.description)" } : nil, symbol: event.symbol)
        case .systemStatus:
            let battery = state.battery
            pillSummary(battery.map { "Mac battery · \($0.percent)%" } ?? "Audio output",
                        detail: state.audioOutput, symbol: battery?.symbol ?? "speaker.wave.2")
        case .playback:
            EmptyView()
        }
    }

    private func pillSummary(_ title: String, detail: String?, symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(state.accent)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
        }
    }

    private var pillCloseButton: some View {
        Button(action: closeMenu) {
            Image(systemName: "xmark").frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Close activity pill")
    }

    private var playbackPill: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if let playback = state.playback {
                    artwork(playback).frame(width: 38, height: 38)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(playback.title).font(.headline).lineLimit(1)
                        Text(playback.artist).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    MusicSpectrum(tint: state.accentNSColor, playing: playback.playing, reduceMotion: reduceMotion)
                        .frame(width: 24, height: 18)
                } else {
                    Text(state.playbackStatus).font(.callout)
                    Spacer()
                }
                if state.playbackLyricsEnabled, state.playback != nil, !state.usesDesktopForMusic {
                    lyricsButton
                }
                pillCloseButton
            }
            if let playback = state.playback {
                PlaybackPillTimeline(timeline: state.timeline, accent: state.accent)
                transportControls(playing: playback.playing)
                if state.lyricsVisible {
                    lyricsView(playback)
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var lyricsButton: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                state.showsPlaybackLyrics.toggle()
            }
        } label: {
            Image(systemName: state.lyricsVisible ? "quote.bubble.fill" : "quote.bubble")
                .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .foregroundStyle(state.lyricsVisible ? state.accent : .white)
        .accessibilityLabel(state.lyricsVisible ? "Hide lyrics" : "Show lyrics")
        .help(state.lyricsVisible ? "Hide lyrics" : "Show lyrics")
    }

    private func lyricsView(_ playback: NowPlayingTrack) -> some View {
        PlaybackLyrics(track: playback, timeline: state.timeline, accent: state.accent, mode: state.lyricsPlaybackMode)
            .id(playback.id)
    }

    private func transportControls(playing: Bool) -> some View {
        PlaybackTransportControls(playing: playing, busy: state.skippingTrack || state.changingPlayback,
                                  accent: state.accent, skip: state.skipTrack, toggle: state.togglePlayback)
    }

    private func clickIndicator(_ activity: NotchActivity) {
        guard state.opensPlaybackPillOnDotClick else {
            toggleMusic()
            return
        }
        state.hoverWork?.cancel()
        state.pinned = true
        setExpanded(true, activity: activity)
    }

    private func handleDotHover(_ inside: Bool) {
        if !state.opensPlaybackPillOnDotClick { handleHover(inside) }
    }

    func closeMenu() { state.hoverWork?.cancel(); state.pinned = false; setExpanded(false) }

    func setExpanded(_ value: Bool, activity: NotchActivity? = nil) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.85)) {
            state.pillActivity = value ? activity : nil
            state.showsPlaybackPill = value && activity != nil
            if !value { state.showsPlaybackLyrics = false }
            state.expanded = value
        }
        state.updatePlaybackPolling()
    }

    func handleHover(_ inside: Bool) {
        state.hoverWork?.cancel()
        guard state.hoverToOpen, !state.showsPlaybackPill else { return }
        let work = DispatchWorkItem {
            if inside { setExpanded(true) }
            else if !state.pinned { setExpanded(false) }
        }
        state.hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + (inside ? 0.3 : 0.45), execute: work)
    }

    func toggleMusic() {
        state.hoverWork?.cancel()
        if state.expanded && !state.pinned { state.pinned = true }
        else { state.pinned = !state.expanded; setExpanded(!state.expanded) }
    }

    private var teamsAudioLabel: some View {
        HStack(spacing: 10) {
            teamsIcon(size: 28, microphoneBadge: false)
            VStack(alignment: .leading, spacing: 3) {
                Text("Microsoft Teams").font(.headline)
                Text(state.teamsAudio.detail).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if state.teamsAudio.microphoneActive {
                Image(systemName: "mic.fill").foregroundStyle(.orange)
                    .accessibilityHidden(true)
            }
        }
    }

    private func teamsIcon(size: CGFloat, microphoneBadge: Bool) -> some View {
        Group {
            if let app = TeamsAudioActivity.bundleIdentifiers.lazy.compactMap({
                NSRunningApplication.runningApplications(withBundleIdentifier: $0).first
            }).first, let icon = app.icon {
                Image(nsImage: icon).resizable().scaledToFit()
            } else {
                Image(systemName: "person.2.fill").font(.system(size: size * 0.7))
            }
        }
        .frame(width: size, height: size)
        .overlay(alignment: .bottomTrailing) {
            if microphoneBadge && state.teamsAudio.microphoneActive {
                Image(systemName: "mic.fill")
                    .font(.system(size: 7, weight: .bold))
                    .foregroundStyle(.orange)
                    .padding(1)
                    .background(.black, in: Circle())
            }
        }
        .accessibilityHidden(true)
    }

    private func indicatorLabel(_ activity: NotchActivity) -> String {
        switch activity {
        case .teams: return "Microsoft Teams · " + state.teamsAudio.detail
        case .connection(let event): return event.title
        case .playback: return "Show now playing"
        case .reminders: return "Show reminders due"
        case .systemStatus: return "Show Mac battery and audio output"
        case .printQueue: return "Show print queue"
        case .airPods(let pods): return pods.name
        }
    }

    func artwork(_ playback: NowPlayingTrack) -> some View {
        Group {
            if let image = playback.artwork {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note").frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.white.opacity(0.12))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .accessibilityLabel("Album artwork for \(playback.title)")
    }
}

struct AirPodsDotView: View {
    let pods: AirPodsStatus
    let battery: Bool
    let accent: Color
    let diameter: CGFloat
    var body: some View {
        ZStack {
            Circle().fill(.black)
            if battery {
                Circle().stroke(accent.opacity(0.2), lineWidth: 2).padding(2)
                if let percent = pods.percent {
                    Circle().trim(from: 0, to: CGFloat(percent) / 100)
                        .stroke(accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                        .rotationEffect(.degrees(-90)).padding(2)
                    Text("\(percent)")
                        .font(.system(size: max(1, min(10, (diameter * 0.46).rounded(.down))), weight: .bold))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 2)
                } else {
                    Text("–").font(.system(size: 10)).foregroundStyle(.gray)
                }
            } else {
                Image(systemName: pods.symbol).font(.system(size: diameter * 12 / 22, weight: .semibold)).foregroundStyle(.white)
            }
        }.frame(width: diameter, height: diameter).contentShape(Circle())
    }
}

private struct PrintIndicator: View {
    let activity: PrintActivity
    let side: PrintIndicatorSide
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: activity.progress != nil || reduceMotion)) { context in
            let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.5) / 1.5
            let vertical = side == .right
            HStack(spacing: 4) {
                Image(systemName: "printer.fill").font(.system(size: 8))
                GeometryReader { geometry in
                    let length = vertical ? geometry.size.height : geometry.size.width
                    let fill = activity.progress ?? 0.3
                    let offset = activity.progress == nil && !reduceMotion ? phase * length * (1 - fill) : 0
                    Capsule().fill(accent.opacity(0.25))
                        .overlay(alignment: vertical ? .bottom : .leading) {
                            Capsule().fill(accent)
                                .frame(width: vertical ? nil : length * fill, height: vertical ? length * fill : nil)
                                .offset(x: vertical ? 0 : offset, y: vertical ? -offset : 0)
                        }
                }.frame(width: vertical ? 3 : 27, height: vertical ? 10 : 3)
            }
            .foregroundStyle(.white)
        }
    }
}

struct UnevenNotch: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let radius = min(18, rect.height / 2)
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.maxX, y: 0))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: 0, y: rect.maxY - radius), control: CGPoint(x: 0, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
