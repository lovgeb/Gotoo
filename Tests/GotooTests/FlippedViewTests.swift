import AppKit
import Testing
@testable import GotooCore

@Suite("FlippedView Tests")
struct FlippedViewTests {

    @MainActor
    @Test("FlippedView reports flipped coordinate system")
    func isFlippedReturnsTrue() {
        let view = FlippedView(frame: .zero)
        #expect(view.isFlipped)
    }

    @MainActor
    @Test("FlippedView preserves frame passed to init(frame:)")
    func initPreservesFrame() {
        let expectedFrame = NSRect(x: 12, y: 24, width: 320, height: 180)
        let view = FlippedView(frame: expectedFrame)
        #expect(view.frame == expectedFrame)
        #expect(view.isFlipped)
    }
}
