import AppKit
import ApplicationServices
import Carbon.HIToolbox

final class GlobalHotKey {
    static let label = "⌃⌥D"
    private let action: () -> Void
    private var handler: EventHandlerRef?
    private var hotKey: EventHotKeyRef?

    // ⌃⌥D avoids ⌃Space and ⌃⌥Space, which macOS uses to switch input sources.
    init(action: @escaping () -> Void) throws {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return OSStatus(eventNotHandledErr) }
            Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue().action()
            return OSStatus(noErr)
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        if status == OSStatus(noErr) {
            status = RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey),
                                         EventHotKeyID(signature: OSType(0x5344_4354), id: 1),
                                         GetApplicationEventTarget(), 0, &hotKey)
        }
        guard status == OSStatus(noErr) else {
            throw PrototypeError.message(
                "無法註冊聽寫快捷鍵 \(Self.label)（錯誤 \(status)），可能已被其他 App 使用。")
        }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}

enum TextInserter {
    static let permissionMessage =
        "請到「系統設定 → 隱私權與安全性 → 輔助使用」允許 Silent Dictation，再按一次 \(GlobalHotKey.label)。"

    static func ensureTrusted() -> Bool {
        if AXIsProcessTrusted() { return true }
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    // Pasting goes around a Chinese input method's composition, which would intercept synthesized key events.
    static func insert(_ text: String) {
        let pasteboard = NSPasteboard.general
        let saved = (pasteboard.pasteboardItems ?? []).map { item in
            let copy = NSPasteboardItem()
            for type in item.types {
                if let data = item.data(forType: type) { copy.setData(data, forType: type) }
            }
            return copy
        }
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        let written = pasteboard.changeCount
        afterModifiersRelease(deadline: Date().addingTimeInterval(1)) {
            Self.postPaste()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                // Leave the clipboard alone if the user copied something after the paste.
                guard pasteboard.changeCount == written else { return }
                pasteboard.clearContents()
                pasteboard.writeObjects(saved)
            }
        }
    }

    // The hotkey's ⌃⌥ is usually still held and would turn ⌘V into ⌃⌥⌘V.
    private static func afterModifiersRelease(deadline: Date, _ body: @escaping () -> Void) {
        let held = CGEventSource.flagsState(.combinedSessionState)
            .intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        guard held.isEmpty || Date() >= deadline else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) { Self.afterModifiersRelease(deadline: deadline, body) }
            return
        }
        body()
    }

    private static func postPaste() {
        let source = CGEventSource(stateID: .hidSystemState)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: keyDown)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}
