import AppKit
import ApplicationServices
import Carbon

/// Types text as real key presses, for fields that refuse pasting (bank account numbers,
/// passwords, "confirm your email" boxes, some remote-desktop windows).
///
/// - Each character goes out as the key that makes it on *your* keyboard layout (with ⇧/⌥ as
///   needed), so web pages see ordinary key events; characters with no key (emoji, other
///   scripts) are sent as Unicode text.
/// - It waits until you've let go of ⌘/⌥/⇧/⌃ (from the shortcut you pressed), so a held key
///   never turns "1" into "⌘1".
/// - A short, steady pace (≈90 characters a second) that forms with per-key validation accept.
enum Typist {
    /// Longest text typed out; anything longer is pasted (typing a novel helps no one).
    static let maxLength = 2_000

    // MARK: Keyboard layout

    private struct Key { let code: CGKeyCode; let flags: CGEventFlags }

    /// Character → key on the current layout. Rebuilt when the layout changes.
    nonisolated(unsafe) private static var layoutID = ""
    nonisolated(unsafe) private static var keymap: [Character: Key] = [:]

    private static func currentKeymap() -> [Character: Key] {
        guard let src = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return keymap }
        let id = (TISGetInputSourceProperty(src, kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String }) ?? ""
        if id == layoutID, !keymap.isEmpty { return keymap }
        guard let raw = TISGetInputSourceProperty(src, kTISPropertyUnicodeKeyLayoutData) else { return keymap }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var map: [Character: Key] = [:]
        data.withUnsafeBytes { buf in
            guard let layout = buf.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return }
            // Plain, ⇧, ⌥, ⇧⌥: the first way to make a character wins.
            let states: [(UInt32, CGEventFlags)] = [(0, []), (UInt32(shiftKey >> 8), .maskShift),
                                                    (UInt32(optionKey >> 8), .maskAlternate),
                                                    (UInt32((shiftKey | optionKey) >> 8), [.maskShift, .maskAlternate])]
            for (mod, flags) in states {
                for code in 0..<128 {
                    var dead: UInt32 = 0
                    var chars = [UniChar](repeating: 0, count: 4)
                    var len = 0
                    let r = UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDown), mod, UInt32(LMGetKbdType()),
                                           OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, 4, &len, &chars)
                    guard r == noErr, len == 1, let ch = String(utf16CodeUnits: chars, count: len).first,
                          !ch.isNewline, ch != "\t", map[ch] == nil, !(ch.unicodeScalars.first?.properties.generalCategory == .control) else { continue }
                    map[ch] = Key(code: CGKeyCode(code), flags: flags)
                }
            }
        }
        layoutID = id
        keymap = map
        return map
    }

    // MARK: Typing

    /// Waits (up to 1.5 s) until no modifier keys are held, so they can't change what's typed.
    static func waitForModifiersReleased() async {
        let mask: CGEventFlags = [.maskCommand, .maskAlternate, .maskShift, .maskControl]
        for _ in 0..<75 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(mask).isEmpty { return }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    /// Types `text` into whatever has keyboard focus. Returns false if there was nothing to type.
    @discardableResult
    static func type(_ text: String) async -> Bool {
        let s = String(text.prefix(maxLength))
        guard !s.isEmpty else { return false }
        await waitForModifiersReleased()
        let map = currentKeymap()
        let src = CGEventSource(stateID: .privateState)   // our own state: physical modifiers don't leak in
        func post(_ code: CGKeyCode, _ flags: CGEventFlags, unicode: [UniChar]?) {
            for down in [true, false] {
                guard let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down) else { continue }
                e.flags = flags
                if var u = unicode { e.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u) }
                e.post(tap: .cghidEventTap)
            }
        }
        for ch in s {
            if Task.isCancelled { return true }
            switch ch {
            case "\n", "\r\n", "\r": post(CGKeyCode(kVK_Return), [], unicode: nil)
            case "\t": post(CGKeyCode(kVK_Tab), [], unicode: nil)
            default:
                let units = Array(String(ch).utf16)
                if let k = map[ch] { post(k.code, k.flags, unicode: units) }
                else { post(0, [], unicode: units) }   // no key for it on this layout: send the text itself
            }
            try? await Task.sleep(nanoseconds: 11_000_000)
        }
        return true
    }

    // MARK: Looking at the field (Accessibility)

    struct Field {
        let element: AXUIElement
        let role: String
        let subrole: String
        var isSecure: Bool { subrole == (kAXSecureTextFieldSubrole as String) || role == "AXSecureTextField" }
        var isText: Bool { [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String, "AXSearchField"].contains(role) || isSecure }

        /// Characters in the field (works for most fields, including many web inputs).
        var length: Int? {
            var v: CFTypeRef?
            if AXUIElementCopyAttributeValue(element, kAXNumberOfCharactersAttribute as CFString, &v) == .success, let n = v as? Int { return n }
            if !isSecure, AXUIElementCopyAttributeValue(element, kAXValueAttribute as CFString, &v) == .success, let s = v as? String { return s.count }
            return nil
        }
    }

    /// The text field that has keyboard focus in `app`, if any.
    static func focusedField(in app: NSRunningApplication) -> Field? {
        guard AXIsProcessTrusted() else { return nil }
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        // Chrome, Edge, Brave, Arc and Electron apps only describe web pages to assistive apps once asked.
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        AXUIElementSetMessagingTimeout(appEl, 0.25)
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appEl, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let f = focused, CFGetTypeID(f) == AXUIElementGetTypeID() else { return nil }
        let el = f as! AXUIElement
        func str(_ attr: String) -> String {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(el, attr as CFString, &v) == .success ? (v as? String ?? "") : ""
        }
        return Field(element: el, role: str(kAXRoleAttribute), subrole: str(kAXSubroleAttribute))
    }
}
