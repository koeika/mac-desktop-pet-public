import AppKit
import CodexPetCore

enum PetWindowBoundsRegression {
    @MainActor static func run() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try AppDataStore(root: root)
        store.settings.walkingPaused = true
        store.settings.positionLocked = true
        let primary = NSRect(x: 0, y: 24, width: 1400, height: 876)
        let secondary = NSRect(x: -800, y: 24, width: 800, height: 576)
        let disconnected = PetWindowPlacement.constrained(NSRect(x: -700, y: 80, width: 460, height: 700), screens: [primary], main: primary)
        precondition(primary.contains(disconnected))
        let shrunk = PetWindowPlacement.constrained(NSRect(x: -700, y: 80, width: 460, height: 700), screens: [primary, secondary], main: primary)
        precondition(secondary.contains(shrunk) && shrunk.height < 576)
        let screen = NSScreen.main!.visibleFrame
        let view = PetContentView(frame: NSRect(x: 0, y: 0, width: 460, height: 500))
        let panel = NSPanel(contentRect: view.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.contentView = view
        defer { panel.orderOut(nil); panel.contentView = nil }
        let visibility = PetVisibilityController(window: panel, contentView: view, store: store)
        let word = DictionaryEntry(term: "安い", reading: "やすい", meaning: "便宜；低廉")
        view.showVocabularyCard(kicker: "测试词典", entry: word, revealed: true, footer: "", known: "", unknown: "", hard: "")
        if ProcessInfo.processInfo.environment["PETPETKNOWS_BOUNDS_CASE"] != "drag" {
            panel.setFrameOrigin(NSPoint(x: screen.maxX - 60, y: screen.maxY - 50))
            visibility.show()
            precondition(screen.contains(panel.frame), "Visible vocabulary panel remained offscreen")
        }
        panel.setFrameOrigin(NSPoint(x: screen.minX + 30, y: screen.minY + 30))
        view.layoutSubtreeIfNeeded()
        let bubble = view.visualLayoutSnapshot.message
        let point = NSPoint(x: bubble.midX, y: bubble.maxY - 20)
        let target = view.hitTest(point)!
        func event(_ type: NSEvent.EventType, _ location: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let before = panel.frame.origin
        target.mouseDown(with: event(.leftMouseDown, point))
        target.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: point.x + 40, y: point.y + 20)))
        target.mouseUp(with: event(.leftMouseUp, point))
        precondition(panel.frame.origin != before, "Vocabulary header cannot drag window")
        precondition(screen.contains(panel.frame), "Dragged panel escaped screen")
        target.mouseDown(with: event(.leftMouseDown, point))
        target.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: point.x + 10000, y: point.y - 10000)))
        target.mouseUp(with: event(.leftMouseUp, point))
        precondition(screen.contains(panel.frame), "Large drag escaped screen")
        view.canDragWindow = false
        let locked = panel.frame.origin
        target.mouseDown(with: event(.leftMouseDown, point))
        target.mouseDragged(with: event(.leftMouseDragged, NSPoint(x: point.x + 40, y: point.y + 20)))
        target.mouseUp(with: event(.leftMouseUp, point))
        precondition(panel.frame.origin == locked, "Position lock ignored")
        panel.setFrame(NSRect(x: screen.minX + 20, y: screen.minY + 20, width: 360, height: 400), display: true)
        view.layoutSubtreeIfNeeded()
        let resized = view.bubbleLayoutSnapshot.bubble
        precondition(resized.maxX <= view.bounds.maxX && resized.maxY <= view.bounds.maxY,
                     "Resized viewport retained stale card dimensions")
        panel.setFrame(NSRect(x: screen.minX + 20, y: screen.minY + 20, width: 360, height: 600), display: true)
        view.layoutSubtreeIfNeeded()
        let stableAfterResize = view.bubbleLayoutSnapshot.bubble
        var translated = word
        translated.example = "安いです。"
        translated.exampleTranslation = String(repeating: "新的译文。", count: 30)
        view.showVocabularyCard(kicker: "测试词典", entry: translated, revealed: true, footer: "", known: "", unknown: "", hard: "")
        precondition(view.bubbleLayoutSnapshot.bubble == stableAfterResize, "Translation changed fitted card after resize")
        print("window-bounds-regression: offscreen recovery, native header drag, screen containment and position lock passed")
    }
}
