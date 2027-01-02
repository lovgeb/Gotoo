import AppKit
import Foundation
import Testing
@testable import GotooCore

@Suite("Path Recovery Popover Accessibility Tests")
@MainActor
struct PathRecoveryPopoverAccessibilityTests {

    private final class SpyAnnouncementPoster: AccessibilityAnnouncementPosting {
        struct Entry {
            let message: String
            let priority: NSAccessibilityPriorityLevel
            let element: Any?
        }

        var entries: [Entry] = []

        func postAnnouncement(
            _ message: String,
            priority: NSAccessibilityPriorityLevel,
            element: Any?
        ) {
            entries.append(Entry(message: message, priority: priority, element: element))
        }
    }

    private func makeDiagnosis(
        parentURL: URL,
        missingSegment: String = "Docuemnts",
        suggestedMatchURL: URL? = nil,
        canCreateFolder: Bool = true
    ) -> PathCompletionEngine.MissingSegmentDiagnosis {
        PathCompletionEngine.MissingSegmentDiagnosis(
            existingParentURL: parentURL,
            missingSegment: missingSegment,
            remainingSubpath: missingSegment,
            requestedURL: parentURL.appendingPathComponent(missingSegment, isDirectory: true),
            suggestedMatchURL: suggestedMatchURL,
            canCreateFolder: canCreateFolder
        )
    }

    private func isFirstResponder(_ textField: NSTextField, in window: NSWindow) -> Bool {
        if window.firstResponder === textField {
            return true
        }
        if let editor = window.firstResponder as? NSTextView {
            return editor.delegate as AnyObject? === textField
        }
        return false
    }

    @Test("PathRecoveryPopoverController wires deterministic key-view loop and prefers suggestionButton as initial first responder")
    func keyViewLoopAndInitialFirstResponderWithBothActions() throws {
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let anchorField = NSTextField(frame: NSRect(x: 24, y: 120, width: 320, height: 24))
        hostWindow.contentView?.addSubview(anchorField)
        defer { hostWindow.orderOut(nil) }

        let parentURL = URL(fileURLWithPath: "/tmp/gotoo-a11y-parent", isDirectory: true)
        let suggestedURL = parentURL.appendingPathComponent("Documents", isDirectory: true)
        let diagnosis = makeDiagnosis(
            parentURL: parentURL,
            missingSegment: "Docuemnts",
            suggestedMatchURL: suggestedURL,
            canCreateFolder: true
        )

        let presenter = PathRecoveryPopoverPresenter()
        presenter.animatesForTesting = false
        defer { presenter.close(restoreFocus: false) }

        presenter.present(
            diagnosis: diagnosis,
            displayPath: diagnosis.requestedURL.path,
            homeDirectory: parentURL,
            relativeTo: anchorField,
            preferredEdge: .minY,
            onSelectSuggestion: { _ in },
            onCreateFolder: { _ in }
        )

        let controller = try #require(presenter.activeController)
        let suggestionButton = try #require(controller.suggestionButtonForTesting)
        let createFolderButton = try #require(controller.createFolderButtonForTesting)

        #expect(controller.preferredInitialFirstResponderView === suggestionButton)
        #expect(suggestionButton.nextKeyView === createFolderButton)
        #expect(createFolderButton.nextKeyView === suggestionButton)

        if let popoverWindow = controller.view.window {
            #expect(popoverWindow.autorecalculatesKeyViewLoop == false)
            #expect(popoverWindow.initialFirstResponder === suggestionButton)
            #expect(popoverWindow.firstResponder === suggestionButton)
        }
    }

    @Test("PathRecoveryPopoverController falls back to createFolderButton when no suggestion exists and keeps focus in path field when unavailable")
    func initialFirstResponderFallbackAndUnavailableKeepsAnchorFocus() throws {
        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let anchorField = NSTextField(frame: NSRect(x: 24, y: 120, width: 320, height: 24))
        hostWindow.contentView?.addSubview(anchorField)
        defer { hostWindow.orderOut(nil) }

        let parentURL = URL(fileURLWithPath: "/tmp/gotoo-a11y-fallback", isDirectory: true)

        let createOnlyDiagnosis = makeDiagnosis(
            parentURL: parentURL,
            missingSegment: "FreshFolder",
            suggestedMatchURL: nil,
            canCreateFolder: true
        )

        let presenter = PathRecoveryPopoverPresenter()
        presenter.animatesForTesting = false
        defer { presenter.close(restoreFocus: false) }

        presenter.present(
            diagnosis: createOnlyDiagnosis,
            displayPath: createOnlyDiagnosis.requestedURL.path,
            homeDirectory: parentURL,
            relativeTo: anchorField,
            preferredEdge: .minY,
            onSelectSuggestion: { _ in },
            onCreateFolder: { _ in }
        )

        let createOnlyController = try #require(presenter.activeController)
        let createButton = try #require(createOnlyController.createFolderButtonForTesting)
        #expect(createOnlyController.suggestionButtonForTesting == nil)
        #expect(createOnlyController.preferredInitialFirstResponderView === createButton)
        #expect(createButton.nextKeyView === createButton)
        if let popoverWindow = createOnlyController.view.window {
            #expect(popoverWindow.initialFirstResponder === createButton)
            #expect(popoverWindow.firstResponder === createButton)
        }

        // Unavailable-only diagnosis has no actionable buttons and must keep focus in anchorField.
        presenter.close(restoreFocus: true)
        _ = hostWindow.makeFirstResponder(anchorField)

        let unavailableDiagnosis = makeDiagnosis(
            parentURL: parentURL,
            missingSegment: "ProtectedFolder",
            suggestedMatchURL: nil,
            canCreateFolder: false
        )
        presenter.present(
            diagnosis: unavailableDiagnosis,
            displayPath: unavailableDiagnosis.requestedURL.path,
            homeDirectory: parentURL,
            relativeTo: anchorField,
            preferredEdge: .minY,
            onSelectSuggestion: { _ in },
            onCreateFolder: { _ in }
        )

        let unavailableController = try #require(presenter.activeController)
        #expect(unavailableController.preferredInitialFirstResponderView == nil)
        #expect(unavailableController.unavailableLabelForTesting != nil)
        #expect(isFirstResponder(anchorField, in: hostWindow))
    }

    @Test("PathRecoveryPopoverPresenter restores focus on user dismissal without exiting PathBarView editing and skips restoration on action or hidden anchor")
    func escapeFocusRestorationAndActionDismissal() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-a11y-escape-\(UUID().uuidString)", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let hostWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        let pathBar = PathBarView(frame: NSRect(x: 20, y: 120, width: 420, height: 28))
        pathBar.homeDirectoryProvider = { tempRoot }
        pathBar.setURL(tempRoot)
        pathBar.recoveryPopoverPresenterForTesting.animatesForTesting = false
        hostWindow.contentView?.addSubview(pathBar)
        defer {
            pathBar.recoveryPopoverPresenterForTesting.close(restoreFocus: false)
            hostWindow.orderOut(nil)
        }

        // 1. Presenting recovery popover in a window must not prematurely exit PathBarView editing.
        pathBar.beginEditing()
        pathBar.submitEditedInput(tempRoot.appendingPathComponent("Docuemnts").path)
        await pathBar.waitForPendingPathValidationForTesting()

        #expect(pathBar.isEditingForTesting == true)
        let controller = try #require(pathBar.recoveryPopoverPresenterForTesting.activeController)
        #expect(controller.preferredInitialFirstResponderView === controller.suggestionButtonForTesting)

        // 2. User dismissal (Escape / close) restores focus to the path editor without exiting editing.
        pathBar.recoveryPopoverPresenterForTesting.close()
        #expect(pathBar.recoveryPopoverPresenterForTesting.activeController == nil)
        #expect(pathBar.isEditingForTesting == true)

        // 3. Hidden anchor must not receive focus on dismissal.
        let otherField = NSTextField(frame: NSRect(x: 20, y: 40, width: 200, height: 24))
        let hiddenAnchor = NSTextField(frame: NSRect(x: 240, y: 40, width: 200, height: 24))
        hostWindow.contentView?.addSubview(otherField)
        hostWindow.contentView?.addSubview(hiddenAnchor)

        let presenter = PathRecoveryPopoverPresenter()
        presenter.animatesForTesting = false
        let diagnosis = makeDiagnosis(parentURL: tempRoot, suggestedMatchURL: docsDir, canCreateFolder: true)
        presenter.present(
            diagnosis: diagnosis,
            displayPath: diagnosis.requestedURL.path,
            homeDirectory: tempRoot,
            relativeTo: hiddenAnchor,
            preferredEdge: .minY,
            onSelectSuggestion: { _ in },
            onCreateFolder: { _ in }
        )
        _ = hostWindow.makeFirstResponder(otherField)
        hiddenAnchor.isHidden = true
        presenter.close()
        #expect(!isFirstResponder(hiddenAnchor, in: hostWindow))

        // 4. Action trigger closes with restoreFocus: false so focus does not jump back to anchor.
        hiddenAnchor.isHidden = false
        var selectedURL: URL?
        presenter.present(
            diagnosis: diagnosis,
            displayPath: diagnosis.requestedURL.path,
            homeDirectory: tempRoot,
            relativeTo: hiddenAnchor,
            preferredEdge: .minY,
            onSelectSuggestion: { selectedURL = $0 },
            onCreateFolder: { _ in }
        )
        _ = hostWindow.makeFirstResponder(otherField)
        presenter.activeController?.triggerSuggestionForTesting()
        #expect(selectedURL?.standardizedFileURL == docsDir.standardizedFileURL)
        #expect(!isFirstResponder(hiddenAnchor, in: hostWindow))
    }

    @Test("PathBarSubmissionCoordinator posts immediate .high priority status announcement on path failure")
    func pathFailurePostsHighPriorityStatusAnnouncement() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("gotoo-a11y-announce-\(UUID().uuidString)", isDirectory: true)
        let docsDir = tempRoot.appendingPathComponent("Documents", isDirectory: true)
        try fm.createDirectory(at: docsDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let spyPoster = SpyAnnouncementPoster()
        let service = AccessibilityAnnouncementService(poster: spyPoster, deduplicationWindow: 0)
        let coordinator = PathBarSubmissionCoordinator()
        coordinator.homeDirectoryProvider = { tempRoot }
        coordinator.announcementService = service
        coordinator.recoveryPopoverPresenter.animatesForTesting = false
        defer { coordinator.tearDown() }

        let anchor = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))

        // 1. Typo with fuzzy match and writable parent posts immediate .high announcement.
        coordinator.submit(
            rawInput: tempRoot.appendingPathComponent("Docuemnts").path,
            currentURL: tempRoot,
            activeServerID: nil,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .minY,
            onEndEditing: {},
            onUpdateInputText: { _ in },
            onDispatchRoute: { _ in }
        )
        await coordinator.waitForPendingValidationForTesting()

        #expect(spyPoster.entries.count == 1)
        let firstEntry = try #require(spyPoster.entries.first)
        #expect(firstEntry.priority == .high)
        #expect(firstEntry.message.contains("Docuemnts"))
        #expect(firstEntry.message.contains("Documents"))
        #expect(firstEntry.element as AnyObject? === anchor)

        // 2. Missing path without fuzzy match but writable parent posts immediate .high announcement.
        coordinator.submit(
            rawInput: tempRoot.appendingPathComponent("BrandNewDir").path,
            currentURL: tempRoot,
            activeServerID: nil,
            isLocalLocation: true,
            anchorView: anchor,
            preferredEdge: .minY,
            onEndEditing: {},
            onUpdateInputText: { _ in },
            onDispatchRoute: { _ in }
        )
        await coordinator.waitForPendingValidationForTesting()

        #expect(spyPoster.entries.count == 2)
        let secondEntry = spyPoster.entries[1]
        #expect(secondEntry.priority == .high)
        #expect(secondEntry.message.contains("BrandNewDir"))

        // 3. Message builder covers suggestion-only and unavailable states concisely.
        let suggestionOnly = makeDiagnosis(parentURL: tempRoot, missingSegment: "Docuemnts", suggestedMatchURL: docsDir, canCreateFolder: false)
        let suggestionOnlyMsg = PathBarSubmissionCoordinator.recoveryAnnouncementMessage(for: suggestionOnly, homeDirectory: tempRoot)
        #expect(suggestionOnlyMsg.contains("Docuemnts"))
        #expect(suggestionOnlyMsg.contains("Documents"))

        let unavailable = makeDiagnosis(parentURL: tempRoot, missingSegment: "Blocked", suggestedMatchURL: nil, canCreateFolder: false)
        let unavailableMsg = PathBarSubmissionCoordinator.recoveryAnnouncementMessage(for: unavailable, homeDirectory: tempRoot)
        #expect(unavailableMsg.contains("Blocked"))
    }

    @Test("PathRecoveryPopoverController scales preferredContentSize and control frames cleanly at 1.5x and 2.0x text scales")
    func popoverScalesWithoutClippingAt150And200Percent() throws {
        let prevScale = DesignTokens.activeTextScale
        defer { DesignTokens.configureTextScale(prevScale) }

        let parentURL = URL(fileURLWithPath: "/tmp/gotoo-a11y-scale", isDirectory: true)
        let suggestedURL = parentURL.appendingPathComponent("Documents", isDirectory: true)
        let diagnosis = makeDiagnosis(
            parentURL: parentURL,
            missingSegment: "Docuemnts",
            suggestedMatchURL: suggestedURL,
            canCreateFolder: true
        )

        DesignTokens.configureTextScale(1.0)
        let controller = PathRecoveryPopoverController(
            diagnosis: diagnosis,
            displayPath: diagnosis.requestedURL.path,
            homeDirectory: parentURL
        )
        var reportedSizes: [NSSize] = []
        controller.onPreferredSizeChanged = { reportedSizes.append($0) }
        _ = controller.view

        #expect(GotooThemeRegistry.shared.activeTargets.contains(where: { $0 === controller }))
        let sizeAt100 = controller.preferredContentSize

        DesignTokens.configureTextScale(1.5)
        controller.applyTextScale()
        let sizeAt150 = controller.preferredContentSize
        #expect(sizeAt150.width > sizeAt100.width)
        #expect(sizeAt150.height > sizeAt100.height)
        #expect(reportedSizes.last == sizeAt150)

        DesignTokens.configureTextScale(2.0)
        controller.applyTextScale()
        let sizeAt200 = controller.preferredContentSize
        #expect(sizeAt200.width > sizeAt150.width)
        #expect(sizeAt200.height > sizeAt150.height)
        #expect(reportedSizes.last == sizeAt200)

        let titleLabel = controller.titleLabelForTesting
        let subtitleLabel = controller.subtitleLabelForTesting
        let suggestionButton = try #require(controller.suggestionButtonForTesting)
        let createButton = try #require(controller.createFolderButtonForTesting)

        let titleFit = titleLabel.sizeThatFits(NSSize(width: titleLabel.frame.width, height: .greatestFiniteMagnitude))
        let subtitleFit = subtitleLabel.sizeThatFits(NSSize(width: subtitleLabel.frame.width, height: .greatestFiniteMagnitude))
        #expect(titleLabel.frame.height >= ceil(titleFit.height))
        #expect(subtitleLabel.frame.height >= ceil(subtitleFit.height))
        #expect(suggestionButton.frame.height >= ceil(suggestionButton.intrinsicContentSize.height))
        #expect(createButton.frame.height >= ceil(createButton.intrinsicContentSize.height))
        #expect(createButton.frame.maxY <= controller.view.bounds.maxY)
        #expect(createButton.frame.maxX <= controller.view.bounds.maxX)

        // Verify unavailable-only popover also grows without clipping at 2.0x text scale.
        DesignTokens.configureTextScale(1.0)
        let unavailableDiagnosis = makeDiagnosis(
            parentURL: parentURL,
            missingSegment: "ReadOnlyFolder",
            suggestedMatchURL: nil,
            canCreateFolder: false
        )
        let unavailableController = PathRecoveryPopoverController(
            diagnosis: unavailableDiagnosis,
            displayPath: unavailableDiagnosis.requestedURL.path,
            homeDirectory: parentURL
        )
        _ = unavailableController.view
        let unavailableSize100 = unavailableController.preferredContentSize

        DesignTokens.configureTextScale(2.0)
        unavailableController.applyTextScale()
        let unavailableSize200 = unavailableController.preferredContentSize
        let unavailableLabel = try #require(unavailableController.unavailableLabelForTesting)
        let unavailableFit = unavailableLabel.sizeThatFits(NSSize(width: unavailableLabel.frame.width, height: .greatestFiniteMagnitude))
        #expect(unavailableSize200.width > unavailableSize100.width)
        #expect(unavailableSize200.height > unavailableSize100.height)
        #expect(unavailableLabel.frame.height >= ceil(unavailableFit.height))
        #expect(unavailableLabel.frame.maxY <= unavailableController.view.bounds.maxY)
    }
}
