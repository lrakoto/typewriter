import AppKit
import SwiftUI

struct WritingSurface: NSViewRepresentable {
    let noteID: UUID
    let text: String
    let fontSize: Double
    let theme: PaperTheme
    let flashlight: Bool
    let sounds: Bool
    let volume: Double
    let editable: Bool
    let onChange: (String) -> Void

    func makeNSView(context: Context) -> TypewriterPage {
        let page = TypewriterPage()
        page.onChange = onChange
        return page
    }

    func updateNSView(_ page: TypewriterPage, context: Context) {
        page.onChange = onChange
        page.configure(id: noteID, text: text, size: fontSize, theme: theme,
                       flashlight: flashlight, sounds: sounds, volume: volume, editable: editable)
    }
}

final class TypewriterPage: NSView, NSTextViewDelegate {
    override var isFlipped: Bool { true }
    let scrollView = NSScrollView()
    let editor = TypewriterTextView()
    var onChange: ((String) -> Void)?
    private var noteID: UUID?
    private var theme: PaperTheme = .linen
    private var flashlight = false
    private var fontSize: CGFloat = 17
    private var updating = false
    private var pinning = false
    private var cursorX: CGFloat = 0
    private(set) var targetX: CGFloat = 0
    private var motionTimer: Timer?
    private var lastSize: NSSize = .zero
    private var initialSelection = false
    var geometry: DeskGeometry { DeskGeometry(size: bounds.size, typeSize: fontSize) }
    private let desk = Desk()
    private var strike: CGFloat = 0
    private var struckAt: TimeInterval = 0
    private var lastTick: TimeInterval = 0
    private var writingIndex = 0
    private var needsReflow = false
    private var pointer: CGPoint?
    private var pointerArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        scrollView.contentView = PaperClipView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isIncrementalSearchingEnabled = true
        editor.usesFindBar = true
        editor.allowsUndo = true
        editor.drawsBackground = false
        editor.isHorizontallyResizable = false
        editor.isVerticallyResizable = true
        editor.autoresizingMask = [.width]
        editor.minSize = .zero
        editor.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.delegate = self
        editor.setAccessibilityLabel("Note text")
        scrollView.documentView = editor
        addSubview(scrollView)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { motionTimer?.invalidate() }

    func configure(id: UUID, text: String, size: Double, theme: PaperTheme, flashlight: Bool, sounds: Bool, volume: Double, editable: Bool) {
        let switched = noteID != id || (editor.string != text && !editor.hasMarkedText())
        let styleChanged = fontSize != size || self.theme != theme
        needsReflow = needsReflow || switched || fontSize != size
        self.theme = theme
        if self.flashlight != flashlight {
            self.flashlight = flashlight
            configurePointerTracking()
        }
        self.fontSize = size
        editor.soundEnabled = sounds
        editor.soundVolume = Float(volume)
        editor.isEditable = editable
        editor.isSelectable = true
        updating = true
        if switched {
            noteID = id
            editor.string = text
            editor.undoManager?.removeAllActions()
            writingIndex = (text as NSString).length
            editor.setSelectedRange(NSRange(location: writingIndex, length: 0))
            initialSelection = true
        }
        if switched || styleChanged {
            applyTypography()
            needsLayout = true
        }
        updating = false
        if switched || styleChanged { needsDisplay = true }
    }

    private func applyTypography() {
        let font = NSFont(name: "Courier", size: fontSize) ?? .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = geometry.leading
        paragraph.maximumLineHeight = geometry.leading
        paragraph.lineBreakMode = .byWordWrapping
        editor.font = font
        let ink = theme == .midnight ? theme.ink : NSColor(srgbRed: 0.085, green: 0.08, blue: 0.09, alpha: 0.86)
        editor.textColor = ink
        editor.insertionPointColor = theme.ink
        editor.defaultParagraphStyle = paragraph
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: ink, .paragraphStyle: paragraph, .strokeWidth: -1.3]
        editor.typingAttributes = attributes
        if editor.textStorage!.length > 0 { editor.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editor.textStorage!.length)) }
        editor.selectedTextAttributes = [.backgroundColor: theme.ink.withAlphaComponent(0.15)]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            needsReflow = true
            needsLayout = true
        }
    }

    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        guard needsReflow || lastSize != bounds.size else { return }
        needsReflow = false
        updating = true
        lastSize = bounds.size
        scrollView.frame = NSRect(x: 0, y: 0, width: bounds.width, height: geometry.axis - 32 * geometry.scale)
        let margin = geometry.margin
        editor.textContainerInset = NSSize(width: margin, height: max(100, geometry.lineTop))
        editor.setFrameSize(NSSize(width: bounds.width, height: max(editor.frame.height, bounds.height * 2)))
        editor.textContainer?.containerSize = NSSize(width: max(100, bounds.width - margin * 2), height: .greatestFiniteMagnitude)
        editor.layoutManager?.ensureLayout(for: editor.textContainer!)
        editor.sizeToFit()
        editor.setFrameSize(NSSize(width: bounds.width, height: max(editor.frame.height, bounds.height * 2)))
        updating = false
        pinCursor(animated: false)
        if initialSelection {
            initialSelection = false
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.window?.makeFirstResponder(self.editor)
            }
        }
        needsDisplay = true
    }

    func textDidChange(_ notification: Notification) {
        guard !updating else { return }
        // Keep this UTF-16 offset independent of the reading selection.
        writingIndex = NSMaxRange(editor.selectedRange())
        onChange?(editor.string)
        struckAt = ProcessInfo.processInfo.systemUptime
        pinCursor(animated: true)
    }

    private func pinCursor(animated: Bool) {
        guard !pinning, !updating else { return }
        pinning = true
        defer { pinning = false }
        guard bounds.width > 0, let manager = editor.layoutManager, let container = editor.textContainer else { return }
        manager.ensureLayout(for: container)
        let length = editor.textStorage?.length ?? 0
        let character = min(writingIndex, length)
        let line: NSRect
        if manager.numberOfGlyphs == 0 || (character == length && !manager.extraLineFragmentRect.isEmpty) {
            line = manager.extraLineFragmentRect
        } else {
            let glyph = manager.glyphIndexForCharacter(at: min(character, length - 1))
            line = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        }
        let desiredScroll = max(0, editor.textContainerOrigin.y + line.minY - geometry.lineTop)
        let lastLine = manager.numberOfGlyphs > 0 && manager.extraLineFragmentRect.isEmpty
            ? manager.lineFragmentRect(forGlyphAt: max(0, manager.numberOfGlyphs - 1), effectiveRange: nil)
            : manager.extraLineFragmentRect
        (scrollView.contentView as? PaperClipView)?.lastLine = max(lastLine.minY, desiredScroll)
        let contentHeight = max(bounds.height * 2, editor.textContainerOrigin.y * 2 + manager.usedRect(for: container).height + bounds.height)
        if abs(editor.frame.height - contentHeight) > 1 { editor.setFrameSize(NSSize(width: bounds.width, height: contentHeight)) }
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: desiredScroll))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        // TextKit only returns screen coordinates for a visible line. Once
        // scrolled, measure the insertion point rather than the last glyph's ink.
        guard let window = editor.window else { return }
        let insertion = NSRange(location: character, length: 0)
        let screen = editor.firstRect(forCharacterRange: insertion, actualRange: nil)
        guard screen.height > 0 else { return }
        let caret = editor.convert(window.convertFromScreen(screen), from: nil)
        targetX = max(35, min(bounds.width - 35, caret.minX))
        if !animated || cursorX == 0 || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            motionTimer?.invalidate()
            motionTimer = nil
            cursorX = targetX
            strike = 0
            needsDisplay = true
        } else if motionTimer == nil {
            lastTick = ProcessInfo.processInfo.systemUptime
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                self.advance()
            }
            RunLoop.main.add(timer, forMode: .common)
            motionTimer = timer
        }
    }

    private func advance() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastTick
        lastTick = now
        let age = now - struckAt
        strike = age < 0.08 ? 3.5 * sin(.pi * age / 0.08) : 0
        cursorX += (targetX - cursorX) * (1 - exp(-elapsed / 0.027))
        if abs(targetX - cursorX) < 0.2, strike == 0 {
            cursorX = targetX
            motionTimer?.invalidate()
            motionTimer = nil
        }
        needsDisplay = true
    }

    private func configurePointerTracking() {
        if let pointerArea { removeTrackingArea(pointerArea) }
        pointerArea = nil
        guard flashlight else { updatePointer(nil); return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited,
                                  .inVisibleRect, .activeInKeyWindow, .enabledDuringMouseDrag], owner: self, userInfo: nil)
        addTrackingArea(area)
        pointerArea = area
        if let window, window.isKeyWindow {
            updatePointer(convert(window.mouseLocationOutsideOfEventStream, from: nil))
        }
    }

    private func updatePointer(_ point: CGPoint?) {
        let next = flashlight ? point.flatMap { bounds.contains($0) && $0.y < geometry.axis ? $0 : nil } : nil
        guard next != pointer else { return }
        let radius = ceil(135 * geometry.scale) + 1
        for center in [pointer, next].compactMap({ $0 }) {
            setNeedsDisplay(CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        }
        pointer = next
    }

    override func mouseMoved(with event: NSEvent) { updatePointer(convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { updatePointer(nil) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(editor)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        desk.draw(context, geometry: geometry, x: cursorX == 0 ? geometry.margin : cursorX,
                  theme: theme, pointer: pointer, strike: strike)
    }
}

// NSTextView has deep insets to pin even a single line. Stop manual
// scrolling at the last real line instead of exposing that empty space.
private final class PaperClipView: NSClipView {
    var lastLine: CGFloat = 0
    override func scroll(to newOrigin: NSPoint) {
        // Direct scroll requests bypass AppKit's wheel-event constraint.
        super.scroll(to: NSPoint(x: newOrigin.x, y: min(newOrigin.y, ceil(lastLine))))
    }

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var constrained = super.constrainBoundsRect(proposed)
        constrained.origin.y = min(constrained.origin.y, ceil(lastLine))
        return constrained
    }
}

final class TypewriterTextView: NSTextView {
    // The page aligns edits to the rail. Let keyboard navigation reveal
    // offscreen text without moving the lamp or recentring mouse selections.
    private var navigating = false
    override func scrollRangeToVisible(_ range: NSRange) {
        if navigating { super.scrollRangeToVisible(range) }
    }
    override func scrollToVisible(_ rect: NSRect) -> Bool {
        navigating && super.scrollToVisible(rect)
    }
    var soundEnabled = false
    var soundVolume: Float = 0.25
    override func keyDown(with event: NSEvent) {
        navigating = [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end, .pageUp, .pageDown].contains(event.specialKey)
        super.keyDown(with: event)
        navigating = false
        if soundEnabled, !event.modifierFlags.contains(.command), !event.modifierFlags.contains(.control),
           let characters = event.characters, !characters.isEmpty {
            KeySound.shared.play(returnKey: event.keyCode == 36 || event.keyCode == 76, volume: soundVolume)
        }
    }
}
