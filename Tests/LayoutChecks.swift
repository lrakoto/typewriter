import AppKit

/// Exercise the actual AppKit editor, measuring the native insertion rectangle
/// after layout. Uses no saved notes and requires no third-party test runtime.
@main
struct LayoutChecks {
    @MainActor static func main() {
        let application = NSApplication.shared
        application.setActivationPolicy(.prohibited)
        let page = TypewriterPage(frame: NSRect(x: 0, y: 0, width: 1120, height: 780))
        let window = NSWindow(contentRect: page.bounds, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = page
        window.makeFirstResponder(page.editor)
        let id = UUID()
        var failures = 0
        var count = 0

        func check(_ label: String, size: CGFloat) {
            page.layoutSubtreeIfNeeded()
            page.editor.scrollRangeToVisible(page.editor.selectedRange())
            let range = NSRange(location: page.editor.selectedRange().location, length: 0)
            let screenRect = page.editor.firstRect(forCharacterRange: range, actualRange: nil)
            let caret = page.convert(window.convertFromScreen(screenRect), from: nil)
            let gap = page.geometry.axis - caret.minY
            let visible = page.scrollView.frame.insetBy(dx: -2, dy: -2).contains(caret.origin)
            let passed = abs(gap - 61 * size / 17) <= 5 && visible && abs(page.targetX - caret.minX) < 2
            count += 1
            if !passed { failures += 1 }
            print("\(passed ? "PASS" : "FAIL"): \(label) (caret gap \(Int(gap))pt)")
        }
        func configure(_ text: String, size: CGFloat = 17, newID: UUID = UUID()) {
            page.configure(id: newID, text: text, size: size, theme: .linen,
                           flashlight: false, sounds: false, volume: 0, editable: true)
            page.layoutSubtreeIfNeeded()
        }

        func capture(_ name: String) -> NSBitmapImageRep {
            let bitmap = page.bitmapImageRepForCachingDisplay(in: page.bounds)!
            page.cacheDisplay(in: page.bounds, to: bitmap)
            if let output = ProcessInfo.processInfo.environment["TYPEWRITER_PREVIEWS"] {
                let url = URL(fileURLWithPath: output).appendingPathComponent(name + ".png")
                try! bitmap.representation(using: .png, properties: [:])!.write(to: url)
            }
            return bitmap
        }
        func verify(_ label: String, _ passed: Bool) {
            count += 1
            if !passed { failures += 1 }
            print("\(passed ? "PASS" : "FAIL"): \(label)")
        }
        func sample(_ image: NSBitmapImageRep, x: CGFloat, above: CGFloat) -> NSColor {
            let scale = CGFloat(image.pixelsWide) / page.bounds.width
            return image.colorAt(x: Int(x * scale), y: Int((page.geometry.axis - above) * scale))!.usingColorSpace(.sRGB)!
        }

        let sentence = "When the last train left, the windows along the platform lit up."
        configure(sentence + " For a minute I could see the whole town reflected in the glass, right down to the river.\nBy morning")
        let left = capture("page")
        let source = page.geometry.margin + 10 * 0.6 * 17
        let core = sample(left, x: source + 30, above: 23)
        let spill = sample(left, x: source + 182, above: 23)
        let fan = sample(left, x: source + 182, above: 160)
        verify("Light opens upward from a narrow slit", core.redComponent > 0.85 &&
               core.redComponent > spill.redComponent + 0.23 && fan.redComponent > spill.redComponent + 0.1)
        verify("Carriage sits at the insertion point", sample(left, x: source, above: 31).redComponent < 0.35)
        let inkRows = (36...55).filter { row in
            (0..<96).contains { sample(left, x: page.geometry.margin + CGFloat($0), above: CGFloat(row)).redComponent < 0.5 }
        }
        verify("Active line visible above the type guide", inkRows.count >= 8)
        configure(String(sentence.prefix(54)))
        let right = capture("right")
        verify("Lamp travels across the page", sample(right, x: source + 30, above: 23).redComponent < 0.75 &&
               sample(right, x: page.geometry.margin + 540, above: 23).redComponent > 0.85)
        configure("", newID: id)
        check("Empty page", size: 17)
        let longText = (1...100).map { "Line \($0): A thought with enough room to wander, then return to the page." }.joined(separator: "\n")
        page.editor.insertText(longText, replacementRange: page.editor.selectedRange())
        check("Large paste and soft wrapping", size: 17)
        let clip = page.scrollView.contentView
        let end = clip.bounds.minY
        clip.scroll(to: NSPoint(x: 0, y: end + 900))
        verify("Scrolling stops at the last real line", abs(clip.bounds.minY - end) <= 1)
        clip.scroll(to: NSPoint(x: 0, y: end - 300))
        verify("Earlier lines can be read by scrolling", clip.bounds.minY < end - 250)
        page.editor.insertText("\nÉcrire encore. 🌧️\n", replacementRange: page.editor.selectedRange())
        check("Newline after Unicode", size: 17)
        page.editor.insertText("Still on the line.", replacementRange: page.editor.selectedRange())
        check("Insertion after a long paste", size: 17)
        let text = page.editor.string
        page.configure(id: id, text: text, size: 24, theme: .linen, flashlight: false, sounds: false, volume: 0, editable: true)
        check("Type size changes", size: 24)
        window.setContentSize(NSSize(width: 760, height: 540))
        check("Small window reflows the document", size: 24)
        page.editor.setSelectedRange(NSRange(location: 10, length: 0))
        page.editor.insertText("a", replacementRange: page.editor.selectedRange())
        check("Editing an earlier line", size: 24)
        let sampleLines = (1...90).map { "Line \($0) 🌧️ Some words for the lamp." }.joined(separator: "\n")
        configure(sampleLines, newID: id)
        clip.scroll(to: NSPoint(x: 0, y: clip.bounds.minY - 300))
        let parked = page.targetX
        let readingPosition = clip.bounds.minY
        let before = capture("scroll")
        verify("Scrolling preserves the bright beam", sample(before, x: parked + 20, above: 23).redComponent > 0.85)
        func checkSelection(_ label: String, _ range: NSRange) {
            page.editor.setSelectedRange(range)
            page.editor.scrollRangeToVisible(range)
            page.layoutSubtreeIfNeeded()
            verify(label, page.editor.selectedRange() == range &&
                   page.targetX == parked && clip.bounds.minY == readingPosition)
        }
        let words = (sampleLines as NSString).range(of: "Line 50 🌧️ Some words")
        let point = NSRange(location: NSMaxRange(words), length: 0)
        checkSelection("Moving the caret keeps the lamp and page still", point)
        checkSelection("Word highlight after emoji preserves reading position", words)
        checkSelection("Multiline selection stays put", NSRange(location: 5, length: point.location - 5))
        checkSelection("Select All preserves the reading position", NSRange(location: 0, length: (sampleLines as NSString).length))
        checkSelection("Returning to a word keeps the lamp still", words)
        let mouse = CGPoint(x: page.bounds.width - 40, y: 160)
        func intensity(_ image: NSBitmapImageRep) -> CGFloat {
            sample(image, x: mouse.x, above: page.geometry.axis - mouse.y).redComponent
        }
        func movePointer(_ point: CGPoint) {
            let event = NSEvent.mouseEvent(with: .mouseMoved, location: page.convert(point, to: nil),
                                           modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                           context: nil, eventNumber: 1, clickCount: 0, pressure: 0)!
            page.mouseMoved(with: event)
        }
        movePointer(mouse)
        verify("Pointer flashlight starts off", intensity(capture("off")) == intensity(before))
        page.configure(id: id, text: sampleLines, size: 17, theme: .linen, flashlight: true, sounds: false, volume: 0, editable: true)
        movePointer(mouse)
        verify("Pointer tracking is enabled over the editor", page.trackingAreas.contains { $0.options.contains(.mouseMoved) })
        let lit = capture("flashlight")
        verify("Pointer light brightens paper independently", intensity(lit) > intensity(before) + 0.12 &&
               sample(lit, x: parked + 20, above: 23).redComponent > 0.85)
        movePointer(CGPoint(x: 180, y: 215))
        verify("Flashlight follows the mouse", intensity(capture("moved")) == intensity(before))
        movePointer(mouse)
        movePointer(CGPoint(x: -1, y: 5))
        verify("Pointer exit clears the extra light", intensity(capture("exit")) == intensity(before))
        movePointer(mouse)
        configure(sampleLines, newID: id)
        verify("Switching flashlight off preserves reading position", intensity(capture("disabled")) == intensity(before) &&
               page.targetX == parked && clip.bounds.minY == readingPosition)
        page.editor.insertText("New words", replacementRange: page.editor.selectedRange())
        check("Typing over the selection resumes at the edit", size: 17)
        configure(sampleLines + "\n")
        let lastX = page.targetX
        page.editor.selectAll(nil)
        verify("Select All with trailing newline leaves lamp still", page.targetX == lastX)
        configure("One short note.")
        check("Switching to a short note", size: 17)
        window.close()
        print("\(count - failures)/\(count) native layout checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
