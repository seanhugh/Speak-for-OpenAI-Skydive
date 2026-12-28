import AppKit
import QuartzCore
import AVFoundation
import Carbon.HIToolbox

// Register only this chord, without monitoring other apps' keystrokes.
private final class FocusShortcut {
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?
    private let onPress: () -> Void

    init(onPress: @escaping () -> Void) {
        self.onPress = onPress
    }

    func register() -> OSStatus {
        let target = GetApplicationEventTarget()
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(target, { _, event, context in
            guard let event = event, let context = context else {
                return OSStatus(eventNotHandledErr)
            }
            var key = EventHotKeyID(signature: 0, id: 0)
            let result = GetEventParameter(event, EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID), nil, numericCast(MemoryLayout<EventHotKeyID>.size),
                nil, &key)
            guard result == noErr, key.signature == 0x53504B46, key.id == 1 else {
                return OSStatus(eventNotHandledErr)
            }
            let shortcut = Unmanaged<FocusShortcut>.fromOpaque(context).takeUnretainedValue()
            DispatchQueue.main.async { shortcut.onPress() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return installed }
        return RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey | cmdKey),
            EventHotKeyID(signature: 0x53504B46, id: 1), target, 0, &hotKey)
    }

    deinit {
        if let hotKey = hotKey { UnregisterEventHotKey(hotKey) }
        if let handler = handler { RemoveEventHandler(handler) }
    }
}

private let graphite = NSColor(srgbRed: 0.047, green: 0.055, blue: 0.067, alpha: 1)

// Keep native editing, selection and undo. Never paint the draft into the panel.
final class ReplyEditor: NSTextView {
    var onEdit: ((String) -> Void)?
    override func draw(_ dirtyRect: NSRect) {}
    override var rangeForUserCompletion: NSRange { NSRange(location: NSNotFound, length: 0) }
    override func didChangeText() {
        super.didChangeText()
        onEdit?(string)
        needsDisplay = true
    }
}

final class Waveform: NSView {
    func show(_ active: Bool) {
        wantsLayer = true
        layer?.sublayers?.forEach { $0.removeFromSuperlayer() }
        let width = bounds.width
        let mid = bounds.midY
        guard active else {
            let baseline = CALayer()
            baseline.frame = CGRect(x: 0, y: mid, width: width, height: 1)
            baseline.backgroundColor = NSColor(white: 1, alpha: 0.19).cgColor
            layer?.addSublayer(baseline)
            return
        }
        let count = 37
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        for i in 0..<count {
            let bar = CALayer()
            let t = Double(i) / Double(count - 1)
            let height = 4 + 11 * abs(sin(t * 13) * cos(t * 5))
            bar.bounds = CGRect(x: 0, y: 0, width: 2, height: height)
            bar.position = CGPoint(x: 1 + t * (width - 2), y: mid)
            bar.backgroundColor = NSColor.white.cgColor
            bar.cornerRadius = 1
            layer?.addSublayer(bar)
            if !reduceMotion {
                let pulse = CABasicAnimation(keyPath: "transform.scale.y")
                pulse.fromValue = 0.24
                pulse.toValue = 1
                pulse.duration = 0.19 + 0.035 * Double(i % 5)
                pulse.timeOffset = t * 1.6
                pulse.autoreverses = true
                pulse.repeatCount = .infinity
                pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(pulse, forKey: "speech")
            }
        }
    }
}

final class SpeechPanel: NSPanel {
    // Every state uses the same frame. Only the status and signal change.
    let waveform = Waveform(frame: NSRect(x: 10, y: 4, width: 146, height: 16))
    let status = NSTextField(labelWithString: "")
    let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 270, height: 78))
    var onSpeak: (() -> Void)?
    var onStop: (() -> Void)?

    func refreshStatus() {
        guard isKeyWindow, !scroll.isHidden,
              let editor = scroll.documentView as? ReplyEditor, firstResponder === editor else {
            status.isHidden = true
            return
        }
        let count = editor.string.count
        let suffix = count > 9999 ? "" : (count == 1 ? " char" : " chars")
        let label = NSMutableAttributedString(string: "● " + String(count) + suffix, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor(white: 0.72, alpha: 1)
        ])
        label.addAttribute(.foregroundColor,
                           value: NSColor(srgbRed: 0.45, green: 0.94, blue: 0.83, alpha: 1),
                           range: NSRange(location: 0, length: 1))
        status.attributedStringValue = label
        status.setAccessibilityLabel("Input focused, " + String(count) + " characters")
        status.isHidden = false
    }

    override func becomeKey() {
        super.becomeKey()
        refreshStatus()
    }

    override func resignKey() {
        super.resignKey()
        status.isHidden = true
    }

    override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
        let accepted = super.makeFirstResponder(responder)
        refreshStatus()
        return accepted
    }

    func enableInput(_ enabled: Bool) {
        if !enabled && firstResponder is ReplyEditor { _ = makeFirstResponder(nil) }
        scroll.isHidden = !enabled
        refreshStatus()
    }

    // Escape must also work with the editor hidden and no button to receive it.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape),
           event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
            onStop?()
            return
        }
        super.sendEvent(event)
    }
    override var canBecomeKey: Bool { true }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, event.keyCode == UInt16(kVK_Return) ||
            event.keyCode == UInt16(kVK_ANSI_KeypadEnter) {
            if !event.isARepeat { onSpeak?() }
            return true
        }
        if modifiers.isEmpty, event.keyCode == UInt16(kVK_Escape) {
            onStop?()
            return true
        }
        // A nonactivating panel receives typing without owning the menu bar.
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let view = firstResponder as? NSTextView {
            switch event.charactersIgnoringModifiers {
            case "a": view.selectAll(nil)
            case "c": view.copy(nil)
            case "v": view.paste(nil)
            case "x": view.cut(nil)
            case "z": view.undoManager?.undo()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

// Transfer only utterance identity to the main queue, never AppKit or speech objects.
private final class SpeechEvents: NSObject, AVSpeechSynthesizerDelegate {
    private func notify(_ utterance: AVSpeechUtterance, started: Bool) {
        let id = ObjectIdentifier(utterance)
        DispatchQueue.main.async {
            (NSApp.delegate as? AppDelegate)?.speechChanged(id, started: started)
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        notify(utterance, started: true)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        notify(utterance, started: false)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        notify(utterance, started: false)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let events = SpeechEvents()
    private let speech = AVSpeechSynthesizer()
    private var currentSpeech: AVSpeechUtterance?
    private var speaking = false {
        didSet { panels.values.forEach { $0.waveform.show(speaking) } }
    }
    // Share text, not TextKit layout objects, between displays.
    private var draft = ""
    private var hasUnspokenEdits = false
    private var editGeneration: UInt64 = 0
    private var submittedGeneration: UInt64 = 0
    private var panels: [NSNumber: SpeechPanel] = [:]
    private var focusShortcut: FocusShortcut?
    private var keepInputEnabled = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        speech.delegate = events
        installMenu()
        updateDisplays()
        let shortcut = FocusShortcut { [weak self] in self?.focusEditor() }
        let status = shortcut.register()
        if status == noErr {
            focusShortcut = shortcut
        } else {
            keepInputEnabled = true
            let alert = NSAlert()
            alert.messageText = "Speak couldn’t register ⌃⌥⌘S"
            alert.informativeText = "The shortcut may already be in use. Type in the focused widget, then press ⌘Return to speak. (Error \(status))"
            alert.runModal()
            panels.values.forEach { $0.enableInput(true) }
            focusEditor()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(raisePanels),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    }

    private func focusEditor() {
        if NSApp.isHidden { NSApp.unhideWithoutActivation() }
        // Keep the current Space and prefer the display where the user is working.
        let panel = panels.values.first { $0.isKeyWindow }
            ?? panels.values.first { $0.screen?.frame.contains(NSEvent.mouseLocation) == true }
            ?? panels.values.first
        guard let panel = panel, let editor = panel.scroll.documentView as? NSTextView else { return }
        // An explicit request to edit also supersedes any pending end of input.
        editGeneration &+= 1
        panel.enableInput(true)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.orderFrontRegardless()
        panel.makeKeyAndOrderFront(nil)
        if panel.makeFirstResponder(editor) {
            // Leave the last reply intact until the next paste or keystroke.
            editor.selectAll(nil)
            panel.refreshStatus()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        focusShortcut = nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard hasUnspokenEdits, !draft.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Speak and discard the current text?"
        alert.addButton(withTitle: "Keep Editing")
        alert.addButton(withTitle: "Quit Speak")
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        updateDisplays()
    }

    @objc private func raisePanels() {
        for panel in panels.values { panel.orderFrontRegardless() }
    }

    private func updateDisplays() {
        var current: [NSNumber: SpeechPanel] = [:]
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
            let panel = panels[id] ?? makePanel()
            let bounds = screen.visibleFrame.insetBy(dx: 16, dy: 16)
            if panels[id] == nil || !screen.frame.contains(panel.frame) {
                panel.setFrameTopLeftPoint(NSPoint(x: bounds.maxX - panel.frame.width, y: bounds.maxY))
            }
            current[id] = panel
        }
        guard !current.isEmpty else { return }
        for (id, panel) in panels where current[id] == nil {
            panel.orderOut(nil)
        }
        panels = current
        if keepInputEnabled {
            panels.values.forEach { $0.enableInput(true) }
        }
        raisePanels()
    }

    private func makePanel() -> SpeechPanel {
        let editor = ReplyEditor(frame: NSRect(x: 0, y: 0, width: 270, height: 78))
        let panel = SpeechPanel(
            contentRect: NSRect(x: 0, y: 0, width: 166, height: 46),
            styleMask: [.titled, .closable, .utilityWindow, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered, defer: false
        )

        panel.title = "Speak"
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.backgroundColor = graphite
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.isMovableByWindowBackground = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications,
                                    .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.onSpeak = { [weak self] in self?.speak() }
        panel.onStop = { [weak self] in self?.stop() }

        guard let content = panel.contentView else { return panel }
        let header = NSTextField(labelWithAttributedString: NSAttributedString(string: "SPEAK",
            attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .bold),
                         .kern: 3.5, .foregroundColor: NSColor.white]))
        let scroll = panel.scroll
        scroll.isHidden = true
        panel.waveform.show(speaking)
        header.toolTip = "⌃⌥⌘S to edit · ⌘Return to speak · Esc to stop"
        scroll.borderType = .noBorder
        // Transparent rather than hidden while focused so AppKit accepts input.
        scroll.alphaValue = 0
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        editor.drawsBackground = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.isGrammarCheckingEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        if #available(macOS 14.0, *) { editor.inlinePredictionType = .no }
        editor.isRichText = false
        editor.allowsUndo = true
        editor.font = .systemFont(ofSize: 15)
        editor.textColor = .clear
        editor.insertionPointColor = .clear
        editor.textContainerInset = NSSize(width: 8, height: 10)
        editor.setAccessibilityLabel("Text to speak")
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.autoresizingMask = [.width]
        editor.minSize = NSSize(width: 0, height: 40)
        editor.maxSize = NSSize(width: 4096, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.containerSize = NSSize(width: 254, height: CGFloat.greatestFiniteMagnitude)
        editor.textContainer?.widthTracksTextView = true
        editor.string = draft
        editor.onEdit = { [weak self, weak editor] text in
            guard let self, self.draft != text else { return }
            self.draft = text
            self.editGeneration &+= 1
            self.hasUnspokenEdits = true
            for other in self.panels.values {
                defer { other.refreshStatus() }
                guard let peer = other.scroll.documentView as? ReplyEditor,
                      peer !== editor, peer.string != text else { continue }
                peer.string = text
                peer.needsDisplay = true
            }
        }
        scroll.documentView = editor

        header.frame = NSRect(x: 9, y: 22, width: 65, height: 18)
        let status = panel.status
        status.frame = NSRect(x: 76, y: 22, width: 82, height: 18)
        status.alignment = .right
        status.lineBreakMode = .byClipping
        status.isHidden = true
        content.addSubview(scroll)
        content.addSubview(header)
        content.addSubview(status)
        content.addSubview(panel.waveform)
        return panel
    }

    @objc private func speak() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stop()
        let utterance = AVSpeechUtterance(string: text)
        submittedGeneration = editGeneration
        currentSpeech = utterance
        speech.speak(utterance)
    }

    @objc private func stop() {
        currentSpeech = nil
        speaking = false
        speech.stopSpeaking(at: .immediate)
    }

    fileprivate func speechChanged(_ id: ObjectIdentifier, started: Bool) {
        guard let utterance = currentSpeech, ObjectIdentifier(utterance) == id else { return }
        speaking = started
        if !started { currentSpeech = nil }
        // A delayed callback for an earlier submission must not interrupt new typing.
        if started && submittedGeneration == editGeneration {
            hasUnspokenEdits = false
            if !keepInputEnabled { panels.values.forEach { $0.enableInput(false) } }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // A transient loss of the last visible window must not end the agent.
        // Quit remains available through the application menu.
        return false
    }

    private func installMenu() {
        let bar = NSMenu()
        let appMenu = NSMenu()
        let appItem = NSMenuItem()
        bar.addItem(appItem)
        appItem.submenu = appMenu
        appMenu.addItem(withTitle: "Quit Speak", action: #selector(NSApplication.terminate(_:)),
                        keyEquivalent: "q")
        let edit = NSMenu(title: "Edit")
        let editItem = NSMenuItem()
        bar.addItem(editItem)
        editItem.submenu = edit
        for (title, action, key) in [
            ("Undo", "undo:", "z"), ("Redo", "redo:", "Z"),
            ("Cut", "cut:", "x"), ("Copy", "copy:", "c"),
            ("Paste", "paste:", "v"), ("Select All", "selectAll:", "a")
        ] {
            edit.addItem(withTitle: title, action: NSSelectorFromString(action), keyEquivalent: key)
        }
        NSApp.mainMenu = bar
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
