import XCTest
@testable import TopOff

@MainActor
final class BrewServiceTests: XCTestCase {

    func testBrewPathExists() {
        let service = BrewService()
        XCTAssertNotNil(service.brewPath, "Brew path should be found")
    }

    func testFindBrewPathAppleSilicon() {
        let service = BrewService()
        let path = service.findBrewPath()
        // Should find either Apple Silicon or Intel path
        XCTAssertTrue(
            path == "/opt/homebrew/bin/brew" || path == "/usr/local/bin/brew",
            "Should find valid brew path"
        )
    }

    func testPermissionErrorDetectionForSudoPromptFailures() {
        let output = "sudo: a terminal is required to read the password"
        if case .permissionDenied = BrewError.classify(output: output) {
            // pass
        } else {
            XCTFail("Should detect non-TTY sudo prompt failures as permission errors")
        }
    }

    func testParseUpgradeOutputCapturesFormulaVersionTransitions() {
        let output = """
        ==> Upgrading node 20.1.0 -> 22.0.0
        ==> Summary
        🍺  /opt/homebrew/Cellar/node/22.0.0: 2,000 files, 80MB
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.count, 1)
        XCTAssertEqual(packages.first?.name, "node")
        XCTAssertEqual(packages.first?.oldVersion, "20.1.0")
        XCTAssertEqual(packages.first?.newVersion, "22.0.0")
    }

    func testParseUpgradeOutputCapturesGreedyCaskUpgradeWithoutVersions() {
        let output = """
        ==> Upgrading google-chrome
        ==> Downloading https://dl.google.com/chrome/mac/universal/stable/GGRO/googlechrome.dmg
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.count, 1)
        XCTAssertEqual(packages.first?.name, "google-chrome")
        XCTAssertEqual(packages.first?.oldVersion, "?")
        XCTAssertEqual(packages.first?.newVersion, "?")
    }

    func testParseUpgradeOutputCapturesGreedyCaskSummaryVersions() {
        let output = """
        ==> Upgrading 2 outdated packages:
        google-chrome 136.0.0,137.0.0
        visual-studio-code 1.99.0,1.100.0
        ==> Upgrading google-chrome
        ==> Upgrading visual-studio-code
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.count, 2)
        XCTAssertEqual(packages[0].name, "google-chrome")
        XCTAssertEqual(packages[0].oldVersion, "136.0.0")
        XCTAssertEqual(packages[0].newVersion, "137.0.0")
        XCTAssertEqual(packages[1].name, "visual-studio-code")
        XCTAssertEqual(packages[1].oldVersion, "1.99.0")
        XCTAssertEqual(packages[1].newVersion, "1.100.0")
    }

    func testParseUpgradeOutputAvoidsDuplicatePackageEntries() {
        let output = """
        ==> Upgrading 1 outdated package:
        node 20.1.0 -> 22.0.0
        ==> Upgrading node 20.1.0 -> 22.0.0
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.count, 1)
        XCTAssertEqual(packages.first?.name, "node")
    }

    func testParseUpgradeOutputDropsDownloadSizes() {
        // Homebrew 7 ends each summary row with the download size.
        let output = """
        ==> Upgrading 2 outdated packages:
        ffmpeg      9.0  -> 9.1            (22.3MB)
        fluid-synth 2.6.2 -> 2.6.3          (964.9KB)
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.map(\.name), ["ffmpeg", "fluid-synth"])
        XCTAssertEqual(packages.map(\.newVersion), ["9.1", "2.6.3"])
    }

    func testParseUpgradeOutputReadsDependencyUpgrades() {
        let output = """
        ==> Upgrading 1 outdated package:
        node 26.13.1_3 -> 26.13.1_4 (21.3MB)
        ==> Upgrading node dependency: simdutf (9.4.0 -> 9.5.0)
        ==> Installing node dependency: merve (1.2.2_6)
        ==> Upgrading node
          26.13.1_3 -> 26.13.1_4
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.map(\.name), ["node", "simdutf"])
        XCTAssertEqual(packages[0].newVersion, "26.13.1_4")
        XCTAssertEqual(packages[1].oldVersion, "9.4.0")
        XCTAssertEqual(packages[1].newVersion, "9.5.0")
    }

    func testParseUpgradeOutputHandlesColumnAlignedSummary() {
        // Newer Homebrew prints the upgrade summary as a column-aligned table:
        // the name and old-version columns are padded with runs of spaces so
        // the "->" arrows line up. The old single-space split baked the old
        // version + padding into the name (leaving oldVersion empty) and then
        // emitted a duplicate "?"/"?" entry per package because the malformed
        // name defeated the dedup guard.
        let pad = { (text: String, width: Int) in
            text + String(repeating: " ", count: max(1, width - text.count))
        }
        let summary = [
            "==> Upgrading 3 outdated packages:",
            pad("pnpm", 16) + pad("11.8.0", 52) + "-> 11.9.0 (4MB)",
            pad("warp", 16) + pad("0.2026.06.10.09.27.stable_01", 52) + "-> 0.2026.06.17.09.49.stable_01",
            pad("docker-desktop", 16) + pad("4.78.0,229452", 52) + "-> 4.79.0,230596",
            "==> Fetching pnpm",
            "==> Upgrading pnpm",
            "==> Upgrading warp",
            "==> Upgrading docker-desktop"
        ].joined(separator: "\n")

        let packages = BrewService.parseUpgradeOutput(summary)

        XCTAssertEqual(packages.map(\.name), ["pnpm", "warp", "docker-desktop"])
        XCTAssertEqual(packages.count, 3)
        XCTAssertEqual(packages[0].oldVersion, "11.8.0")
        XCTAssertEqual(packages[0].newVersion, "11.9.0")
        XCTAssertEqual(packages[1].oldVersion, "0.2026.06.10.09.27.stable_01")
        XCTAssertEqual(packages[2].oldVersion, "4.78.0,229452")
        XCTAssertEqual(packages[2].newVersion, "4.79.0,230596")
        XCTAssertFalse(packages.contains { $0.name.contains(" ") }, "names must not absorb version/padding")
        XCTAssertFalse(packages.contains { $0.newVersion == "?" }, "no duplicate '?' placeholder entries")
    }

    func testParseUpgradeOutputHandlesReportedTwoFormulaColumnAlignedSummary() {
        // Regression for the reported issue: `uv` + `vim` upgraded but shown as
        // "4 packages" with ?→? duplicates. Brew padded the old-version column
        // wider than both versions, so the old single-space split malformed
        // *both* names (empty oldVersion) and the later "==> Upgrading" lines
        // spawned a ?/? duplicate for each. With whitespace-run splitting both
        // parse clean and dedupe.
        let pad = { (text: String, width: Int) in
            text + String(repeating: " ", count: max(1, width - text.count))
        }
        let summary = [
            "==> Upgrading 2 outdated packages:",
            pad("uv", 5) + pad("0.11.23", 14) + "-> 0.11.24",
            pad("vim", 5) + pad("9.2.0650", 14) + "-> 9.2.0700",
            "==> Upgrading uv",
            "==> Upgrading vim"
        ].joined(separator: "\n")

        let packages = BrewService.parseUpgradeOutput(summary)

        XCTAssertEqual(packages.map(\.name), ["uv", "vim"])
        XCTAssertEqual(packages.count, 2, "two real upgrades must not be reported as four")
        XCTAssertEqual(packages[0].oldVersion, "0.11.23")
        XCTAssertEqual(packages[0].newVersion, "0.11.24")
        XCTAssertEqual(packages[1].oldVersion, "9.2.0650")
        XCTAssertEqual(packages[1].newVersion, "9.2.0700")
        XCTAssertFalse(packages.contains { $0.newVersion == "?" }, "no '?' duplicate entries")
    }

    func testParseUpgradeOutputReadsVersionsFromLineUnderUpgradingHeader() {
        // Newer Homebrew prints "==> Upgrading <name>" first and the versions
        // on the following indented line, then a final "Upgraded" summary.
        let output = """
        ==> Upgrading fd
          10.2.0 -> 10.3.0
        ==> Pouring fd--10.3.0.arm64_sequoia.bottle.tar.gz
        ==> Upgrading 2 dependents of upgraded formulae:
        ==> Upgrading chatgpt
          1.2025.300,1761 -> 1.2025.310,1770
        ==> Upgraded 2 requested outdated packages:
        fd       10.2.0           -> 10.3.0 (1MB)
        chatgpt  1.2025.300,1761  -> 1.2025.310,1770
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.map(\.name), ["fd", "chatgpt"])
        XCTAssertEqual(packages[0].oldVersion, "10.2.0")
        XCTAssertEqual(packages[0].newVersion, "10.3.0")
        XCTAssertEqual(packages[1].oldVersion, "1.2025.300,1761")
        XCTAssertEqual(packages[1].newVersion, "1.2025.310,1770")
    }

    func testParseUpgradeOutputFillsPlaceholderFromLaterSummary() {
        let output = """
        ==> Upgrading warp
        ==> Upgraded 1 requested outdated package:
        warp 0.2026.06.10 -> 0.2026.06.17
        """

        let packages = BrewService.parseUpgradeOutput(output)

        XCTAssertEqual(packages.count, 1)
        XCTAssertEqual(packages.first?.oldVersion, "0.2026.06.10")
        XCTAssertEqual(packages.first?.newVersion, "0.2026.06.17")
    }

    func testFillingUnknownVersionsUsesOutdatedMetadata() {
        let parsed = [
            UpgradedPackage(name: "figma", oldVersion: "?", newVersion: "?"),
            UpgradedPackage(name: "fd", oldVersion: "10.2.0", newVersion: "10.3.0")
        ]
        let candidates = [
            OutdatedPackage(name: "figma", currentVersion: "125.9.1", latestVersion: "125.10.0"),
            OutdatedPackage(name: "fd", currentVersion: "1", latestVersion: "2")
        ]

        let filled = BrewService.fillingUnknownVersions(parsed, from: candidates)

        XCTAssertEqual(filled[0].oldVersion, "125.9.1")
        XCTAssertEqual(filled[0].newVersion, "125.10.0")
        XCTAssertEqual(filled[1].newVersion, "10.3.0", "known versions are left alone")
    }

    func testCasksNeedingReinstallExtractsRefusedCaskNames() {
        // Homebrew refuses to upgrade some auto_updates casks in place and
        // recommends a forced reinstall instead.
        let output = """
        ==> Upgrading lame
        Warning: The cask 'google-chrome' cannot be upgraded as-is. To fix this, run:
        brew reinstall --cask --force google-chrome
        Warning: The cask 'duckduckgo' cannot be upgraded as-is. To fix this, run:
        brew reinstall --cask --force duckduckgo
        """

        XCTAssertEqual(BrewService.casksNeedingReinstall(from: output), ["google-chrome", "duckduckgo"])
    }

    func testCasksNeedingReinstallIgnoresNormalUpgradeOutput() {
        let output = """
        ==> Upgrading 1 outdated package:
        lame 3.100 -> 3.101
        🍺  /opt/homebrew/Cellar/lame/3.101: 27 files, 3.2MB
        """

        XCTAssertTrue(BrewService.casksNeedingReinstall(from: output).isEmpty)
    }

    func testUpgradingPackageNameIgnoresSummaryLines() {
        XCTAssertNil(BrewService.upgradingPackageName(from: "==> Upgrading 3 outdated packages:"))
        XCTAssertEqual(
            BrewService.upgradingPackageName(from: "==> Upgrading pnpm 11.1.1 -> 11.1.2"),
            "pnpm"
        )
        XCTAssertEqual(
            BrewService.upgradingPackageName(from: "==> Upgrading reaper"),
            "reaper"
        )
    }

    func testUpdateResultSupplementedWithObservedProgressItems() {
        let parsed = UpdateResult(
            packages: [
                UpgradedPackage(name: "pnpm", oldVersion: "11.1.1", newVersion: "11.1.2")
            ],
            timestamp: Date()
        )
        let progressItems = [
            UpdateProgressItem(name: "pnpm", currentVersion: "11.1.1", latestVersion: "11.1.2", state: .finished),
            UpdateProgressItem(name: "reaper", currentVersion: "7.72", latestVersion: "7.73", state: .finished),
            UpdateProgressItem(name: "queued-only", currentVersion: "1.0", latestVersion: "2.0", state: .queued)
        ]

        let supplemented = parsed.supplemented(with: progressItems)

        XCTAssertEqual(supplemented.packages.map(\.name), ["pnpm", "reaper"])
        XCTAssertEqual(supplemented.packages[1].oldVersion, "7.72")
        XCTAssertEqual(supplemented.packages[1].newVersion, "7.73")
    }

    func testUpdateResultDoesNotSupplementAttemptedProgressItems() {
        let parsed = UpdateResult(packages: [], timestamp: Date())
        let progressItems = [
            UpdateProgressItem(name: "duckduckgo", currentVersion: "1.188.0,697", latestVersion: "1.189.0,703", state: .attempted),
            UpdateProgressItem(name: "google-chrome", currentVersion: "146.0.7680.80", latestVersion: "148.0.7778.168", state: .repairing)
        ]

        let supplemented = parsed.supplemented(with: progressItems)

        XCTAssertTrue(supplemented.isEmpty)
    }

    func testParseOutdatedVerboseCapturesGreedyCaskNotEqualLines() {
        let output = """
        duckduckgo (1.188.0,697.upgrading) != 1.189.0,703
        google-chrome (146.0.7680.80.upgrading) != 148.0.7778.168
        node (20.1.0) < 22.0.0
        """

        let packages = BrewService.parseOutdatedVerbose(output)

        XCTAssertEqual(packages.count, 3)
        XCTAssertEqual(packages[0].name, "duckduckgo")
        XCTAssertEqual(packages[0].currentVersion, "1.188.0,697.upgrading")
        XCTAssertEqual(packages[0].latestVersion, "1.189.0,703")
        XCTAssertEqual(packages[1].name, "google-chrome")
        XCTAssertEqual(packages[1].currentVersion, "146.0.7680.80.upgrading")
        XCTAssertEqual(packages[1].latestVersion, "148.0.7778.168")
        XCTAssertEqual(packages[2].name, "node")
        XCTAssertEqual(packages[2].currentVersion, "20.1.0")
        XCTAssertEqual(packages[2].latestVersion, "22.0.0")
    }

    func testOutdatedCheckAsksForFormulaeAndCasksSeparately() {
        XCTAssertEqual(
            BrewService.outdatedArguments(kind: .formula, greedy: false),
            ["outdated", "--verbose", "--formula"]
        )
        XCTAssertEqual(
            BrewService.outdatedArguments(kind: .formula, greedy: true),
            ["outdated", "--verbose", "--formula"]
        )
        XCTAssertEqual(
            BrewService.outdatedArguments(kind: .cask, greedy: false),
            ["outdated", "--verbose", "--cask"]
        )
        XCTAssertEqual(
            BrewService.outdatedArguments(kind: .cask, greedy: true),
            ["outdated", "--verbose", "--cask", "--greedy"]
        )
        // Both at once, as TopOff 2.2 asked, for the fallback
        XCTAssertEqual(
            BrewService.outdatedArguments(kind: nil, greedy: true),
            ["outdated", "--verbose", "--greedy"]
        )
    }

    /// Writes a shell script that stands in for brew, for `BrewService(brewPath:)`.
    private func makeFakeBrew(_ body: String) throws -> String {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("topoff-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }

        let path = directory.appendingPathComponent("brew").path
        try "#!/bin/sh\n\(body)\n".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path)
        return path
    }

    func testOutdatedCheckTellsFormulaeFromCasks() async throws {
        let brew = try makeFakeBrew("""
        case "$*" in
          "outdated --verbose --formula") echo "node (20.1.0) < 22.0.0" ;;
          "outdated --verbose --cask") echo "firefox (130.0) != 131.0" ;;
        esac
        """)

        let packages = try await BrewService(brewPath: brew).checkOutdated()

        XCTAssertEqual(packages.map(\.name), ["node", "firefox"])
        XCTAssertEqual(packages.map(\.kind), [.formula, .cask])
    }

    func testOutdatedCheckFallsBackToOneCallWhenBrewLacksTheKindFlags() async throws {
        // Homebrew before 2.4.9 rejects --formula and --cask
        let brew = try makeFakeBrew("""
        case "$*" in
          *--formula*|*--cask*) echo "Error: invalid option: $3" >&2; exit 1 ;;
          "outdated --verbose") printf 'node (20.1.0) < 22.0.0\\nfirefox (130.0) != 131.0\\n' ;;
        esac
        """)

        let packages = try await BrewService(brewPath: brew).checkOutdated()

        XCTAssertEqual(packages.map(\.name), ["node", "firefox"])
        XCTAssertEqual(packages.map(\.kind), [nil, nil], "unknown kinds, which a casks-only cooldown holds back")
    }

    func testOutdatedCheckStillFailsWhenBrewOutdatedFails() async throws {
        let brew = try makeFakeBrew("""
        case "$*" in
          outdated*) echo "Error: something broke" >&2; exit 1 ;;
        esac
        """)

        do {
            _ = try await BrewService(brewPath: brew).checkOutdated()
            XCTFail("a failing brew outdated should fail the check, as it did before")
        } catch {
            // Expected: the fallback's own failure is what's reported
        }
    }

    func testOutdatedCheckCarriesOnWhenBrewUpdateFails() async throws {
        // A failed `brew update` used to fail every check and Update All
        let brew = try makeFakeBrew("""
        case "$*" in
          update) echo "Error: Fetching /opt/homebrew/Library/Taps/someone/homebrew-tap failed!" >&2; exit 1 ;;
          "outdated --verbose --formula") echo "node (20.1.0) < 22.0.0" ;;
        esac
        """)

        let packages = try await BrewService(brewPath: brew).checkOutdated()

        XCTAssertEqual(packages.map(\.name), ["node"])
    }

    func testOutdatedCheckStillFailsWhenBrewUpdateIsOffline() async throws {
        // Offline still fails, so the check is retried when the network returns
        let brew = try makeFakeBrew("""
        case "$*" in
          update) echo "curl: (6) Could not resolve host: github.com" >&2; exit 1 ;;
          "outdated --verbose --formula") echo "node (20.1.0) < 22.0.0" ;;
        esac
        """)

        do {
            _ = try await BrewService(brewPath: brew).checkOutdated()
            XCTFail("an offline brew update should fail the check")
        } catch BrewError.networkUnavailable {
            // Expected
        }
    }

    func testParseOutdatedVerboseTagsPackagesWithTheKindAskedFor() {
        // A cask compared against a minimum version prints " < " like a
        // formula, so the kind comes from which half of the check listed
        // a package, never from its separator.
        let casks = BrewService.parseOutdatedVerbose("""
        firefox (130.0) < 131.0
        google-chrome (146.0.7680.80) != 148.0.7778.168
        """, kind: .cask)
        let formulae = BrewService.parseOutdatedVerbose("node (20.1.0) < 22.0.0", kind: .formula)

        XCTAssertEqual(casks.map(\.name), ["firefox", "google-chrome"])
        XCTAssertEqual(casks.map(\.kind), [.cask, .cask])
        XCTAssertEqual(formulae.map(\.kind), [.formula])
        XCTAssertNil(BrewService.parseOutdatedVerbose("node (20.1.0) < 22.0.0").first?.kind)
    }

    func testOutdatedPackageSavedBeforeKindsDecodesWithUnknownKind() throws {
        let saved = Data(#"{"name":"node","currentVersion":"20.1.0","latestVersion":"22.0.0"}"#.utf8)

        let package = try JSONDecoder().decode(OutdatedPackage.self, from: saved)

        XCTAssertEqual(package.name, "node")
        XCTAssertNil(package.kind)
    }

    func testOutdatedPackageMarksInterruptedCaskUpgradeAsRepairable() {
        let package = OutdatedPackage(
            name: "duckduckgo",
            currentVersion: "1.188.0,697.upgrading",
            latestVersion: "1.189.0,703"
        )
        let normalPackage = OutdatedPackage(
            name: "pnpm",
            currentVersion: "11.1.1",
            latestVersion: "11.1.2"
        )

        XCTAssertTrue(package.hasInterruptedCaskUpgrade)
        XCTAssertFalse(normalPackage.hasInterruptedCaskUpgrade)
    }

    func testRepairingPackageNameCapturesRepairProgressLines() {
        XCTAssertEqual(
            BrewService.repairingPackageName(from: "==> Repairing google-chrome"),
            "google-chrome"
        )
        XCTAssertNil(BrewService.repairingPackageName(from: "==> Installing Cask google-chrome"))
    }

    func testStaleCaskUpgradeBackupPathsFindsVersionAndMetadataBackups() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("topoff-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let caskroom = root.appendingPathComponent("Caskroom/google-chrome")
        try FileManager.default.createDirectory(
            at: caskroom.appendingPathComponent("146.0.7680.80.upgrading"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: caskroom.appendingPathComponent("146.0.7680.80"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: caskroom.appendingPathComponent(".metadata/146.0.7680.80.upgrading"),
            withIntermediateDirectories: true
        )

        let paths = try BrewService.staleCaskUpgradeBackupPaths(
            packageName: "google-chrome",
            homebrewPrefix: root.path
        ).map(\.lastPathComponent).sorted()

        XCTAssertEqual(paths, ["146.0.7680.80.upgrading", "146.0.7680.80.upgrading"])
    }

    func testMoveStaleCaskUpgradeBackupsMovesOnlyUpgradingDirectories() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("topoff-tests-\(UUID().uuidString)")
        let recoveryRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("topoff-recovery-tests-\(UUID().uuidString)")
        defer {
            try? FileManager.default.removeItem(at: root)
            try? FileManager.default.removeItem(at: recoveryRoot)
        }

        let caskroom = root.appendingPathComponent("Caskroom/duckduckgo")
        let staleVersion = caskroom.appendingPathComponent("1.188.0,697.upgrading")
        let currentVersion = caskroom.appendingPathComponent("1.188.0,697")
        let staleMetadata = caskroom.appendingPathComponent(".metadata/1.188.0,697.upgrading")
        try FileManager.default.createDirectory(at: staleVersion, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: currentVersion, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: staleMetadata, withIntermediateDirectories: true)

        let moved = try BrewService.moveStaleCaskUpgradeBackups(
            packageName: "duckduckgo",
            homebrewPrefix: root.path,
            recoveryRoot: recoveryRoot
        )

        XCTAssertEqual(moved.count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleVersion.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: staleMetadata.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: currentVersion.path))
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: recoveryRoot.path).count,
            1
        )
    }

    func testUpdateResultExcludesPackagesStillOutdatedAfterUpgrade() {
        let result = UpdateResult(
            packages: [
                UpgradedPackage(name: "duckduckgo", oldVersion: "1.188.0,697", newVersion: "1.189.0,703"),
                UpgradedPackage(name: "pnpm", oldVersion: "11.1.1", newVersion: "11.1.2")
            ],
            timestamp: Date()
        )
        let stillOutdated = [
            OutdatedPackage(name: "duckduckgo", currentVersion: "1.188.0,697.upgrading", latestVersion: "1.189.0,703")
        ]

        let filtered = result.excludingPackagesStillOutdated(stillOutdated)

        XCTAssertEqual(filtered.packages.map(\.name), ["pnpm"])
    }

    func testSanitizedRepairsMalformedAndDuplicatePackages() {
        // Mirrors a record persisted by the pre-fix parser: real packages whose
        // names absorbed the old version + padding (with an empty oldVersion),
        // each shadowed by a duplicate "?"/"?" entry under the clean name.
        let raw = UpdateResult(
            packages: [
                UpgradedPackage(name: "pnpm       11.8.0                  ", oldVersion: "", newVersion: "11.9.0 (4MB)"),
                UpgradedPackage(name: "warp    ", oldVersion: "0.2026.06.10.09.27.stable_01", newVersion: "0.2026.06.17.09.49.stable_01"),
                UpgradedPackage(name: "docker-desktop  4.78.0,229452            ", oldVersion: "", newVersion: "4.79.0,230596"),
                UpgradedPackage(name: "pnpm", oldVersion: "?", newVersion: "?"),
                UpgradedPackage(name: "warp", oldVersion: "?", newVersion: "?"),
                UpgradedPackage(name: "docker-desktop", oldVersion: "?", newVersion: "?")
            ],
            timestamp: Date()
        )

        let clean = raw.sanitized()

        XCTAssertEqual(clean.packages.map(\.name), ["pnpm", "warp", "docker-desktop"])
        XCTAssertEqual(clean.count, 3)
        XCTAssertEqual(clean.packages[0].oldVersion, "11.8.0", "should recover old version leaked into the name")
        XCTAssertEqual(clean.packages[0].newVersion, "11.9.0 (4MB)")
        XCTAssertEqual(clean.packages[1].oldVersion, "0.2026.06.10.09.27.stable_01")
        XCTAssertEqual(clean.packages[2].oldVersion, "4.78.0,229452")
        XCTAssertFalse(clean.packages.contains { $0.newVersion == "?" }, "duplicate '?' entries should be collapsed")
        XCTAssertFalse(clean.packages.contains { $0.name.contains(" ") }, "names should be trimmed clean")
    }

    func testSanitizedLeavesCleanHistoryUnchanged() {
        // Clean records — including a genuine unknown-version entry that has no
        // duplicate — must pass through untouched (sanitizing is idempotent).
        let result = UpdateResult(
            packages: [
                UpgradedPackage(name: "docker-desktop", oldVersion: "4.78.0,229452", newVersion: "4.79.0,230596"),
                UpgradedPackage(name: "gh", oldVersion: "2.94.0", newVersion: "2.95.0"),
                UpgradedPackage(name: "sdl2-compat", oldVersion: "?", newVersion: "?")
            ],
            timestamp: Date()
        )

        let sanitized = result.sanitized()

        XCTAssertEqual(sanitized.packages.map(\.name), ["docker-desktop", "gh", "sdl2-compat"])
        XCTAssertEqual(sanitized.packages.map(\.oldVersion), ["4.78.0,229452", "2.94.0", "?"])
        XCTAssertEqual(sanitized.packages.map(\.newVersion), ["4.79.0,230596", "2.95.0", "?"])
    }

    func testSanitizedCollapsesReportedUvVimHistoryRecord() {
        // Regression for the reported issue, modelled on the exact History view
        // shown in the report: uv's old version leaked into its name (empty
        // oldVersion), vim parsed clean, and each has a shadow "?"/"?" entry.
        // After loading, the record must collapse back to the two real updates.
        let raw = UpdateResult(
            packages: [
                UpgradedPackage(name: "uv  0.11.23", oldVersion: "", newVersion: "0.11.24"),
                UpgradedPackage(name: "vim", oldVersion: "9.2.0650", newVersion: "9.2.0700"),
                UpgradedPackage(name: "uv", oldVersion: "?", newVersion: "?"),
                UpgradedPackage(name: "vim", oldVersion: "?", newVersion: "?")
            ],
            timestamp: Date()
        )

        let clean = raw.sanitized()

        XCTAssertEqual(clean.count, 2, "the two real packages must not be reported as four")
        XCTAssertEqual(clean.packages.map(\.name), ["uv", "vim"])
        XCTAssertEqual(clean.packages[0].oldVersion, "0.11.23", "uv's leaked old version should be recovered")
        XCTAssertEqual(clean.packages[0].newVersion, "0.11.24")
        XCTAssertEqual(clean.packages[1].oldVersion, "9.2.0650")
        XCTAssertEqual(clean.packages[1].newVersion, "9.2.0700")
        XCTAssertFalse(clean.packages.contains { $0.newVersion == "?" }, "shadow '?' rows should be gone")
    }

    func testGreedyUpdateRunsRegularUpgradeBeforeGreedyUpgrade() {
        XCTAssertEqual(
            BrewService.upgradeArgumentBatches(greedy: true),
            [
                ["upgrade"],
                ["upgrade", "--greedy"]
            ]
        )
    }

    func testGreedyUpdateCanTargetSpecificPackages() {
        XCTAssertEqual(
            BrewService.upgradeArgumentBatches(greedy: true, packageNames: ["pnpm", "reaper"]),
            [
                ["upgrade", "pnpm", "reaper"],
                ["upgrade", "--greedy", "pnpm", "reaper"]
            ]
        )
    }

    func testCleanupArgumentsKeepStandardCleanupAsDefault() {
        XCTAssertEqual(BrewService.cleanupArguments(deepPruneAll: false), ["cleanup"])
        XCTAssertEqual(BrewService.cleanupArguments(deepPruneAll: true), ["cleanup", "--prune=all"])
    }

    func testAutoCleanupStyleDefaultsToStandardCleanup() {
        let suiteName = "topoff-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AutoCleanupStyle.stored(in: defaults), .standard)
        XCTAssertFalse(AutoCleanupStyle.stored(in: defaults).deepPruneAll)
    }

    func testAutoCleanupStyleCanPersistDeepPruneAll() {
        let suiteName = "topoff-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AutoCleanupStyle.deepPruneAll.save(in: defaults)

        XCTAssertEqual(AutoCleanupStyle.stored(in: defaults), .deepPruneAll)
        XCTAssertTrue(AutoCleanupStyle.stored(in: defaults).deepPruneAll)
    }

    // MARK: - Casks whose installer needs a person (`installer manual`)

    /// Homebrew's own words from a real run (2 Nov 2026), shortened: it left
    /// adobe-connect out, upgraded the rest, then exited 1, and TopOff showed
    /// "Homebrew couldn't complete the update" for the whole run.
    private let manualInstallerRun = """
    Error: Not upgrading 1 `installer manual` cask.
    adobe-connect
    ==> Fetching downloads for: macfuse and rectangle
    ✔︎ Cask macfuse (5.5.0)
    ✔︎ Cask rectangle (2.0.4)
    ==> Upgrading macfuse
      5.4.0 -> 5.5.0
    ==> Removing files:
    /Library/Logs/Microsoft/MSTeams
    🍺  macfuse was successfully upgraded!
    ==> Upgrading rectangle
      2.0.1 -> 2.0.4
    🍺  rectangle was successfully upgraded!
    """

    func testManualInstallerCasksAreReadFromHomebrewsRefusal() {
        XCTAssertEqual(BrewService.manualInstallerCasks(from: manualInstallerRun), ["adobe-connect"])
        XCTAssertTrue(BrewService.failedOnlyForManualInstallers(manualInstallerRun))
        XCTAssertEqual(
            BrewService.parseUpgradeOutput(manualInstallerRun).map(\.name),
            ["macfuse", "rectangle"],
            "the rest of the run still counts as upgraded"
        )
    }

    func testManualInstallerCasksAreReadOnceEachAndStopAtTheNextLine() {
        // A greedy run asks twice (regular, then --greedy), so the refusal
        // comes twice; the names end at the first line that is not a token.
        let output = """
        Error: Not upgrading 2 `installer manual` casks.
        adobe-connect
        some-user/some-tap/other-installer
        ==> Upgrading 1 outdated package:
        rectangle 2.0.1 -> 2.0.4
        Error: Not upgrading 2 `installer manual` casks.

        adobe-connect
        some-user/some-tap/other-installer
        """

        XCTAssertEqual(
            BrewService.manualInstallerCasks(from: output),
            ["adobe-connect", "some-user/some-tap/other-installer"]
        )
        XCTAssertEqual(
            BrewService.manualInstallerCasks(from: "Error: Not upgrading 1 `installer manual` cask.\n==> Upgrading x"),
            [],
            "no name after the refusal: nothing to name"
        )
    }

    func testAnyOtherErrorBesideTheRefusalIsStillAFailure() {
        let withAnotherError = manualInstallerRun
            + "\nError: Failure while executing; `/usr/bin/sudo -E -- /bin/rm` exited with 1."

        XCTAssertEqual(BrewService.manualInstallerCasks(from: withAnotherError), ["adobe-connect"])
        XCTAssertFalse(BrewService.failedOnlyForManualInstallers(withAnotherError))
        XCTAssertFalse(BrewService.failedOnlyForManualInstallers("Error: Cask 'foo' is unavailable"))
        XCTAssertFalse(BrewService.failedOnlyForManualInstallers(""))
        XCTAssertTrue(BrewService.manualInstallerCasks(from: "==> Upgrading 1 outdated package:\nlame 3.100 -> 3.101").isEmpty)
    }

    func testManualInstallerCasksAreSaidButNeverKeptInTheHistory() throws {
        let result = UpdateResult(
            packages: [UpgradedPackage(name: "rectangle", oldVersion: "2.0.1", newVersion: "2.0.4")],
            timestamp: Date(),
            manualInstallerCasks: ["adobe-connect"]
        )

        XCTAssertEqual(result.supplemented(with: []).manualInstallerCasks, ["adobe-connect"])
        XCTAssertEqual(result.excludingPackagesStillOutdated([]).manualInstallerCasks, ["adobe-connect"])

        let stored = try JSONEncoder().encode(result)
        XCTAssertFalse(String(decoding: stored, as: UTF8.self).contains("adobe-connect"))
        let restored = try JSONDecoder().decode(UpdateResult.self, from: stored)
        XCTAssertEqual(restored.packages.map(\.name), ["rectangle"])
        XCTAssertEqual(restored.manualInstallerCasks, [])
    }

    func testTheCompletionNamesWhatNeedsItsInstallerAndHow() {
        let upgraded = [UpgradedPackage(name: "rectangle", oldVersion: "2.0.1", newVersion: "2.0.4")]
        let message = MenuBarViewModel.completionMessage(
            for: UpdateResult(packages: upgraded, timestamp: Date(), manualInstallerCasks: ["adobe-connect"]),
            remainingCount: 1
        )

        XCTAssertTrue(
            message.hasPrefix("1 package upgraded. 1 item still need updates. adobe-connect needs its installer run by hand"),
            message
        )
        XCTAssertTrue(message.contains("run brew reinstall --cask adobe-connect in Terminal"), message)
        XCTAssertEqual(
            MenuBarViewModel.completionMessage(for: UpdateResult(packages: upgraded, timestamp: Date()), remainingCount: 0),
            "1 package upgraded",
            "no note without such a cask"
        )
        XCTAssertNil(MenuBarViewModel.manualInstallerNote([]))
        XCTAssertTrue(MenuBarViewModel.manualInstallerNote(["a", "b"])?.hasPrefix("a, b need their installers") ?? false)
    }
}

final class BrewLogTests: XCTestCase {

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("topoff-runlog-\(UUID().uuidString)")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    func testRunLogIsOffUntilTurnedOn() {
        let suiteName = "topoff-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertFalse(BrewLog.isEnabled(in: defaults))

        defaults.set(true, forKey: BrewLog.enabledUserDefaultsKey)
        XCTAssertTrue(BrewLog.isEnabled(in: defaults))
    }

    @MainActor
    func testViewModelSettingSavesTheRunLogChoice() {
        let suiteName = "topoff-tests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let viewModel = MenuBarViewModel(skipInitialChecks: true, defaults: defaults)
        XCTAssertFalse(viewModel.runLogEnabled)

        viewModel.runLogEnabled = true
        XCTAssertTrue(BrewLog.isEnabled(in: defaults))
    }

    func testEntryHasTheLineAndTheOutputMarkedOff() {
        let date = Date(timeIntervalSince1970: 0)

        let entry = BrewLog.entry("exit 1 after 2.0s: brew upgrade", output: "Error: boom", at: date)

        XCTAssertTrue(entry.hasSuffix("] exit 1 after 2.0s: brew upgrade\nError: boom\n[end of output]\n"))
    }

    func testEntryWithoutOutputIsOneLine() {
        let entry = BrewLog.entry("run: brew update", output: "", at: Date())

        XCTAssertEqual(entry.components(separatedBy: "\n").count, 2)
        XCTAssertFalse(entry.contains("[end of output]"))
    }

    func testLongOutputKeepsItsEnd() {
        let output = String(repeating: "a", count: BrewLog.maxOutputCharacters) + "Error: the end"

        let entry = BrewLog.entry("exit 1 after 1.0s: brew upgrade", output: output, at: Date())

        XCTAssertTrue(entry.contains("[14 characters before this left out]"))
        XCTAssertTrue(entry.contains("Error: the end\n[end of output]"))
    }

    func testAppendWritesTheDaysFileForThisUserAlone() throws {
        let day = Date()

        BrewLog.append("first\n", on: day, in: folder)
        BrewLog.append("second\n", on: day, in: folder)

        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        XCTAssertEqual(try String(contentsOf: files[0], encoding: .utf8), "first\nsecond\n")
        let fileMode = try FileManager.default.attributesOfItem(atPath: files[0].path)[.posixPermissions] as? Int
        let folderMode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
        XCTAssertEqual(fileMode, 0o600)
        XCTAssertEqual(folderMode, 0o700)
    }

    func testANewDaysFileDropsFilesPastTheKeepDays() throws {
        try BrewLog.makeFolder(folder)
        let old = folder.appendingPathComponent("topoff-2000-01-01.log")
        let recent = folder.appendingPathComponent("topoff-2000-01-02.log")
        let other = folder.appendingPathComponent("notes.txt")
        for file in [old, recent, other] {
            FileManager.default.createFile(atPath: file.path, contents: Data())
        }
        let today = Date()
        try FileManager.default.setAttributes(
            [.modificationDate: today.addingTimeInterval(-Double(BrewLog.keepDays + 1) * 86_400)],
            ofItemAtPath: old.path
        )
        try FileManager.default.setAttributes(
            [.modificationDate: today.addingTimeInterval(-Double(BrewLog.keepDays - 1) * 86_400)],
            ofItemAtPath: recent.path
        )

        BrewLog.append("line\n", on: today, in: folder)

        XCTAssertFalse(FileManager.default.fileExists(atPath: old.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: recent.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }
}
