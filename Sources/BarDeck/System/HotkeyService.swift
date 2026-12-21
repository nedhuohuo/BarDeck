import BarDeckCore
import Carbon.HIToolbox
import Foundation

/// Carbon 全局热键回调桥梁（置顶声明，避免函数体内嵌套局部函数）。
/// 严格通过 `GetEventParameter` 校验 `signature == 'BDK1'` 与热键 ID，不匹配时返回 `eventNotHandledErr`。
private func barDeckCarbonHotKeyCallback(
    _ nextHandler: EventHandlerCallRef?,
    _ event: EventRef?,
    _ userData: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event, let userData else {
        return OSStatus(eventNotHandledErr)
    }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr, hotKeyID.signature == HotkeyService.hotKeySignature else {
        return OSStatus(eventNotHandledErr)
    }

    guard hotKeyID.id == HotkeyService.toggleHotKeyID || hotKeyID.id == HotkeyService.escapeHotKeyID else {
        return OSStatus(eventNotHandledErr)
    }

    let firedID = hotKeyID.id
    let service = Unmanaged<HotkeyService>.fromOpaque(userData).takeUnretainedValue()
    Task { @MainActor in
        service.handleCarbonHotKeyFired(id: firedID)
    }
    return noErr
}

/// 基于 Carbon `RegisterEventHotKey` 的全局快捷键服务（零输入监控权限）：
/// - `id = 1`：用户自定义呼出/收起全局热键
/// - `id = 2`：悬浮条或原位展开期间临时注册的 `Esc` 收起热键（收起即注销，杜绝全局 `.keyDown` 监听）
@MainActor
final class HotkeyService {
    nonisolated static let hotKeySignature: OSType = 0x4244_4B31 // 'BDK1'
    nonisolated static let toggleHotKeyID: UInt32 = 1
    nonisolated static let escapeHotKeyID: UInt32 = 2

    var onTrigger: (() -> Void)?
    private var onTemporaryEscape: (() -> Void)?

    // Carbon 句柄在 deinit 析构时需同步卸载以防 UAF，使用 nonisolated(unsafe) 供 deinit 安全清理
    private nonisolated(unsafe) var eventHandlerRef: EventHandlerRef?
    private nonisolated(unsafe) var toggleHotKeyRef: EventHotKeyRef?
    private nonisolated(unsafe) var escapeHotKeyRef: EventHotKeyRef?

    init() {
        installEventHandlerIfNeeded()
    }

    deinit {
        if let toggleRef = toggleHotKeyRef {
            UnregisterEventHotKey(toggleRef)
            toggleHotKeyRef = nil
        }
        if let escRef = escapeHotKeyRef {
            UnregisterEventHotKey(escRef)
            escapeHotKeyRef = nil
        }
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    /// 注册或清除用户全局呼出快捷键；系统键位冲突或注册失败时返回 `false`
    @discardableResult
    func register(combo: HotkeyCombo?) -> Bool {
        unregisterToggleHotKey()
        guard let combo else {
            return true
        }
        guard combo.isValidGlobalShortcut else {
            return false
        }

        installEventHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.toggleHotKeyID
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
        if status == noErr, let newRef {
            toggleHotKeyRef = newRef
            return true
        }
        return false
    }

    /// 仅在二级悬浮条打开或原位展开期间临时注册 Carbon `Esc` 热键（零输入监控权限）
    func registerTemporaryEscapeHotKey(onEscape: @escaping @MainActor () -> Void) {
        unregisterTemporaryEscapeHotKey()
        onTemporaryEscape = onEscape
        installEventHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(
            signature: Self.hotKeySignature,
            id: Self.escapeHotKeyID
        )
        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            UInt32(kVK_Escape),
            0,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )
        if status == noErr, let newRef {
            escapeHotKeyRef = newRef
        }
    }

    func unregisterTemporaryEscapeHotKey() {
        onTemporaryEscape = nil
        if let existing = escapeHotKeyRef {
            UnregisterEventHotKey(existing)
            escapeHotKeyRef = nil
        }
    }

    func unregisterAll() {
        unregisterToggleHotKey()
        unregisterTemporaryEscapeHotKey()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
    }

    fileprivate func handleCarbonHotKeyFired(id: UInt32) {
        if id == Self.toggleHotKeyID {
            onTrigger?()
        } else if id == Self.escapeHotKeyID {
            onTemporaryEscape?()
        }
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

    private func unregisterToggleHotKey() {
        if let existing = toggleHotKeyRef {
            UnregisterEventHotKey(existing)
            toggleHotKeyRef = nil
        }
    }
}
