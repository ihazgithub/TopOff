import AppKit
import SwiftUI

@main
struct TopOffApp: App {
    @StateObject private var viewModel = MenuBarViewModel()
    @StateObject private var appUpdater = AppUpdater.shared
    @Environment(\.openWindow) private var openWindow

    var body: some Scene {
        MenuBarExtra {
            // Active status line
            if let progress = viewModel.updateProgress {
                Menu(progress.title) {
                    ForEach(progress.items) { item in
                        Text(progressLabel(for: item))
                            .font(.system(.body, design: .monospaced))
                    }
                }
                .help("Shows which Homebrew items are queued and which one is updating now.")

                if let status = viewModel.statusMessage, status != progress.title {
                    Text(status)
                        .foregroundStyle(.secondary)
                }
                Divider()
            } else if let status = viewModel.statusMessage {
                Text(status)
                    .foregroundStyle(.secondary)
                Divider()
            }

            // Last failure, kept until the next run so it's seen even with
            // notifications off
            if let failure = viewModel.lastFailure, !viewModel.isRunning {
                Menu {
                    Text(failure.suggestion)
                    Divider()
                    Button("Copy Error Details") {
                        viewModel.copyFailureDetails()
                    }
                    Button("Dismiss") {
                        viewModel.dismissFailure()
                    }
                } label: {
                    Label(failure.title, systemImage: "exclamationmark.triangle")
                }
                Divider()
            }

            // Outdated packages with version details
            if !viewModel.visibleOutdatedPackages.isEmpty {
                // Ready packages first; those still in the release cooldown follow
                let visible = viewModel.readyOutdatedPackages + viewModel.cooldownOutdatedPackages
                let displayPackages = Array(visible.prefix(5))
                let overflow = visible.count - displayPackages.count

                ForEach(displayPackages) { package in
                    if let daysLeft = viewModel.cooldownDaysRemaining(for: package) {
                        Menu("\(package.name) (in \(ReleaseCooldown.dayCount(daysLeft)))") {
                            // A disabled line: when the release cooldown ends
                            Text("Available in \(ReleaseCooldown.dayCount(daysLeft))")
                            Divider()
                            Button("Update Now") {
                                viewModel.upgradePackage(package)
                            }
                            .help("Installs the new version now instead of waiting out the release cooldown, for an urgent fix.")
                            Button("Skip") {
                                viewModel.skipPackage(package)
                            }
                        }
                    } else {
                        Menu(package.name) {
                            Button("Update") {
                                viewModel.upgradePackage(package)
                            }
                            Button("Skip") {
                                viewModel.skipPackage(package)
                            }
                        }
                    }
                }

                if overflow > 0 {
                    Button("Show All \(visible.count) Packages…") {
                        openWindow(id: "outdated")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    .help("Opens a window listing every outdated package.")
                }

                Divider()
            }

            // Primary actions
            if !viewModel.greedyModeEnabled {
                Button("Update All") {
                    viewModel.updateAll(greedy: false)
                }
                .disabled(viewModel.isRunning)
            }

            Button("Update All (Greedy)") {
                viewModel.updateAll(greedy: true)
            }
            .disabled(viewModel.isRunning)

            Button("Check for Updates") {
                Task {
                    await viewModel.checkForUpdates()
                }
            }
            .disabled(viewModel.isRunning)

            Divider()

            // Up-to-date confirmation
            if viewModel.showsUpToDateConfirmation {
                Label("All packages up to date", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.secondary)
                Divider()
            }

            // Last Update Results
            if let result = viewModel.lastUpdateResult {
                if result.isEmpty {
                    Text("Last Update: No changes")
                        .foregroundStyle(.secondary)
                } else {
                    let displayPackages = Array(result.packages.prefix(5))
                    let overflowPackages = Array(result.packages.dropFirst(5))

                    Text("Last Update (\(result.count) package\(result.count == 1 ? "" : "s")):")
                        .foregroundStyle(.secondary)
                    ForEach(displayPackages) { package in
                        lastUpdateLabel(for: package)
                    }

                    if !overflowPackages.isEmpty {
                        Menu("\(overflowPackages.count) More") {
                            ForEach(overflowPackages) { package in
                                lastUpdateLabel(for: package)
                            }
                        }
                    }
                }

                if let cleanup = viewModel.lastCleanupResult, !cleanup.freedSpace.isEmpty {
                    Text("Cleanup: Freed \(cleanup.freedSpace)")
                        .foregroundStyle(.secondary)
                        .padding(.leading, 12)
                }

                Divider()
            }

            // Options submenu
            Menu("Options") {
                Toggle("Launch at Login", isOn: $viewModel.launchAtLogin)
                Toggle("Auto Cleanup", isOn: $viewModel.autoCleanupEnabled)
                    .help("Runs cleanup after successful updates. Cleanup style can be changed under Cleanup.")

                Menu("Cleanup") {
                    Button("Run Standard Cleanup") {
                        viewModel.runCleanup()
                    }
                    .disabled(viewModel.isRunning)
                    .help("Runs brew cleanup now.")

                    Button("Deep Cache Prune…") {
                        viewModel.runDeepCachePrune()
                    }
                    .disabled(viewModel.isRunning)
                    .help("Asks before running brew cleanup --prune=all.")

                    Divider()

                    Menu("Auto Cleanup Style") {
                        Button("\(viewModel.autoCleanupStyle == .standard ? "✓ " : "")Standard Cleanup") {
                            viewModel.setAutoCleanupStyle(.standard)
                        }
                        .help("Auto Cleanup runs brew cleanup after successful updates.")

                        Button("\(viewModel.autoCleanupStyle == .deepPruneAll ? "✓ " : "")Deep Cache Prune") {
                            viewModel.setAutoCleanupStyle(.deepPruneAll)
                        }
                        .help("Auto Cleanup runs brew cleanup --prune=all after successful updates.")
                    }
                }

                Divider()

                Toggle("Greedy Mode", isOn: $viewModel.greedyModeEnabled)
                    .help("Includes apps with built-in auto-update in both checks and upgrades, such as Chrome, Slack, and VS Code.")

                Toggle("Notifications", isOn: $viewModel.notificationsEnabled)
                    .help("Shows a notification banner when an update finishes.")

                Divider()

                Toggle("Remember Skipped Packages", isOn: $viewModel.rememberSkippedPackages)
                    .help("When on, Skip persists across checks and app restarts.")

                if viewModel.rememberSkippedPackages || !viewModel.rememberedSkipList.isEmpty {
                    Button("Manage Skipped Packages…") {
                        openWindow(id: "skipped")
                        NSApp.activate(ignoringOtherApps: true)
                    }
                }

                Divider()

                Picker("Check Interval", selection: $viewModel.checkInterval) {
                    Text("Every Hour").tag(3600.0 as TimeInterval)
                    Text("Every 4 Hours").tag(14400.0 as TimeInterval)
                    Text("Every 12 Hours").tag(43200.0 as TimeInterval)
                    Text("Every 24 Hours").tag(86400.0 as TimeInterval)
                    Text("Manual Only").tag(0.0 as TimeInterval)
                }

                Picker("Release Cooldown", selection: $viewModel.releaseCooldownDays) {
                    ForEach(ReleaseCooldown.dayChoices, id: \.self) { days in
                        Text(days == 0 ? "Off" : "\(days) Days").tag(days)
                    }
                }
                .help("Waits this many days after TopOff first sees a new version before offering it, so a bad or compromised release has time to be caught and pulled.")

                if viewModel.releaseCooldownDays > 0 {
                    Picker("Applies To", selection: $viewModel.releaseCooldownScope) {
                        Text("Casks Only").tag(ReleaseCooldown.Scope.casksOnly)
                        Text("All Packages").tag(ReleaseCooldown.Scope.allPackages)
                    }
                    .help("Casks download the vendor's own app, which Homebrew's review can't vouch for. Formulae are reviewed and built by Homebrew, and waiting would also hold back urgent fixes.")
                }

                Divider()

                Button("View Update History") {
                    openWindow(id: "history")
                    NSApp.activate(ignoringOtherApps: true)
                }

                // Advanced, so it sits at the end with the history rather
                // than among everyday settings.
                Toggle("Keep a Run Log", isOn: $viewModel.runLogEnabled)
                    .help("Writes every Homebrew command TopOff runs, with its output, to ~/Library/Logs/TopOff: one file a day, kept for \(BrewLog.keepDays) days. Useful when an update fails.")

                if viewModel.runLogEnabled {
                    Button("Show Run Log in Finder") {
                        try? BrewLog.makeFolder(BrewLog.folder)
                        NSWorkspace.shared.open(BrewLog.folder)
                    }
                }
            }

            Divider()

            Button("About TopOff") {
                openWindow(id: "about")
                NSApp.activate(ignoringOtherApps: true)
            }

            Button("Check for App Updates…") {
                appUpdater.checkForUpdates()
            }
            .disabled(!appUpdater.canCheckForUpdates)

            Button("Quit TopOff") {
                NSApplication.shared.terminate(nil)
            }
        } label: {
            if viewModel.iconState == .checking || viewModel.iconState == .updating {
                SpinningArrowsLabel()
            } else if viewModel.iconState.isCustomImage {
                Image(viewModel.iconState.imageName)
            } else {
                Image(systemName: viewModel.iconState.imageName)
            }
        }

        Window("About TopOff", id: "about") {
            AboutView()
                .environmentObject(viewModel)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Update History", id: "history") {
            HistoryView()
                .environmentObject(viewModel)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Outdated Packages", id: "outdated") {
            OutdatedPackagesView()
                .environmentObject(viewModel)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        Window("Skipped Packages", id: "skipped") {
            SkippedPackagesView()
                .environmentObject(viewModel)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }

    private func lastUpdateLabel(for package: UpgradedPackage) -> Text {
        // Older records have "?" placeholders; show just the name for those.
        guard package.hasKnownNewVersion else {
            return Text(package.name).fontWeight(.medium)
        }
        return Text(package.name).fontWeight(.medium)
            + Text(" \(DisplayVersion.abbreviate(package.newVersion))")
                .font(.callout)
                .foregroundStyle(.secondary)
    }

    private func progressLabel(for item: UpdateProgressItem) -> String {
        let marker: String
        switch item.state {
        case .queued:
            marker = "○"
        case .updating:
            marker = "●"
        case .repairing:
            marker = "*"
        case .attempted:
            marker = "…"
        case .finished:
            marker = "✓"
        }

        return "\(marker) \(item.name) \(DisplayVersion.abbreviate(item.currentVersion)) → \(DisplayVersion.abbreviate(item.latestVersion))"
    }
}

/// Menu-bar icon shown while a check or update is in flight.
///
/// Rotation is driven by a `CABasicAnimation` applied directly to the
/// underlying `NSStatusItem.button`'s `CALayer`. This sidesteps two
/// constraints we ran into earlier:
///
/// 1. `MenuBarExtra` labels are rendered through an AppKit bridge that
///    does NOT honor SwiftUI's animation system. `withAnimation` rotation
///    is silently no-op'd; `TimelineView` renders blank.
/// 2. Any spinner driven by `@Published` on the view model fires
///    `objectWillChange` ~10× per second, which forces the entire
///    `MenuBarExtra` menu content closure to reconcile and breaks NSMenu's
///    hover-to-open-submenu delay on the outdated package rows.
///
/// Core Animation runs the rotation on the render server — zero SwiftUI
/// state changes, zero menu invalidations — so the icon spins continuously
/// while the menu's submenu hover behavior remains intact.
private struct SpinningArrowsLabel: View {
    var body: some View {
        Image(systemName: "arrow.triangle.2.circlepath")
            .onAppear { MenuBarSpinController.shared.start() }
            .onDisappear { MenuBarSpinController.shared.stop() }
    }
}

/// Finds the `NSStatusBarButton` created by the app's single `MenuBarExtra`
/// and runs a Core Animation rotation on its layer. Safe to call
/// `start()` / `stop()` repeatedly — adding an animation with the same key
/// replaces the existing one, and removing a non-existent animation is a
/// no-op.
@MainActor
final class MenuBarSpinController {
    static let shared = MenuBarSpinController()

    private weak var cachedButton: NSStatusBarButton?

    /// Walks `NSApp.windows` for the persistent menu-bar status item
    /// button. `NSStatusBar.statusItems` is not public API on macOS, so
    /// we discover the button by type instead. `NSStatusBarButton` is a
    /// dedicated AppKit class used only for menu-bar status items, so any
    /// match is the right one.
    private func findButton() -> NSStatusBarButton? {
        if let cached = cachedButton { return cached }
        for window in NSApp.windows {
            if let button = firstStatusBarButton(in: window.contentView) {
                cachedButton = button
                return button
            }
        }
        return nil
    }

    private func firstStatusBarButton(in root: NSView?) -> NSStatusBarButton? {
        guard let root else { return nil }
        var stack: [NSView] = [root]
        while let view = stack.popLast() {
            if let button = view as? NSStatusBarButton {
                return button
            }
            stack.append(contentsOf: view.subviews)
        }
        return nil
    }

    func start() {
        // Defer to the next runloop turn. `.onAppear` fires inside
        // SwiftUI's layout pass; mutating the host button's layer in that
        // window causes `NSHostingView` to invalidate, re-push the image,
        // re-run `-[NSStatusItem _adjustLength]`, and bounce SwiftUI into
        // another layout pass — a runaway loop that makes the menu-bar
        // slot collapse to zero width and become unclickable.
        DispatchQueue.main.async { [weak self] in
            self?.applyAnimation(attemptsRemaining: 3)
        }
    }

    func stop() {
        cachedButton?.layer?.removeAnimation(forKey: "topoff.spin")
    }

    private func applyAnimation(attemptsRemaining: Int) {
        guard let button = findButton() else { return }
        button.wantsLayer = true
        guard let layer = button.layer else { return }

        let bounds = layer.bounds
        guard bounds.width > 0, bounds.height > 0 else {
            // Layer hasn't been laid out yet. Try again on the next
            // runloop turn (a few times only, then give up — better to
            // render a static icon than to spin retrying forever).
            if attemptsRemaining > 0 {
                DispatchQueue.main.async { [weak self] in
                    self?.applyAnimation(attemptsRemaining: attemptsRemaining - 1)
                }
            }
            return
        }

        // Build a keyframe animation that rotates the layer's content
        // around its visual center WITHOUT modifying `anchorPoint` or
        // `position`. The model-layer geometry stays identical to its
        // resting state, so SwiftUI's `NSHostingView` sees no change and
        // doesn't re-push the image. Each keyframe is a composite:
        //     T(+halfW, +halfH) · R(θ) · T(-halfW, -halfH)
        // which is equivalent to "rotate around (halfW, halfH)" — the
        // standard pivot-around-arbitrary-point trick for matrices.
        let halfW = bounds.width / 2.0
        let halfH = bounds.height / 2.0
        let steps = 60
        let values: [NSValue] = (0...steps).map { i in
            let theta = -Double.pi * 2.0 * Double(i) / Double(steps)
            var t = CATransform3DIdentity
            t = CATransform3DTranslate(t, halfW, halfH, 0)
            t = CATransform3DRotate(t, theta, 0, 0, 1)
            t = CATransform3DTranslate(t, -halfW, -halfH, 0)
            return NSValue(caTransform3D: t)
        }

        let spin = CAKeyframeAnimation(keyPath: "transform")
        spin.values = values
        spin.duration = 1.2
        spin.repeatCount = .infinity
        spin.calculationMode = .linear
        layer.add(spin, forKey: "topoff.spin")
    }
}
