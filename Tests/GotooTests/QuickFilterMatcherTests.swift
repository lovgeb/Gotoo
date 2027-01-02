import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Quick Filter Matcher & FileBrowserView Quick Filter")
struct QuickFilterMatcherTests {

    private func makeEntry(in dir: URL, name: String, isDirectory: Bool = false) -> FileEntry {
        FileEntry(url: dir.appendingPathComponent(name, isDirectory: isDirectory), isDirectory: isDirectory)
    }

    @MainActor
    private func displayedNames(in browser: FileBrowserView) -> [String] {
        (0..<browser.listView.displayRowCountForTesting).compactMap {
            browser.listView.displayRowMetadataForTesting(at: $0)?.entry.name
        }
    }

    @Test("FileService.matchesGlob supports optional case sensitivity across ASCII fast path and regex fallback")
    func matchesGlobCaseSensitivity() {
        // Default remains case-insensitive
        #expect(FileService.matchesGlob("README.md", pattern: "readme.md"))
        #expect(FileService.matchesGlob("Report_2026.PDF", pattern: "*.pdf"))
        #expect(FileService.matchesGlob("Report_2026.PDF", pattern: "report*"))
        #expect(FileService.matchesGlob("Build_A.swift", pattern: "build_?.swift"))

        // Case-sensitive exact, suffix, prefix, and multi-wildcard/question-mark patterns
        #expect(FileService.matchesGlob("README.md", pattern: "README.md", caseSensitive: true))
        #expect(!FileService.matchesGlob("README.md", pattern: "readme.md", caseSensitive: true))

        #expect(FileService.matchesGlob("Report_2026.PDF", pattern: "*.PDF", caseSensitive: true))
        #expect(!FileService.matchesGlob("Report_2026.PDF", pattern: "*.pdf", caseSensitive: true))

        #expect(FileService.matchesGlob("Report_2026.PDF", pattern: "Report*", caseSensitive: true))
        #expect(!FileService.matchesGlob("Report_2026.PDF", pattern: "report*", caseSensitive: true))

        #expect(FileService.matchesGlob("Build_A.swift", pattern: "Build_?.swift", caseSensitive: true))
        #expect(!FileService.matchesGlob("Build_A.swift", pattern: "build_?.swift", caseSensitive: true))
        #expect(!FileService.matchesGlob("Build_a.swift", pattern: "Build_A.*", caseSensitive: true))
    }

    @Test("QuickFilterMatcher handles plain substring, wildcards, regex, inversion, case sensitivity, and inactive/invalid edge cases")
    func matcherModesAndEdgeCases() {
        // Empty, whitespace, bare !, and empty // are inactive and do not blank panes
        for inactiveQuery in ["", "   ", "!", "!   ", "//", "!//", "! //"] {
            let matcher = QuickFilterMatcher(query: inactiveQuery)
            #expect(!matcher.isActive, "Expected inactive for \(inactiveQuery.debugDescription)")
            #expect(!matcher.isInvalid)
            #expect(matcher.matches("alpha.txt"))
            #expect(matcher.matches("beta.swift"))
        }

        // Plain substring (case-insensitive vs case-sensitive)
        let subInsensitive = QuickFilterMatcher(query: "readme", caseSensitive: false)
        #expect(subInsensitive.mode == .substring("readme"))
        #expect(subInsensitive.matches("README.md"))
        #expect(!subInsensitive.matches("CHANGELOG.md"))

        let subSensitive = QuickFilterMatcher(query: "README", caseSensitive: true)
        #expect(subSensitive.matches("README.md"))
        #expect(!subSensitive.matches("readme.md"))

        // Glob wildcards (* and ?)
        let globExt = QuickFilterMatcher(query: "*.swift", caseSensitive: false)
        #expect(globExt.mode == .glob("*.swift"))
        #expect(globExt.matches("Main.SWIFT"))
        #expect(!globExt.matches("Main.swift.bak"))

        let globQuestion = QuickFilterMatcher(query: "log_?.txt", caseSensitive: true)
        #expect(globQuestion.mode == .glob("log_?.txt"))
        #expect(globQuestion.matches("log_1.txt"))
        #expect(!globQuestion.matches("Log_1.txt"))
        #expect(!globQuestion.matches("log_12.txt"))

        // Regex (/pattern/)
        let regexInsensitive = QuickFilterMatcher(query: "/^report_\\d{4}\\.pdf$/", caseSensitive: false)
        #expect(regexInsensitive.mode == .regex("^report_\\d{4}\\.pdf$"))
        #expect(!regexInsensitive.isInvalid)
        #expect(regexInsensitive.matches("Report_2026.PDF"))
        #expect(!regexInsensitive.matches("Report_26.PDF"))

        let regexSensitive = QuickFilterMatcher(query: "/^Report_\\d{4}/", caseSensitive: true)
        #expect(regexSensitive.matches("Report_2026.pdf"))
        #expect(!regexSensitive.matches("report_2026.pdf"))

        // Invalid regex fallback does not crash
        let brokenRegex = QuickFilterMatcher(query: "/[unclosed/")
        #expect(brokenRegex.isActive)
        #expect(brokenRegex.isInvalid)
        #expect(brokenRegex.mode == .invalidRegex("[unclosed"))
        #expect(!brokenRegex.matches("anything.txt"))

        // Inverted filters (!) across substring, glob, and regex
        let invertSub = QuickFilterMatcher(query: "!draft")
        #expect(invertSub.isInverted)
        #expect(invertSub.matches("final.pdf"))
        #expect(!invertSub.matches("Draft_01.pdf"))

        let invertGlob = QuickFilterMatcher(query: "!*.tmp")
        #expect(invertGlob.isInverted)
        #expect(invertGlob.matches("notes.md"))
        #expect(!invertGlob.matches("cache.TMP"))

        let invertRegex = QuickFilterMatcher(query: "!/^\\./")
        #expect(invertRegex.isInverted)
        #expect(invertRegex.matches("visible.txt"))
        #expect(!invertRegex.matches(".hidden"))
    }

    @MainActor
    @Test("FileBrowserView quick filter applies patterns, case toggle, invalid regex status, and sticky folder persistence")
    func fileBrowserQuickFilterPatternsCaseAndSticky() {
        let dirA = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-qf-a-\(UUID().uuidString)", isDirectory: true)
        let dirB = FileManager.default.temporaryDirectory.appendingPathComponent("gotoo-qf-b-\(UUID().uuidString)", isDirectory: true)

        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 640, height: 360))
        var paneA = PaneState(currentURL: dirA, viewMode: .list)
        paneA.entries = [
            makeEntry(in: dirA, name: "Alpha.swift"),
            makeEntry(in: dirA, name: "alpha.txt"),
            makeEntry(in: dirA, name: "Beta.swift"),
            makeEntry(in: dirA, name: "notes.md"),
        ]
        browser.update(pane: paneA)
        browser.openQuickFilter()
        browser.layoutSubtreeIfNeeded()

        // Wildcard filtering
        browser.setQuickFilterQueryForTesting("*.swift")
        #expect(Set(displayedNames(in: browser)) == Set(["Alpha.swift", "Beta.swift"]))
        #expect(browser.quickFilterCountForTesting.stringValue == "2/4")

        // Inverted wildcard filtering
        browser.setQuickFilterQueryForTesting("!*.swift")
        #expect(Set(displayedNames(in: browser)) == Set(["alpha.txt", "notes.md"]))
        #expect(browser.quickFilterCountForTesting.stringValue == "2/4")

        // Case-sensitive toggle via button click
        browser.setQuickFilterQueryForTesting("Alpha")
        #expect(Set(displayedNames(in: browser)) == Set(["Alpha.swift", "alpha.txt"]))
        browser.quickFilterCaseBtnForTesting.performClick(nil)
        #expect(browser.isQuickFilterCaseSensitiveForTesting)
        #expect(browser.quickFilterCaseBtnForTesting.isToggledOn)
        #expect(displayedNames(in: browser) == ["Alpha.swift"])

        // Regex filtering respects case-sensitivity toggle
        browser.setQuickFilterQueryForTesting("/^[A-Z].*\\.swift$/")
        #expect(Set(displayedNames(in: browser)) == Set(["Alpha.swift", "Beta.swift"]))

        // Bare ! and empty // stay inactive without blanking the pane
        browser.setQuickFilterQueryForTesting("!")
        #expect(browser.listView.displayRowCountForTesting == 4)
        browser.setQuickFilterQueryForTesting("//")
        #expect(browser.listView.displayRowCountForTesting == 4)

        // Broken /regex/ shows localized invalid status without blanking or crashing
        browser.setQuickFilterQueryForTesting("/[broken/")
        #expect(browser.listView.displayRowCountForTesting == 4)
        #expect(
            browser.quickFilterCountForTesting.stringValue
                == GotooL10n.text("browser.quickFilter.invalidRegex", defaultValue: "Invalid regex")
        )

        // Sticky pin preserves filter across folder navigation when localLoadError == nil
        browser.setQuickFilterCaseSensitiveForTesting(false)
        browser.setQuickFilterQueryForTesting("*.swift")
        browser.quickFilterStickyBtnForTesting.performClick(nil)
        #expect(browser.isQuickFilterStickyForTesting)
        #expect(browser.quickFilterStickyBtnForTesting.isToggledOn)

        var paneB = PaneState(currentURL: dirB, viewMode: .list)
        paneB.entries = [
            makeEntry(in: dirB, name: "Gamma.swift"),
            makeEntry(in: dirB, name: "readme.md"),
        ]
        browser.update(pane: paneB)
        #expect(browser.isQuickFilterOpenForTesting)
        #expect(browser.quickFilterFieldForTesting.stringValue == "*.swift")
        #expect(displayedNames(in: browser) == ["Gamma.swift"])

        // Local load error still resets quick filter even in sticky mode
        let errorPane = PaneState(
            currentURL: dirA,
            viewMode: .list,
            localLoadError: .permissionDenied(path: dirA.path)
        )
        browser.update(pane: errorPane)
        #expect(!browser.isQuickFilterOpenForTesting)
        #expect(browser.quickFilterFieldForTesting.stringValue.isEmpty)

        // Unpinned navigation resets and closes quick filter as before
        browser.update(pane: paneA)
        browser.openQuickFilter()
        browser.setQuickFilterStickyForTesting(false)
        browser.setQuickFilterQueryForTesting("Alpha")
        browser.update(pane: paneB)
        #expect(!browser.isQuickFilterOpenForTesting)
        #expect(browser.quickFilterFieldForTesting.stringValue.isEmpty)
    }

    @MainActor
    @Test("QuickFilterBar collapses count label before toggle buttons on narrow panes and satisfies pointer target and hairline border guardrails")
    func quickFilterBarNarrowLayoutAndGuardrails() {
        let browser = FileBrowserView(frame: NSRect(x: 0, y: 0, width: 220, height: 320))
        browser.openQuickFilter()
        browser.layoutSubtreeIfNeeded()

        // On narrow panes, count collapses before case and sticky toggle buttons
        #expect(browser.quickFilterCountForTesting.isHidden)
        #expect(!browser.quickFilterCaseBtnForTesting.isHidden)
        #expect(!browser.quickFilterStickyBtnForTesting.isHidden)

        // Toggle buttons meet minimum pointer target and hairline border rules
        #expect(browser.quickFilterCaseBtnForTesting.frame.width >= DesignTokens.minPointerTarget)
        #expect(browser.quickFilterCaseBtnForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(browser.quickFilterStickyBtnForTesting.frame.width >= DesignTokens.minPointerTarget)
        #expect(browser.quickFilterStickyBtnForTesting.frame.height >= DesignTokens.minPointerTarget)
        #expect(browser.quickFilterCaseBtnForTesting.frame.maxX <= browser.quickFilterStickyBtnForTesting.frame.minX)

        // Expanding width reveals the count label cleanly to the left of the case button
        browser.frame = NSRect(x: 0, y: 0, width: 420, height: 320)
        browser.layoutSubtreeIfNeeded()
        #expect(!browser.quickFilterCountForTesting.isHidden)
        #expect(browser.quickFilterCountForTesting.frame.maxX <= browser.quickFilterCaseBtnForTesting.frame.minX)
    }
}
