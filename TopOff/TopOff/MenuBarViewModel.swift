import SwiftUI
import ServiceManagement
import AppKit

enum MenuBarIconState {
    case upToDate         // Full mug - no updates available
    case updatesAvailable // Half-full mug - packages need updating
    case checking         // Spinner - checking for updates
    case updating         // Spinner - running brew upgrade
    case checkmark        // Brief success indicator

    var isCustomImage: Bool {
        switch self {
        case .upToDate, .updatesAvailable:
            return true
        case .checking, .updating, .checkmark:
            return false
        }
    }

    var imageName: String {
        switch self {
        case .upToDate:
            return "MenuBarFull"
        case .updatesAvailable:
            return "MenuBarIcon"
        case .checking, .updating:
            return "arrow.triangle.2.circlepath"
        case .checkmark:
            return "checkmark.circle.fill"
        }
    }
}

/// Abstraction over the system "launch at login" registration. Injecting this
/// lets `MenuBarViewModel` be unit-tested without mutating the user's real
/// login items through `SMAppService`.
protocol LaunchAtLoginManaging {
    func setEnabled(_ enabled: Bool)
}

/// Production implementation backed by `SMAppService.mainApp`.
struct SMAppServiceLaunchAtLogin: LaunchAtLoginManaging {
    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Failed to update launch at login: \(error)")
        }
    }
}

@MainActor
final class MenuBarViewModel: ObservableObject {
    @Published var iconState: MenuBarIconState = .upToDate {
        didSet {
            if iconState == .checking || iconState == .updating {
                startIconAnimation()
            } else {
                stopIconAnimation()
            }
        }
    }
    @Published var lastUpdateResult: UpdateResult?
    @Published var lastCleanupResult: CleanupResult?
    @Published private(set) var isRunning = false
    @Published var statusMessage: String?
    /// The last check or update that failed, shown in the menu so a failure
    /// is visible with notifications off. Cleared when the next run starts.
    @Published private(set) var lastFailure: FailureReport?
    @Published private(set) var updateProgress: UpdateProgressSnapshot?
    /// Name of the package a single-package Update is working on, if any.
    @Published private(set) var packageBeingUpgraded: String?
    @Published var outdatedPackages: [OutdatedPackage] = []
    @Published var skippedPackages: Set<String> = []
    @Published var checkInterval: TimeInterval {
        didSet {
            defaults.set(checkInterval, forKey: "checkInterval")
            restartPeriodicChecks()
        }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            defaults.set(launchAtLogin, forKey: "launchAtLogin")
            updateLaunchAtLogin()
        }
    }
    @Published var autoCleanupEnabled: Bool {
        didSet {
            defaults.set(autoCleanupEnabled, forKey: "autoCleanupEnabled")
        }
    }
    @Published var autoCleanupStyle: AutoCleanupStyle {
        didSet {
            autoCleanupStyle.save(in: defaults)
        }
    }
    @Published var greedyModeEnabled: Bool {
        didSet {
            defaults.set(greedyModeEnabled, forKey: "greedyModeEnabled")
        }
    }
    @Published var rememberSkippedPackages: Bool {
        didSet {
            defaults.set(rememberSkippedPackages, forKey: "rememberSkippedPackages")
        }
    }
    @Published var notificationsEnabled: Bool {
        didSet {
            defaults.set(notificationsEnabled, forKey: "notificationsEnabled")
        }
    }
    /// Whether every brew run is written to the run log (`BrewLog`). Off by
    /// default.
    @Published var runLogEnabled: Bool {
        didSet {
            defaults.set(runLogEnabled, forKey: BrewLog.enabledUserDefaultsKey)
        }
    }
    @Published var rememberedSkipList: Set<String> {
        didSet {
            saveRememberedSkipList()
        }
    }
    /// Days a package's new version must have been pending before TopOff
    /// offers it. 0, the default, turns the release cooldown off.
    @Published var releaseCooldownDays: Int {
        didSet {
            defaults.set(releaseCooldownDays, forKey: ReleaseCooldown.daysUserDefaultsKey)
            // A new cooldown can move packages between ready and in cooldown
            if !isRunning {
                updateIconState()
            }
        }
    }
    /// Which packages the release cooldown holds back: casks only, the
    /// default, or all packages.
    @Published var releaseCooldownScope: ReleaseCooldown.Scope {
        didSet {
            releaseCooldownScope.save(in: defaults)
            if !isRunning {
                updateIconState()
            }
        }
    }
    /// When each outdated package's pending version was first seen, which
    /// the release cooldown counts from. Kept for every package, while the
    /// cooldown is off or leaves a package out too, so turning it on or
    /// widening it doesn't restart any pending version from zero.
    @Published private(set) var firstSeenVersions: [String: FirstSeenVersion] {
        didSet {
            saveFirstSeenVersions()
        }
    }

    @Published var spinnerFrame: NSImage?
    @Published var updateHistory: [UpdateResult] = [] {
        didSet {
            saveUpdateHistory()
        }
    }

    private let defaults: UserDefaults
    private let loginItemManager: LaunchAtLoginManaging
    private let now: () -> Date
    private let brewService = BrewService()
    private let notificationManager = NotificationManager.shared
    private let networkMonitor = NetworkMonitor()
    private var checkTimer: Timer?
    private var iconAnimationTimer: Timer?
    private var spinnerFrames: [NSImage] = []
    private var spinnerFrameIndex = 0
    @Published private var initialCheckSucceeded = false

    init(
        skipInitialChecks: Bool = false,
        defaults: UserDefaults = .standard,
        loginItemManager: LaunchAtLoginManaging = SMAppServiceLaunchAtLogin(),
        now: @escaping () -> Date = { Date() }
    ) {
        self.defaults = defaults
        self.loginItemManager = loginItemManager
        self.now = now
        self.launchAtLogin = defaults.bool(forKey: "launchAtLogin")
        self.checkInterval = defaults.object(forKey: "checkInterval") as? TimeInterval ?? 14400
        // Default to true for auto cleanup — UserDefaults.bool returns false if key doesn't exist
        if defaults.object(forKey: "autoCleanupEnabled") == nil {
            self.autoCleanupEnabled = true
        } else {
            self.autoCleanupEnabled = defaults.bool(forKey: "autoCleanupEnabled")
        }
        self.autoCleanupStyle = AutoCleanupStyle.stored(in: defaults)
        self.greedyModeEnabled = defaults.bool(forKey: "greedyModeEnabled")
        self.rememberSkippedPackages = defaults.bool(forKey: "rememberSkippedPackages")
        // Default to true for notifications — same nil-check pattern as autoCleanupEnabled
        if defaults.object(forKey: "notificationsEnabled") == nil {
            self.notificationsEnabled = true
        } else {
            self.notificationsEnabled = defaults.bool(forKey: "notificationsEnabled")
        }
        self.runLogEnabled = BrewLog.isEnabled(in: defaults)
        self.rememberedSkipList = Self.loadRememberedSkipList(from: defaults)
        self.releaseCooldownDays = ReleaseCooldown.storedDays(in: defaults)
        self.releaseCooldownScope = ReleaseCooldown.Scope.stored(in: defaults)
        self.firstSeenVersions = Self.loadFirstSeenVersions(from: defaults)
        spinnerFrames = Self.generateSpinnerFrames()
        loadUpdateHistory()
        defaults.removeObject(forKey: "packagesNeedingAttention")
        notificationManager.requestPermission()

        // Start network monitor to handle connectivity restoration
        startNetworkMonitoring()

        guard !skipInitialChecks else { return }

        AskpassServer.removeStaleFiles()

        // Check for updates on launch
        Task {
            let success = await checkForUpdates()
            initialCheckSucceeded = success
            startPeriodicChecks()
        }
    }

    /// Visible outdated packages (excludes both session skips and remembered skips)
    var visibleOutdatedPackages: [OutdatedPackage] {
        let allSkipped = skippedPackages.union(rememberedSkipList)
        return outdatedPackages.filter { !allSkipped.contains($0.name) }
    }

    /// Visible packages TopOff offers to update: those the release cooldown
    /// doesn't hold back (all of them while it's off, and formulae while it
    /// applies to casks only) and those whose new version has outlasted it.
    /// These are what Update All upgrades and the icon shows.
    var readyOutdatedPackages: [OutdatedPackage] {
        visibleOutdatedPackages.filter { cooldownDaysRemaining(for: $0) == nil }
    }

    /// Visible packages whose new version is still in the release cooldown.
    /// They stay listed, with Update Now for an urgent fix.
    var cooldownOutdatedPackages: [OutdatedPackage] {
        visibleOutdatedPackages.filter { cooldownDaysRemaining(for: $0) != nil }
    }

    /// Whole days until `package` is offered, or nil when it can be updated now.
    func cooldownDaysRemaining(for package: OutdatedPackage) -> Int? {
        ReleaseCooldown.daysRemaining(
            for: package,
            cooldownDays: releaseCooldownDays,
            scope: releaseCooldownScope,
            firstSeen: firstSeenVersions,
            now: now()
        )
    }

    /// True when the menu should render the subtle "All packages up to date"
    /// confirmation row — there are no outdated packages and at least one
    /// successful check has completed since launch.
    var showsUpToDateConfirmation: Bool {
        initialCheckSucceeded && visibleOutdatedPackages.isEmpty && !isRunning
    }

    func updateAll(greedy: Bool) {
        guard !isRunning else { return }

        Task {
            isRunning = true
            lastFailure = nil
            iconState = .checking
            statusMessage = "Checking for updates..."
            var packagesToUpdate: [OutdatedPackage] = []

            do {
                let shouldCheckGreedy = greedy || greedyModeEnabled
                let refreshedOutdatedPackages = try await brewService.checkOutdated(greedy: shouldCheckGreedy)
                applyOutdatedCheck(refreshedOutdatedPackages, greedy: shouldCheckGreedy)

                packagesToUpdate = updateCandidatePackages()
                guard !packagesToUpdate.isEmpty else {
                    statusMessage = "No updates to run"
                    updateIconState()
                    isRunning = false
                    return
                }

                iconState = .updating
                beginUpdateProgress(for: packagesToUpdate)
                statusMessage = updateProgress?.title ?? "Updating packages..."

                let result = try await performUpdates(
                    packagesToUpdate,
                    greedy: greedy,
                    useAdmin: false
                )
                finishUpdateProgress()
                let completedResult = try await finalizeUpdateResult(result, greedy: greedy)

                // Run cleanup if auto cleanup is enabled
                if autoCleanupEnabled {
                    lastCleanupResult = try? await runAutoCleanup()
                }

                let remainingCount = readyOutdatedPackages.count
                if remainingCount == 0 {
                    statusMessage = nil
                    await showSuccessAnimation()
                } else {
                    statusMessage = "\(remainingCount) item\(remainingCount == 1 ? "" : "s") still need updates"
                    updateIconState()
                }

                var message = completionMessage(for: completedResult, remainingCount: remainingCount)
                if let cleanup = lastCleanupResult, !cleanup.freedSpace.isEmpty {
                    message += ". Freed \(cleanup.freedSpace)"
                }
                notificationManager.showCompletionNotification(success: true, message: message)
                updateProgress = nil
            } catch {
                let errorOutput = extractErrorOutput(from: error)
                let classified = BrewError.classify(output: errorOutput)
                if case .permissionDenied = classified {
                    do {
                        statusMessage = "Retrying with admin privileges..."
                        let result = try await performUpdates(
                            packagesToUpdate,
                            greedy: greedy,
                            useAdmin: true
                        )
                        finishUpdateProgress()
                        let completedResult = try await finalizeUpdateResult(result, greedy: greedy)

                        if autoCleanupEnabled {
                            lastCleanupResult = try? await runAutoCleanup()
                        }

                        let remainingCount = readyOutdatedPackages.count
                        if remainingCount == 0 {
                            statusMessage = nil
                            await showSuccessAnimation()
                        } else {
                            statusMessage = "\(remainingCount) item\(remainingCount == 1 ? "" : "s") still need updates"
                            updateIconState()
                        }

                        var message = completionMessage(for: completedResult, remainingCount: remainingCount)
                        if let cleanup = lastCleanupResult, !cleanup.freedSpace.isEmpty {
                            message += ". Freed \(cleanup.freedSpace)"
                        }
                        notificationManager.showCompletionNotification(success: true, message: message)
                        updateProgress = nil
                    } catch {
                        statusMessage = nil
                        updateProgress = nil
                        updateIconStateAfterFailedUpdate()
                        notifyFailure(error)
                    }
                } else {
                    statusMessage = nil
                    updateProgress = nil
                    updateIconStateAfterFailedUpdate()
                    notifyFailure(error)
                }
            }

            isRunning = false
        }
    }

    func upgradePackage(_ package: OutdatedPackage) {
        guard !isRunning else { return }

        Task {
            isRunning = true
            lastFailure = nil
            packageBeingUpgraded = package.name
            iconState = .updating
            statusMessage = "Updating \(package.name)..."

            do {
                let result = try await brewService.upgradePackage(package)
                await finishPackageUpgrade(package, result: result)
            } catch {
                let errorOutput = extractErrorOutput(from: error)
                let classified = BrewError.classify(output: errorOutput)
                if case .permissionDenied = classified {
                    do {
                        statusMessage = "Retrying \(package.name) with admin privileges..."
                        let result = try await brewService.upgradePackageWithAdmin(package)
                        await finishPackageUpgrade(package, result: result)
                    } catch {
                        statusMessage = nil
                        updateIconState()
                        notifyFailure(error)
                    }
                } else {
                    statusMessage = nil
                    updateIconState()
                    notifyFailure(error)
                }
            }

            packageBeingUpgraded = nil
            isRunning = false
        }
    }

    /// What one package's finished run leaves: upgraded, or, for a cask
    /// Homebrew left for its own installer, still in the list with the reason
    /// rather than a claim that it was upgraded.
    private func finishPackageUpgrade(_ package: OutdatedPackage, result: UpdateResult) async {
        if result.packages.isEmpty, let note = Self.manualInstallerNote(result.manualInstallerCasks) {
            statusMessage = nil
            updateIconState()
            notificationManager.showCompletionNotification(success: true, title: "TopOff", body: note)
            return
        }

        // Remove from outdated list
        outdatedPackages.removeAll { $0.name == package.name }
        skippedPackages.remove(package.name)

        // Merge into last update result
        if let existing = lastUpdateResult {
            lastUpdateResult = UpdateResult(
                packages: existing.packages + result.packages,
                timestamp: Date()
            )
        } else {
            lastUpdateResult = result
        }
        addToHistory(result)

        // Run cleanup if auto cleanup is enabled
        if autoCleanupEnabled {
            lastCleanupResult = try? await runAutoCleanup()
        }

        statusMessage = nil
        updateIconState()

        let message = "\(package.name) upgraded"
        notificationManager.showCompletionNotification(success: true, message: message)
    }

    func skipPackage(_ package: OutdatedPackage) {
        if rememberSkippedPackages {
            rememberedSkipList.insert(package.name)
        } else {
            skippedPackages.insert(package.name)
        }
        updateIconState()
    }

    func runCleanup(deepPruneAll: Bool = false) {
        guard !isRunning else { return }

        Task {
            isRunning = true
            lastFailure = nil
            statusMessage = deepPruneAll ? "Deep pruning Homebrew cache..." : "Cleaning up..."

            do {
                lastCleanupResult = try await brewService.cleanup(deepPruneAll: deepPruneAll)
                statusMessage = nil

                let message: String
                if let result = lastCleanupResult, !result.freedSpace.isEmpty {
                    message = deepPruneAll ? "Deep prune freed \(result.freedSpace)" : "Freed \(result.freedSpace)"
                } else {
                    message = deepPruneAll ? "No Homebrew cache to prune" : "Nothing to clean up"
                }
                notificationManager.showCompletionNotification(success: true, message: message)
            } catch {
                statusMessage = nil
                notifyFailure(error, fallbackTitle: "Cleanup couldn't complete")
            }

            isRunning = false
        }
    }

    func runDeepCachePrune() {
        guard !isRunning, promptForDeepCachePrune() else { return }
        runCleanup(deepPruneAll: true)
    }

    func setAutoCleanupStyle(_ style: AutoCleanupStyle) {
        guard style != autoCleanupStyle else { return }
        if style == .deepPruneAll && !promptForAutomaticDeepCachePrune() {
            return
        }

        autoCleanupStyle = style
    }

    @discardableResult
    func checkForUpdates() async -> Bool {
        guard !isRunning else { return false }

        isRunning = true
        lastFailure = nil
        iconState = .checking
        statusMessage = "Checking for updates..."

        var success = false
        do {
            let refreshedOutdatedPackages = try await brewService.checkOutdated(greedy: greedyModeEnabled)
            applyOutdatedCheck(refreshedOutdatedPackages, greedy: greedyModeEnabled)
            skippedPackages = []
            updateIconState()
            success = true
        } catch {
            // Keep reflecting what we already know: a failed check (e.g.
            // offline) must not flip the icon to the "up to date" mug while
            // previously-discovered outdated packages are still pending.
            updateIconState()
            print("Failed to check for updates: \(error)")
            lastFailure = failureReport(for: error, fallbackTitle: "Couldn't check for updates")
        }

        statusMessage = nil
        isRunning = false
        return success
    }

    private func promptForDeepCachePrune() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Run Deep Cache Prune?"
        alert.informativeText = """
        This will run brew cleanup --prune=all and delete all Homebrew cached downloads.

        Installed apps and command line tools stay installed, but Homebrew may need to download files again later.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Run Deep Prune")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func promptForAutomaticDeepCachePrune() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Use Deep Cache Prune Automatically?"
        alert.informativeText = """
        Auto Cleanup will run brew cleanup --prune=all after successful updates.

        This can reclaim more disk space by deleting Homebrew cached downloads. Installed apps and command line tools stay installed, but Homebrew may need to download files again later.
        """
        alert.alertStyle = .informational
        alert.addButton(withTitle: "Use Deep Prune")
        alert.addButton(withTitle: "Keep Standard")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func extractErrorOutput(from error: Error) -> String {
        if let brewError = error as? BrewError {
            switch brewError {
            case .commandFailed(let output):
                return output
            case .permissionDenied(let output):
                return output
            case .brewNotFound:
                return ""
            case .networkUnavailable(let output):
                return output
            case .diskFull(let output):
                return output
            case .commandLineToolsRequired(let output):
                return output
            case .brewBusy(let output):
                return output
            case .caskUnavailable(_, let output):
                return output
            }
        }
        return error.localizedDescription
    }

    private func notifyFailure(_ error: Error, fallbackTitle: String = "Update couldn't complete") {
        let report = failureReport(for: error, fallbackTitle: fallbackTitle)
        lastFailure = report
        notificationManager.showCompletionNotification(success: false, title: report.title, body: report.suggestion)
    }

    private func failureReport(for error: Error, fallbackTitle: String) -> FailureReport {
        let friendly = (error as? LocalizedError)
        return FailureReport(
            title: friendly?.errorDescription ?? fallbackTitle,
            suggestion: friendly?.recoverySuggestion ?? "Try again, or run brew doctor in Terminal for diagnosis.",
            details: extractErrorOutput(from: error)
        )
    }

    /// Put the failed run's Homebrew output on the clipboard, for a bug
    /// report or a search.
    func copyFailureDetails() {
        guard let lastFailure else { return }
        let text = lastFailure.details.isEmpty ? lastFailure.title : lastFailure.details
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func dismissFailure() {
        lastFailure = nil
    }

    private func updateIconState() {
        if readyOutdatedPackages.isEmpty {
            iconState = .upToDate
        } else {
            iconState = .updatesAvailable
        }
    }

    /// After a failed Update All the icon counts every outdated package,
    /// skipped or not, as it always has, except those still in cooldown.
    private func updateIconStateAfterFailedUpdate() {
        let anyOffered = outdatedPackages.contains { cooldownDaysRemaining(for: $0) == nil }
        iconState = anyOffered ? .updatesAvailable : .upToDate
    }

    private func beginUpdateProgress(for packages: [OutdatedPackage]) {
        let items = packages.map {
            UpdateProgressItem(
                name: $0.name,
                currentVersion: $0.currentVersion,
                latestVersion: $0.latestVersion,
                state: .queued
            )
        }
        updateProgress = items.isEmpty ? nil : UpdateProgressSnapshot(items: items)
    }

    /// What Update All upgrades, in the menu and in the Outdated Packages
    /// window alike: the visible packages the release cooldown isn't holding
    /// back, each once.
    func updateCandidatePackages() -> [OutdatedPackage] {
        Self.uniquePackages(readyOutdatedPackages)
    }

    /// Takes in a fresh `brew outdated` listing, first noting when each
    /// pending version was first seen (see `ReleaseCooldown`). `greedy` says
    /// whether the listing came from `brew outdated --greedy`.
    func applyOutdatedCheck(_ packages: [OutdatedPackage], greedy: Bool) {
        firstSeenVersions = ReleaseCooldown.firstSeenVersions(
            after: packages,
            previous: firstSeenVersions,
            greedyCheck: greedy,
            now: now()
        )
        outdatedPackages = packages
    }

    private func runAutoCleanup() async throws -> CleanupResult {
        statusMessage = autoCleanupStyle.deepPruneAll ? "Deep pruning Homebrew cache..." : "Cleaning up..."
        return try await brewService.cleanup(deepPruneAll: autoCleanupStyle.deepPruneAll)
    }

    nonisolated static func uniquePackages(_ source: [OutdatedPackage]) -> [OutdatedPackage] {
        var packages: [OutdatedPackage] = []
        var names = Set<String>()

        for package in source where !names.contains(package.name) {
            packages.append(package)
            names.insert(package.name)
        }

        return packages
    }

    private func performUpdates(
        _ packages: [OutdatedPackage],
        greedy: Bool,
        useAdmin: Bool
    ) async throws -> UpdateResult {
        let regularPackages = packages.filter { !$0.hasInterruptedCaskUpgrade }
        let repairPackages = packages.filter(\.hasInterruptedCaskUpgrade)
        var completedPackages: [UpgradedPackage] = []
        var capturedNames = Set<String>()
        var manualInstallerCasks: [String] = []

        func append(_ result: UpdateResult) {
            for package in result.packages where !capturedNames.contains(package.name) {
                capturedNames.insert(package.name)
                completedPackages.append(package)
            }
            for cask in result.manualInstallerCasks where !manualInstallerCasks.contains(cask) {
                manualInstallerCasks.append(cask)
            }
        }

        let progressHandler: @Sendable (String) -> Void = { [weak self] line in
            Task { @MainActor in
                self?.handleProgressLine(line)
            }
        }

        if !regularPackages.isEmpty {
            let result: UpdateResult
            if useAdmin {
                result = try await brewService.updateAllWithAdmin(
                    greedy: greedy,
                    packages: regularPackages,
                    onProgress: progressHandler
                )
            } else {
                result = try await brewService.updateAll(
                    greedy: greedy,
                    packages: regularPackages,
                    onProgress: progressHandler
                )
            }
            append(result)
        }

        if !repairPackages.isEmpty {
            let result = try await brewService.repairInterruptedCaskUpgrades(
                repairPackages,
                useAdmin: useAdmin,
                onProgress: progressHandler
            )
            append(result)
        }

        return UpdateResult(
            packages: completedPackages,
            timestamp: Date(),
            manualInstallerCasks: manualInstallerCasks
        )
    }

    private func handleProgressLine(_ line: String) {
        if let name = BrewService.repairingPackageName(from: line) {
            markPackage(named: name, state: .repairing)
        } else if let name = BrewService.upgradingPackageName(from: line) {
            markPackage(named: name, state: .updating)
        }
    }

    private func markPackage(named name: String, state: UpdateProgressItem.State) {
        var items = updateProgress?.items ?? []
        if let currentIndex = items.firstIndex(where: { $0.state == .updating || $0.state == .repairing }) {
            items[currentIndex].state = .attempted
        }

        if let index = items.firstIndex(where: { $0.name == name }) {
            items[index].state = state
        } else {
            items.append(UpdateProgressItem(
                name: name,
                currentVersion: "?",
                latestVersion: "?",
                state: state
            ))
        }

        updateProgress = UpdateProgressSnapshot(items: items)
        statusMessage = updateProgress?.title
    }

    private func finishUpdateProgress() {
        guard var items = updateProgress?.items else { return }

        for index in items.indices where items[index].state == .updating || items[index].state == .repairing {
            items[index].state = .attempted
        }

        updateProgress = UpdateProgressSnapshot(items: items)
    }

    private func finalizeUpdateResult(_ result: UpdateResult, greedy: Bool) async throws -> UpdateResult {
        statusMessage = "Verifying updates..."
        let refreshedOutdatedPackages = try await brewService.checkOutdated(greedy: greedy || greedyModeEnabled)
        markVerifiedProgress(result: result, stillOutdated: refreshedOutdatedPackages)
        let observedResult = result.supplemented(with: updateProgress?.items ?? [])
        let completedResult = observedResult.excludingPackagesStillOutdated(refreshedOutdatedPackages)

        if !completedResult.isEmpty {
            lastUpdateResult = completedResult
            addToHistory(completedResult)
        }
        applyOutdatedCheck(refreshedOutdatedPackages, greedy: greedy || greedyModeEnabled)
        skippedPackages = []

        return completedResult
    }

    private func markVerifiedProgress(result: UpdateResult, stillOutdated: [OutdatedPackage]) {
        guard var items = updateProgress?.items else { return }

        let parsedCompletedNames = Set(result.packages.map(\.name))
        let stillOutdatedNames = Set(stillOutdated.map(\.name))

        for index in items.indices {
            if stillOutdatedNames.contains(items[index].name) {
                items[index].state = .attempted
            } else if parsedCompletedNames.contains(items[index].name) || items[index].state == .attempted {
                items[index].state = .finished
            }
        }

        updateProgress = UpdateProgressSnapshot(items: items)
    }

    private func completionMessage(for result: UpdateResult, remainingCount: Int) -> String {
        Self.completionMessage(for: result, remainingCount: remainingCount)
    }

    nonisolated static func completionMessage(for result: UpdateResult, remainingCount: Int) -> String {
        var message: String
        if result.isEmpty {
            if remainingCount > 0 {
                message = "No packages completed. \(remainingCount) item\(remainingCount == 1 ? "" : "s") still need updates."
            } else {
                message = "Everything is up to date!"
            }
        } else {
            message = "\(result.count) package\(result.count == 1 ? "" : "s") upgraded"
            if remainingCount > 0 {
                message += ". \(remainingCount) item\(remainingCount == 1 ? "" : "s") still need updates."
            }
        }
        if let note = manualInstallerNote(result.manualInstallerCasks) {
            message += (message.hasSuffix(".") || message.hasSuffix("!") ? " " : ". ") + note
        }
        return message
    }

    /// What to say of casks Homebrew left for their own installer (see
    /// `BrewService.manualInstallerCasks`): the reason, rather than a failed
    /// update, and the two ways on.
    nonisolated static func manualInstallerNote(_ casks: [String]) -> String? {
        guard let first = casks.first else { return nil }
        if casks.count == 1 {
            return "\(first) needs its installer run by hand, which Homebrew never does. "
                + "Skip it, or run brew reinstall --cask \(first) in Terminal and open the installer it names."
        }
        return "\(casks.joined(separator: ", ")) need their installers run by hand, which Homebrew never does. "
            + "Skip them, or run brew reinstall --cask NAME in Terminal for each and open the installer it names."
    }

    func startPeriodicChecks() {
        stopPeriodicChecks()

        guard checkInterval > 0 else { return }

        checkTimer = Timer.scheduledTimer(withTimeInterval: checkInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.checkForUpdates()
            }
        }
    }

    func stopPeriodicChecks() {
        checkTimer?.invalidate()
        checkTimer = nil
    }

    private func restartPeriodicChecks() {
        startPeriodicChecks()
    }

    private func startNetworkMonitoring() {
        networkMonitor.startMonitoring { [weak self] in
            guard let self else { return }
            // Only trigger check if initial check failed due to no connectivity
            if !self.initialCheckSucceeded {
                self.initialCheckSucceeded = true  // Prevent repeated triggers
                Task { @MainActor in
                    await self.checkForUpdates()
                }
            }
        }
    }

    private func showSuccessAnimation() async {
        // Checkmark for 1 second
        iconState = .checkmark
        try? await Task.sleep(nanoseconds: 1_000_000_000)

        // Full mug - everything is up to date after upgrade
        iconState = .upToDate
    }

    private func startIconAnimation() {
        // No-op. The previous timer-based approach published a new NSImage
        // onto `spinnerFrame` every 100 ms, which made `objectWillChange`
        // fire constantly and forced the menu tree to reconcile 10× per
        // second — breaking NSMenu's hover-to-open-submenu delay. The
        // visual spinning is now handled by a SwiftUI animation in the
        // `SpinningArrowsLabel` view in `TopOffApp.swift`, which keeps its
        // rotation state local and does not invalidate the menu content.
    }

    private func stopIconAnimation() {
        // No-op (see startIconAnimation).
    }

    private static func generateSpinnerFrames(frameCount: Int = 12, pointSize: CGFloat = 16) -> [NSImage] {
        guard let baseSymbol = NSImage(systemSymbolName: "arrow.triangle.2.circlepath", accessibilityDescription: nil) else {
            return []
        }

        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
        guard let configured = baseSymbol.withSymbolConfiguration(config) else { return [] }

        let size = configured.size

        return (0..<frameCount).compactMap { i in
            let angle = -CGFloat(i) * (2.0 * .pi / CGFloat(frameCount))

            let image = NSImage(size: size, flipped: false) { _ in
                guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
                ctx.translateBy(x: size.width / 2, y: size.height / 2)
                ctx.rotate(by: angle)
                ctx.translateBy(x: -size.width / 2, y: -size.height / 2)
                configured.draw(in: NSRect(origin: .zero, size: size))
                return true
            }
            image.isTemplate = true
            return image
        }
    }

    private func updateLaunchAtLogin() {
        loginItemManager.setEnabled(launchAtLogin)
    }

    // MARK: - Update History

    func addToHistory(_ result: UpdateResult) {
        guard !result.isEmpty else { return }
        updateHistory.insert(result, at: 0)
        if updateHistory.count > 20 {
            updateHistory = Array(updateHistory.prefix(20))
        }
    }

    private func saveUpdateHistory() {
        if let encoded = try? JSONEncoder().encode(updateHistory) {
            defaults.set(encoded, forKey: "updateHistory")
        }
    }

    private func loadUpdateHistory() {
        if let data = defaults.data(forKey: "updateHistory"),
           let decoded = try? JSONDecoder().decode([UpdateResult].self, from: data) {
            // Heal records written by the pre-fix parser (malformed names,
            // empty old versions, duplicate "?" rows). Assigning back through
            // the `didSet` re-persists the cleaned history, so this runs once.
            let sanitized = decoded.map { $0.sanitized() }
            updateHistory = sanitized
            lastUpdateResult = sanitized.first
        }
    }

    private func saveRememberedSkipList() {
        let sorted = rememberedSkipList.sorted()
        if let data = try? JSONEncoder().encode(sorted) {
            defaults.set(data, forKey: "rememberedSkipList")
        }
    }

    private static func loadRememberedSkipList(from defaults: UserDefaults) -> Set<String> {
        guard let data = defaults.data(forKey: "rememberedSkipList"),
              let array = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return Set(array)
    }

    private func saveFirstSeenVersions() {
        if let data = try? JSONEncoder().encode(firstSeenVersions) {
            defaults.set(data, forKey: "firstSeenVersions")
        }
    }

    private static func loadFirstSeenVersions(from defaults: UserDefaults) -> [String: FirstSeenVersion] {
        guard let data = defaults.data(forKey: "firstSeenVersions"),
              let firstSeen = try? JSONDecoder().decode([String: FirstSeenVersion].self, from: data) else {
            return [:]
        }
        return firstSeen
    }

}

/// What went wrong in the last failed check or update.
struct FailureReport: Equatable {
    let title: String
    let suggestion: String
    /// Homebrew's output from the command that failed.
    let details: String
}
