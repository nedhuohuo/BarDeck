import BarDeckCore
import Carbon.HIToolbox
import Foundation

/// Carbon 全局热键回调桥梁（置顶声明，避免函数体内嵌套局部函数）
private func barDeckCarbonHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let userData else {
        return noErr
    }
    let service = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        service.handleCarbonHotKeyFired()
    }
    return noErr
}

/// 基于 Carbon `RegisterEventHotKey` 的全局快捷键服务（零输入监控权限）
@MainActor
final class HotkeyService {
    private static let hotKeySignature: OSType = 0x4244_4B31 // 'BDK1'
    private static let hotKeyIdentifier: UInt32 = 1

    var onTrigger: (() -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?

    init() {
        installEventHandlerIfNeeded()
    }

    func register(combo: HotkeyCombo?) {
        unregisterCurrentHotKey()
        guard let combo, combo.isValidGlobalShortcut else {
            return
        }

        installEventHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.hotKeyIdentifier
        )
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            combo.keyCode,
            combo.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        if status == noErr {
            hotKeyRef = newRef
        }
    }

    func unregisterAll() {
        unregisterCurrentHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    fileprivate func handleCarbonHotKeyFired() {
        onTrigger?()
    }

    private func installEventHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        let userData = Unmanaged.passUnretained(self).toOpaque()
        var handler: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            barDeckCarbonHotKeyCallback,
            1,
            &eventSpec,
            userData,
            &handler
        )
        if status == noErr {
            eventHandlerRef = handler
        }
    }

    private func unregisterCurrentHotKey() {
        if let existing = hotKeyRef {
            UnregisterEventHotKey(existing)
            hotKeyRef = nil
        }
    }
}
