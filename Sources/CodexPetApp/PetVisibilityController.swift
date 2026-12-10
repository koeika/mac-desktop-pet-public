import AppKit

extension Notification.Name {
    static let petVisibilityPreferenceDidChange = Notification.Name("petVisibilityPreferenceDidChange")
}

final class PetVisibilityController {
    private weak var window: NSWindow?
    private weak var contentView: PetContentView?
    private let store: AppDataStore
    private var preferenceObserver: NSObjectProtocol?
    private var boundaryObservers: [NSObjectProtocol] = []
    private var adjustingBounds = false
    private(set) var isManuallyHidden = false

    init(window: NSWindow, contentView: PetContentView, store: AppDataStore) {
        self.window = window
        self.contentView = contentView
        self.store = store
        contentView.onPresentationChange = { [weak self] in self?.synchronize() }
        preferenceObserver = NotificationCenter.default.addObserver(
            forName: .petVisibilityPreferenceDidChange, object: store, queue: .main
        ) { [weak self] _ in self?.synchronize() }
        boundaryObservers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.synchronize() })
        boundaryObservers.append(NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification, object: window, queue: .main
        ) { [weak self] _ in self?.keepOnScreen() })
        synchronize()
    }

    deinit {
        if let preferenceObserver { NotificationCenter.default.removeObserver(preferenceObserver) }
        boundaryObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    func show() {
        isManuallyHidden = false
        synchronize()
    }

    func hide() {
        isManuallyHidden = true
        synchronize()
    }

    private func synchronize() {
        guard let window, let contentView else { return }
        keepOnScreen()
        let onlyWithWords = store.settings.petOnlyWithVocabulary
        contentView.setPetVisible(!onlyWithWords || contentView.hasVisibleVocabularyCard)
        let visible = !isManuallyHidden && (!onlyWithWords || contentView.isBubbleVisible)
        if visible && !window.isVisible { window.orderFrontRegardless() }
        if !visible && window.isVisible { window.orderOut(nil) }
    }

    private func keepOnScreen() {
        guard !adjustingBounds, let window, let main = NSScreen.main?.visibleFrame else { return }
        let adjusted = PetWindowPlacement.constrained(window.frame, screens: NSScreen.screens.map(\.visibleFrame), main: main)
        guard adjusted != window.frame else { return }
        adjustingBounds = true
        defer { adjustingBounds = false }
        window.setFrame(adjusted, display: true)
        contentView?.needsLayout = true
        contentView?.layoutSubtreeIfNeeded()
    }
}
