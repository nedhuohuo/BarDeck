import AppKit
import ApplicationServices
import BarDeckCore
import Foundation
import SwiftUI

/// BarDeck v2.0 `@MainActor` 唯一状态协调器：
/// 统筹免屏录单权限状态机、双 `NSStatusItem` 极简稳定幕布、快速 Layer 25+AX 扫描对账、
/// 原生 `NSPopover` 0ms 应用二级菜单、图标悬停展开/移走自动收起、引导窗与 3 Tab 设置窗。
@MainActor
final class BarDeckController: ObservableObject {
    @Published var permissionSnapshot: PermissionSnapshot
    @Published var operationalMode: OperationalMode
    @Published var preferences: BarDeckPreferences
    @Published var visibleItems: [ScannedMenuBarItem] = []
    @Published var secondaryItems: [ScannedMenuBarItem] = []
    @Published var hiddenItems: [ScannedMenuBarItem] = []
    @Published var appIconsByKey: [String: NSImage] = [:]
    @Published var isSecondaryBarOpen: Bool = false
    /// 与 `statusBarManager.curtainState == .expanded` 保持单一真源同步
    @Published private(set) var isInPlaceExpanded: Bool = false
    /// 显式手工「整理顶部常驻」态（展开幕布且不自动收起，等待用户点「完成并锁定」或关闭设置窗）
    @Published private(set) var isOrganizingTopBar: Bool = false
    /// 整理完成锁定执行态（禁用重复点击「完成并锁定」/「取消」）
    @Published private(set) var isFinishingOrganizeTopBar: Bool = false
    /// 「立即同步」互斥态
    @Published private(set) var isSyncingMenuBar: Bool = false
    @Published var isSpacingSupported: Bool
    @Published var customSpacingValuesSummary: String?
    @Published var showSpacingNoticeBanner: Bool = false
    @Published var spacingFeedbackError: String?
    @Published var logoutFallbackHint: String?
    @Published var promoteToVisibleItem: ScannedMenuBarItem?
    @Published var loginItemError: String?
    @Published var hotkeyRegistrationError: String?
    @Published var resetFeedbackError: String?

    let configStore: ConfigStore
    let spacingManager: SpacingManager
    let loginItemManager: LoginItemManager
    let permissionService: PermissionService
    let scanner: MenuBarScanner
    let statusBarManager: StatusBarManager
    let clickForwarder: ClickForwarder
    let hotkeyService: HotkeyService
    let hoverMonitor: HoverMonitor

    private var persistedConfigs: [MenuBarItemConfig] = []
    private var axElementsByKey: [String: AXUIElement] = [:]
    private var isTerminating = false
    /// 区分当前已打开的 Popover 是由悬停自动展开（移走自动收起）还是用户主动点击/快捷键打开（原生 `.transient`）
    private var openedSecondaryByHover = false

    private var scanTask: Task<Void, Never>?
    private var secondaryRefreshTask: Task<Void, Never>?
    private var organizeFinishTask: Task<Void, Never>?
    private var organizeFinishTaskToken: UInt64 = 0
    private var promoteFinishTask: Task<Void, Never>?
    private var promoteFinishTaskToken: UInt64 = 0
    private var syncMenuBarTask: Task<Void, Never>?
    private var syncMenuBarTaskToken: UInt64 = 0
    private var activeClickForwardTask: Task<Void, Never>?
    private var activeClickForwardTaskToken: UInt64 = 0
    private var logoutCheckTask: Task<Void, Never>?

    private var screenParametersObserver: NSObjectProtocol?
    private var screensDidWakeObserver: NSObjectProtocol?
    private var screenHealDebounceTask: Task<Void, Never>?
    private var appLaunchObserver: NSObjectProtocol?
    private var appTerminateObserver: NSObjectProtocol?
    private var appLifecycleDebounceTask: Task<Void, Never>?

    private var inPlaceCollapseMouseMonitor: Any?
    private var inPlaceCollapseLocalMouseMonitor: Any?
    private var inPlaceCollapseLocalKeyMonitor: Any?

    private lazy var secondaryMenuPopover: SecondaryMenuPopover = {
        let popover = SecondaryMenuPopover()
        popover.onDidClose = { [weak self] in
            self?.handleSecondaryMenuPopoverDidClose()
        }
        return popover
    }()

    private var onboardingWindowController: OnboardingWindowController?
    private var settingsWindowController: SettingsWindowController?

    init(
        configStore: ConfigStore = ConfigStore(),
        spacingManager: SpacingManager = SpacingManager(),
        loginItemManager: LoginItemManager = LoginItemManager(),
        permissionService: PermissionService? = nil,
        scanner: MenuBarScanner? = nil,
        statusBarManager: StatusBarManager? = nil,
        hotkeyService: HotkeyService? = nil,
        hoverMonitor: HoverMonitor? = nil
    ) {
        let resolvedPermissionService = permissionService ?? PermissionService()
        let resolvedScanner = scanner ?? MenuBarScanner()
        let resolvedStatusBarManager = statusBarManager ?? StatusBarManager()
        let resolvedHotkeyService = hotkeyService ?? HotkeyService()
        let resolvedHoverMonitor = hoverMonitor ?? HoverMonitor()

        self.configStore = configStore
        self.spacingManager = spacingManager
        self.loginItemManager = loginItemManager
        self.permissionService = resolvedPermissionService
        self.scanner = resolvedScanner
        self.statusBarManager = resolvedStatusBarManager
        self.clickForwarder = ClickForwarder(scanner: resolvedScanner, permissionService: resolvedPermissionService)
        self.hotkeyService = resolvedHotkeyService
        self.hoverMonitor = resolvedHoverMonitor

        // v2.0 回归 100% 零图片落盘：若存在历史遗留的 icon-cache 目录则安全清理
        Self.cleanupLegacyIconCacheDirectory(relativeTo: configStore.fileURL)

        // 严逻辑 #7：配置文件损坏时自动改名备份为 config.corrupted.json 再回退默认，绝不静默覆盖
        let loadOutcome = configStore.loadOrBackupCorrupted()
        if let backupURL = loadOutcome.corruptedBackupURL {
            NSLog("BarDeck backed up corrupted config.json to %@", backupURL.path)
        }

        var prefs = loadOutcome.document.preferences
        prefs.launchAtLogin = loginItemManager.isEnabled
        let spacingSupported = spacingManager.isSupported
        if spacingSupported {
            prefs.spacingPreset = spacingManager.detectCurrentPreset()
        }

        let snapshot = resolvedPermissionService.currentSnapshot()
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.bardeck.app"
        // 清理历史 com.bardeck.* 与临时 unattributed::wid::* 脏记录
        let cleanedItems = loadOutcome.document.items.filter {
            !SectionReconciler.isDirtyBarDeckConfigKey($0.itemKey, ownBundleID: ownBundleID)
                && !SectionReconciler.isEphemeralUnattributedKey($0.itemKey)
        }
        self.preferences = prefs
        self.persistedConfigs = cleanedItems
        self.permissionSnapshot = snapshot
        self.operationalMode = snapshot.operationalMode
        self.isSpacingSupported = spacingSupported
        self.customSpacingValuesSummary = Self.formatCustomSpacingSummary(
            preset: prefs.spacingPreset,
            manager: spacingManager
        )

        bindServiceCallbacks()
        if cleanedItems.count != loadOutcome.document.items.count {
            saveConfigSilently()
        }
    }

    // MARK: - 生命周期启动与安全退出

    func start() {
        syncPermissionsAndRuntimeState()
        installSystemEnvironmentObservers()

        if let hotkey = preferences.toggleHotkey {
            let registered = hotkeyService.register(combo: hotkey)
            if !registered {
                hotkeyRegistrationError = "全局快捷键 \(hotkey.displayString) 注册冲突，请重新录制。"
            }
        }
        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode == .full)

        if operationalMode == .blockedOnboarding || !preferences.hasCompletedOnboarding {
            openOnboardingWindow()
        } else {
            refreshMenuBarScan()
        }
    }

    /// 退出前强制同步取消全部在途任务、释放全部分隔符与后台监听（AC-13 安全红线）
    func prepareForTermination() {
        isTerminating = true

        scanTask?.cancel()
        scanTask = nil
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        screenHealDebounceTask?.cancel()
        screenHealDebounceTask = nil
        appLifecycleDebounceTask?.cancel()
        appLifecycleDebounceTask = nil
        isOrganizingTopBar = false
        isFinishingOrganizeTopBar = false
        isSyncingMenuBar = false
        openedSecondaryByHover = false
        cancelActiveClickForwardTask()
        logoutCheckTask?.cancel()
        logoutCheckTask = nil

        removeSystemEnvironmentObservers()
        permissionService.stopOnboardingPolling()
        removeInPlaceAutoCollapseMonitors()
        hoverMonitor.stopMonitoring()
        hotkeyService.unregisterAll()
        secondaryMenuPopover.teardown()
        isSecondaryBarOpen = false
        promoteToVisibleItem = nil
        statusBarManager.teardownAllAndRestoreMenuBar()
        syncInPlaceExpandedFlag()
    }

    func requestQuitApplication() {
        prepareForTermination()
        NSApp.terminate(nil)
    }

    // MARK: - 单权限状态机与实时同步

    func syncPermissionsAndRuntimeState() {
        guard !isTerminating else { return }

        let snapshot = permissionService.currentSnapshot()
        let previousMode = operationalMode
        permissionSnapshot = snapshot
        operationalMode = snapshot.operationalMode

        // 撤销辅助功能时必须彻底关闭 Popover、移除原位展开监听、递增 token 并取消在途异步任务
        if operationalMode == .blockedOnboarding {
            cancelActiveClickForwardTask()
            organizeFinishTaskToken &+= 1
            organizeFinishTask?.cancel()
            organizeFinishTask = nil
            promoteFinishTaskToken &+= 1
            promoteFinishTask?.cancel()
            promoteFinishTask = nil
            syncMenuBarTaskToken &+= 1
            syncMenuBarTask?.cancel()
            syncMenuBarTask = nil
            screenHealDebounceTask?.cancel()
            screenHealDebounceTask = nil
            isOrganizingTopBar = false
            isFinishingOrganizeTopBar = false
            isSyncingMenuBar = false
            promoteToVisibleItem = nil
            closeSecondaryBar(animated: false)
            removeInPlaceAutoCollapseMonitors()
        }

        statusBarManager.configure(
            mode: operationalMode,
            iconStyle: preferences.triggerIconStyle,
            isSecondaryBarOpen: isSecondaryBarOpen
        )
        syncInPlaceExpandedFlag()

        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode == .full)

        if previousMode == .blockedOnboarding && operationalMode == .full {
            refreshMenuBarScan()
        }
    }

    func handleSystemWake() {
        syncPermissionsAndRuntimeState()
        scheduleScreenWakeCurtainHeal()
    }

    // MARK: - 核心触发入口（左键 / 快捷键 / 悬停）

    func handlePrimaryToggle() {
        guard !isTerminating else { return }
        syncPermissionsAndRuntimeState()

        // 若正处于「整理顶部常驻」态，忽略常规呼出切换，由用户点「完成并锁定」结束整理
        if isOrganizingTopBar {
            return
        }

        cancelActiveClickForwardTask()
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil

        // 若「移到顶部常驻」引导浮层正处于打开态，先同步关闭并归位幕布
        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }

        switch operationalMode {
        case .blockedOnboarding:
            openOnboardingWindow()
        case .full:
            if isSecondaryBarOpen || secondaryMenuPopover.isShown {
                closeSecondaryBar()
            } else {
                openSecondaryBar(openedByHover: false)
            }
        }
    }

    func toggleInPlaceExpand() {
        guard !isTerminating, !isOrganizingTopBar else { return }
        syncPermissionsAndRuntimeState()
        guard operationalMode == .full else {
            openOnboardingWindow()
            return
        }

        cancelActiveClickForwardTask()
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil

        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }

        closeSecondaryBar(animated: false)

        if statusBarManager.curtainState == .expanded {
            collapseInPlaceExpand()
        } else {
            enterInPlaceExpand(installAutoCollapse: true)
        }
    }

    private func enterInPlaceExpand(installAutoCollapse: Bool) {
        guard !isTerminating else { return }
        if installAutoCollapse {
            installInPlaceAutoCollapseMonitors()
        }
        setCurtainStateAndSync(.expanded)
    }

    /// 100% 同步收起原位展开（零异步任务、零自锁竞态）
    private func collapseInPlaceExpand() {
        removeInPlaceAutoCollapseMonitors()
        setCurtainStateAndSync(.collapsed)
    }

    private func setCurtainStateAndSync(_ state: CurtainPhysicalState) {
        guard !isTerminating else { return }
        statusBarManager.setCurtainState(state)
        syncInPlaceExpandedFlag()
    }

    private func syncInPlaceExpandedFlag() {
        isInPlaceExpanded = (statusBarManager.curtainState == .expanded)
    }

    // MARK: - 状态栏快速扫描与 SSOT 对账

    func refreshMenuBarScan() {
        guard !isTerminating else { return }
        scanTask?.cancel()

        scanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMenuBarScanAsync()
        }
    }

    private func performMenuBarScanAsync(skipCurtainSnapCheck: Bool = false) async {
        guard !isTerminating, !Task.isCancelled else { return }
        syncPermissionsAndRuntimeState()

        // 严逻辑 #6：若启动首帧窗口尚未完成布局，短暂等待一次布局 tick 后再查真实坐标；仍取不到则 no-op 跳过
        if statusBarManager.triggerMinXInCG() == nil {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard !isTerminating, !Task.isCancelled else { return }
        }
        guard statusBarManager.triggerMinXInCG() != nil else {
            return
        }

        // 每次扫描同步核验隐藏幕布是否紧贴 triggerItem 紧左侧（AC-15 插队自愈）
        if !skipCurtainSnapCheck && !isOrganizingTopBar {
            statusBarManager.ensureCurtainSnappedLeftOfTrigger()
        }

        let ownWindowIDsBefore = statusBarManager.ownWindowIDs()
        let ownFramesBefore = statusBarManager.ownStatusItemFramesInCG()
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.bardeck.app"
        let activeTriggerFrame = statusBarManager.triggerWindowFrameInAppKit()
        let activeScreenFrame: CGRect? = activeTriggerFrame.flatMap {
            permissionService.screen(forMenuBarWindowFrame: $0)?.frame
        }

        let scanOutput = await scanner.scanAsync(
            accessibilityTrusted: permissionSnapshot.accessibilityTrusted,
            activeTriggerFrame: activeTriggerFrame,
            activeScreenFrame: activeScreenFrame,
            ownWindowIDs: ownWindowIDsBefore,
            ownFramesInCG: ownFramesBefore,
            ownBundleID: ownBundleID
        )
        guard !isTerminating, !Task.isCancelled else { return }

        // 多屏统一真相源：reconcile 必须使用主屏基准 primaryTriggerMinX
        guard let primaryTriggerMinX = scanOutput.primaryTriggerMinX else {
            return
        }
        let ownWindowIDs = ownWindowIDsBefore.union(statusBarManager.ownWindowIDs())
        let ownFramesInCG = ownFramesBefore + statusBarManager.ownStatusItemFramesInCG()
        let reconciled = SectionReconciler.reconcile(
            scanned: scanOutput.items,
            persisted: persistedConfigs,
            triggerMinX: primaryTriggerMinX,
            ownWindowIDs: ownWindowIDs,
            ownBundleID: ownBundleID,
            ownFramesInCG: ownFramesInCG,
            ownPID: Int32(getpid())
        )

        axElementsByKey = scanOutput.axElementsByKey
        appIconsByKey = scanOutput.appIconsByKey
        visibleItems = reconciled.visibleItems
        secondaryItems = reconciled.secondaryItems
        hiddenItems = reconciled.hiddenItems
        persistedConfigs = reconciled.updatedPersistedConfigs
        saveConfigSilently()
    }

    // MARK: - 原生 NSPopover 0ms 瞬开、显式整理与立即同步

    /// 0ms 瞬开原生 `NSPopover` 应用二级菜单，随后后台异步轻量扫描并原地静默刷新未读数与列表
    func openSecondaryBar(openedByHover: Bool = false) {
        guard !isTerminating, !isOrganizingTopBar else { return }
        guard operationalMode == .full else {
            openOnboardingWindow()
            return
        }

        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }
        if isInPlaceExpanded {
            collapseInPlaceExpand()
        }

        guard let triggerButton = statusBarManager.triggerButton else {
            return
        }

        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil

        // 仅在原生 Popover 确认成功弹出后才提交打开态、注册临时 Esc 热键与启动后台刷新，杜绝假打开与全局 Esc 劫持
        let initialContent = makeSecondaryPopoverContent()
        guard secondaryMenuPopover.show(
            relativeTo: triggerButton,
            rootView: initialContent.view,
            contentSize: initialContent.size
        ) else {
            return
        }

        openedSecondaryByHover = openedByHover
        isSecondaryBarOpen = true
        statusBarManager.updateSecondaryBarOpenState(true)
        hotkeyService.registerTemporaryEscapeHotKey { [weak self] in
            self?.closeSecondaryBar()
        }

        let signatureBeforeScan = secondaryPopoverRenderSignature()
        secondaryRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMenuBarScanAsync(skipCurtainSnapCheck: true)
            guard !self.isTerminating,
                  !Task.isCancelled,
                  self.isSecondaryBarOpen,
                  self.secondaryMenuPopover.isShown else {
                return
            }
            if self.secondaryPopoverRenderSignature() != signatureBeforeScan {
                self.updateSecondaryMenuPopoverIfShown()
            }
        }
    }

    func closeSecondaryBar(animated: Bool = true) {
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        openedSecondaryByHover = false
        hoverMonitor.suppressReopenUntilCursorLeavesTrigger()

        if isSecondaryBarOpen || secondaryMenuPopover.isShown {
            isSecondaryBarOpen = false
            secondaryMenuPopover.close(animated: animated)
            statusBarManager.updateSecondaryBarOpenState(false)
        }

        if !isInPlaceExpanded {
            hotkeyService.unregisterTemporaryEscapeHotKey()
        }
    }

    private func handleSecondaryMenuPopoverDidClose() {
        // 防止快速关闭再重开时陈旧的淡出回调误清新建打开态与新 Esc 热键
        guard !secondaryMenuPopover.isShown else {
            return
        }
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        openedSecondaryByHover = false
        hoverMonitor.suppressReopenUntilCursorLeavesTrigger()

        if isSecondaryBarOpen {
            isSecondaryBarOpen = false
            statusBarManager.updateSecondaryBarOpenState(false)
        }
        if !isInPlaceExpanded {
            hotkeyService.unregisterTemporaryEscapeHotKey()
        }
    }

    /// 显式进入「整理顶部常驻」模式：置互斥状态、取消在途任务并展开幕布（不挂自动收起监听）
    func beginOrganizeTopBar() {
        guard !isTerminating, operationalMode == .full, !isOrganizingTopBar else {
            return
        }
        isOrganizingTopBar = true
        isFinishingOrganizeTopBar = false
        promoteToVisibleItem = nil

        cancelActiveClickForwardTask()
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil
        closeSecondaryBar(animated: false)
        removeInPlaceAutoCollapseMonitors()
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        isSyncingMenuBar = false
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        setCurtainStateAndSync(.expanded)
    }

    /// 完成显式顶部整理：快速扫描 + 同步 `collapseAndSnapCurtain()` 强制 0pt 吸合校验（秒级完成，绝不反复拆合幕布）
    func finishOrganizeTopBar() {
        guard isOrganizingTopBar, !isFinishingOrganizeTopBar, !isTerminating, organizeFinishTask == nil else {
            return
        }
        isFinishingOrganizeTopBar = true
        organizeFinishTaskToken &+= 1
        let myToken = organizeFinishTaskToken
        organizeFinishTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didSnapCurtain = false
            defer {
                if self.organizeFinishTaskToken == myToken {
                    self.organizeFinishTask = nil
                    self.isFinishingOrganizeTopBar = false
                    self.isOrganizingTopBar = false
                    if !didSnapCurtain,
                       !self.isTerminating,
                       self.operationalMode == .full,
                       self.promoteToVisibleItem == nil,
                       self.inPlaceCollapseMouseMonitor == nil,
                       self.statusBarManager.curtainState == .expanded {
                        self.statusBarManager.collapseAndSnapCurtain()
                        self.syncInPlaceExpandedFlag()
                    }
                }
            }

            await self.performMenuBarScanAsync(skipCurtainSnapCheck: true)
            guard !self.isTerminating, !Task.isCancelled, self.organizeFinishTaskToken == myToken else { return }

            self.isOrganizingTopBar = false
            self.isFinishingOrganizeTopBar = false
            if self.operationalMode == .full {
                self.statusBarManager.collapseAndSnapCurtain()
                self.syncInPlaceExpandedFlag()
                didSnapCurtain = true
            }
            self.saveConfigSilently()
        }
    }

    /// 取消显式顶部整理：退出整理态并同步收起幕布
    func cancelOrganizeTopBar() {
        guard !isFinishingOrganizeTopBar else { return }
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        isOrganizingTopBar = false
        if !isTerminating && operationalMode == .full {
            collapseInPlaceExpand()
        }
    }

    /// 「立即同步」：整理态下直接完成并锁定；常规态下快速扫描 + 幕布 0pt 吸合校验（绝不反复拆合幕布），若 Popover 打开则原地刷新
    func syncMenuBarNow() {
        guard !isTerminating else { return }
        if isOrganizingTopBar {
            finishOrganizeTopBar()
            return
        }
        guard !isSyncingMenuBar else { return }

        isSyncingMenuBar = true
        updateSecondaryMenuPopoverIfShown()

        syncMenuBarTaskToken &+= 1
        let myToken = syncMenuBarTaskToken
        syncMenuBarTask?.cancel()
        syncMenuBarTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.syncMenuBarTaskToken == myToken {
                    self.syncMenuBarTask = nil
                    self.isSyncingMenuBar = false
                    self.updateSecondaryMenuPopoverIfShown()
                }
            }

            self.syncPermissionsAndRuntimeState()
            guard !self.isTerminating, !Task.isCancelled, self.syncMenuBarTaskToken == myToken else { return }

            await self.performMenuBarScanAsync(skipCurtainSnapCheck: self.isInPlaceExpanded)
            guard !self.isTerminating, !Task.isCancelled, self.syncMenuBarTaskToken == myToken else { return }

            if self.operationalMode == .full && !self.isInPlaceExpanded && !self.isOrganizingTopBar {
                self.statusBarManager.ensureCurtainSnappedLeftOfTrigger(resetRetryBudget: true)
                self.syncInPlaceExpandedFlag()
            }
            self.updateSecondaryMenuPopoverIfShown()
        }
    }

    // MARK: - 系统环境监听（屏幕唤醒/分屏自愈吸合 + 应用启停刷新）

    private func installSystemEnvironmentObservers() {
        removeSystemEnvironmentObservers()

        // 屏幕参数变化与屏幕唤醒自愈吸合（防抖 500ms）
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleScreenWakeCurtainHeal()
            }
        }

        let wsCenter = NSWorkspace.shared.notificationCenter
        screensDidWakeObserver = wsCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleScreenWakeCurtainHeal()
            }
        }

        // 监听第三方应用启动/退出（1.0s 防抖触发轻量扫描刷新）
        appLaunchObserver = wsCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleAppLifecycleScan()
            }
        }
        appTerminateObserver = wsCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleAppLifecycleScan()
            }
        }
    }

    private func removeSystemEnvironmentObservers() {
        if let observer = screenParametersObserver {
            NotificationCenter.default.removeObserver(observer)
            screenParametersObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = screensDidWakeObserver {
            wsCenter.removeObserver(observer)
            screensDidWakeObserver = nil
        }
        if let observer = appLaunchObserver {
            wsCenter.removeObserver(observer)
            appLaunchObserver = nil
        }
        if let observer = appTerminateObserver {
            wsCenter.removeObserver(observer)
            appTerminateObserver = nil
        }
    }

    /// 屏幕唤醒/分屏切换后防抖 500ms 核验幕布 0pt 吸合，防止 Control Center 重置露出全部图标
    private func scheduleScreenWakeCurtainHeal() {
        guard !isTerminating else { return }
        screenHealDebounceTask?.cancel()
        screenHealDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 500_000_000)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isTerminating,
                  self.operationalMode == .full,
                  !self.isOrganizingTopBar,
                  !self.isInPlaceExpanded,
                  self.promoteToVisibleItem == nil else {
                return
            }
            self.statusBarManager.ensureCurtainSnappedLeftOfTrigger(resetRetryBudget: true)
        }
    }

    private func scheduleAppLifecycleScan() {
        guard !isTerminating,
              preferences.hasCompletedOnboarding,
              operationalMode == .full,
              !isSecondaryBarOpen,
              !isInPlaceExpanded,
              !isOrganizingTopBar,
              !isSyncingMenuBar,
              promoteToVisibleItem == nil,
              activeClickForwardTask == nil else {
            return
        }

        appLifecycleDebounceTask?.cancel()
        appLifecycleDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_000_000_000)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  !self.isTerminating,
                  self.preferences.hasCompletedOnboarding,
                  self.operationalMode == .full,
                  !self.isSecondaryBarOpen,
                  !self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  !self.isSyncingMenuBar,
                  self.promoteToVisibleItem == nil,
                  self.activeClickForwardTask == nil else {
                return
            }
            self.refreshMenuBarScan()
        }
    }

    // MARK: - Popover 视图组装与分层点击转发

    private func updateSecondaryMenuPopoverIfShown() {
        guard !isTerminating, isSecondaryBarOpen, secondaryMenuPopover.isShown else {
            return
        }
        let content = makeSecondaryPopoverContent()
        secondaryMenuPopover.updateIfShown(rootView: content.view, contentSize: content.size)
    }

    private func makeSecondaryPopoverContent() -> (view: AnyView, size: NSSize) {
        let displayItems: [SecondaryBarDisplayItem] = secondaryItems.map { item in
            SecondaryBarDisplayItem(
                item: item,
                appIcon: appIconsByKey[item.itemKey]
            )
        }
        let view = SecondaryBarView(
            items: displayItems,
            isSyncing: isSyncingMenuBar,
            onItemClick: { [weak self] item, kind in
                self?.handleSecondaryItemClick(item: item, kind: kind)
            },
            onInPlaceExpand: { [weak self] in
                self?.closeSecondaryBar(animated: false)
                self?.enterInPlaceExpand(installAutoCollapse: true)
            },
            onSyncNow: { [weak self] in
                self?.syncMenuBarNow()
            },
            onOpenSettings: { [weak self] in
                self?.closeSecondaryBar(animated: false)
                self?.openSettingsWindow(tab: .grouping)
            }
        )
        let size = SecondaryMenuPopoverSizing.contentSize(itemCount: displayItems.count)
        return (AnyView(view), size)
    }

    private func secondaryPopoverRenderSignature() -> [String] {
        secondaryItems.map { item in
            let hasIcon = appIconsByKey[item.itemKey] != nil ? "1" : "0"
            return "\(item.itemKey)|\(item.windowID)|\(item.appName)|\(item.axTitle ?? "")|\(hasIcon)"
        }
    }

    /// 分层点击转发（优先按 itemKey 取最新在线项拿到实时 windowID/bounds，带 token 防竞态）
    private func handleSecondaryItemClick(item: ScannedMenuBarItem, kind: SecondaryClickKind) {
        guard !isTerminating, activeClickForwardTask == nil else {
            return
        }
        guard let geometry = currentActiveGeometry() else {
            return
        }
        let liveItem = secondaryItems.first(where: { $0.itemKey == item.itemKey }) ?? item
        let axElement = axElementsByKey[liveItem.itemKey]

        activeClickForwardTaskToken &+= 1
        let myToken = activeClickForwardTaskToken
        activeClickForwardTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.activeClickForwardTaskToken == myToken {
                    self.activeClickForwardTask = nil
                }
            }

            let outcome = await self.clickForwarder.forwardClick(
                item: liveItem,
                axElement: axElement,
                kind: kind,
                geometry: geometry,
                beforeVisibleExpand: { [weak self] in
                    self?.closeSecondaryBar(animated: false)
                },
                expandCurtain: { [weak self] in
                    guard let self, !self.isTerminating, self.activeClickForwardTaskToken == myToken else { return }
                    self.setCurtainStateAndSync(.expanded)
                }
            )

            guard !self.isTerminating, !Task.isCancelled, self.activeClickForwardTaskToken == myToken else { return }

            switch outcome {
            case .axPressSucceeded:
                self.closeSecondaryBar(animated: false)
            case .forwardedInVisibleZone, .fellBackToInPlaceExpand:
                self.installInPlaceAutoCollapseMonitors()
            case .cancelled:
                break
            }
        }
    }

    private func cancelActiveClickForwardTask() {
        activeClickForwardTaskToken &+= 1
        activeClickForwardTask?.cancel()
        activeClickForwardTask = nil
    }

    // MARK: - 设置页 0ms 逻辑分组、调序与「移到顶部常驻」引导

    func moveItem(itemKey: String, to targetSection: MenuBarSection, at targetIndex: Int? = nil) {
        guard !isTerminating else { return }
        if targetSection == .visible {
            if let found = (secondaryItems + hiddenItems).first(where: { $0.itemKey == itemKey }) {
                beginPromoteToVisible(item: found)
            }
            return
        }

        let result = SectionReconciler.moveItem(
            itemKey: itemKey,
            to: targetSection,
            at: targetIndex,
            in: persistedConfigs
        )
        applyMutationResult(result)
    }

    func nudgeItem(itemKey: String, offset: Int) {
        guard !isTerminating else { return }
        let result = SectionReconciler.nudgeItem(itemKey: itemKey, offset: offset, in: persistedConfigs)
        applyMutationResult(result)
    }

    func beginPromoteToVisible(item: ScannedMenuBarItem) {
        guard !isTerminating, operationalMode == .full, !isOrganizingTopBar, !item.isSystemLocked else {
            return
        }
        cancelActiveClickForwardTask()
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil
        promoteToVisibleItem = item
        closeSecondaryBar(animated: false)
        removeInPlaceAutoCollapseMonitors()
        setCurtainStateAndSync(.expanded)
    }

    /// 完成「移到顶部常驻」：展开态先扫描同步最新坐标，再同步 `collapseAndSnapCurtain()` 强制 0pt 吸合防重建闪烁
    func finishPromoteToVisible() {
        promoteToVisibleItem = nil
        promoteFinishTaskToken &+= 1
        let myToken = promoteFinishTaskToken
        promoteFinishTask?.cancel()
        promoteFinishTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didSnapCurtain = false
            defer {
                if self.promoteFinishTaskToken == myToken {
                    self.promoteFinishTask = nil
                    if !didSnapCurtain,
                       !self.isTerminating,
                       self.operationalMode == .full,
                       !self.isOrganizingTopBar,
                       self.promoteToVisibleItem == nil,
                       self.inPlaceCollapseMouseMonitor == nil,
                       self.statusBarManager.curtainState == .expanded {
                        self.statusBarManager.collapseAndSnapCurtain()
                        self.syncInPlaceExpandedFlag()
                    }
                }
            }

            await self.performMenuBarScanAsync(skipCurtainSnapCheck: true)
            guard !self.isTerminating, !Task.isCancelled, self.promoteFinishTaskToken == myToken else { return }

            if self.operationalMode == .full && !self.isOrganizingTopBar {
                self.statusBarManager.collapseAndSnapCurtain()
                self.syncInPlaceExpandedFlag()
                didSnapCurtain = true
            }
            self.saveConfigSilently()
        }
    }

    func cancelPromoteToVisible() {
        promoteToVisibleItem = nil
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil
        if statusBarManager.curtainState == .expanded {
            collapseInPlaceExpand()
        }
    }

    /// 供 `.sheet(item:onDismiss:)` 调用：仅在 `promoteToVisibleItem != nil`（如 Esc 隐式关闭）且无在途点击转发/整理态时兜底收起幕布
    func handlePromoteSheetDismissed() {
        guard promoteToVisibleItem != nil else {
            return
        }
        promoteToVisibleItem = nil
        if !isOrganizingTopBar
            && activeClickForwardTask == nil
            && statusBarManager.curtainState == .expanded
            && inPlaceCollapseMouseMonitor == nil {
            collapseInPlaceExpand()
        }
    }

    private func applyMutationResult(_ result: Result<[MenuBarItemConfig], SectionMutationError>) {
        guard case .success(let updatedConfigs) = result else {
            return
        }
        persistedConfigs = updatedConfigs
        saveConfigSilently()

        let allOnlineByKey = Dictionary(
            uniqueKeysWithValues: (visibleItems + secondaryItems + hiddenItems).map { ($0.itemKey, $0) }
        )

        let newSecondary = updatedConfigs
            .filter { $0.section == .secondary }
            .sorted { $0.orderIndex < $1.orderIndex }
            .compactMap { allOnlineByKey[$0.itemKey] }

        let newHidden = updatedConfigs
            .filter { $0.section == .hidden }
            .sorted { $0.orderIndex < $1.orderIndex }
            .compactMap { allOnlineByKey[$0.itemKey] }

        secondaryItems = newSecondary
        hiddenItems = newHidden

        updateSecondaryMenuPopoverIfShown()
    }

    // MARK: - 偏好设置操作

    func setLaunchAtLogin(_ enabled: Bool) {
        loginItemError = nil
        do {
            try loginItemManager.setEnabled(enabled)
            preferences.launchAtLogin = enabled
            saveConfigSilently()
        } catch {
            NSLog("BarDeck failed to toggle login item: %@", "\(error)")
            preferences.launchAtLogin = loginItemManager.isEnabled
            loginItemError = "无法更新登录项设置（\(error.localizedDescription)）"
        }
    }

    func setToggleHotkey(_ combo: HotkeyCombo?) {
        hotkeyRegistrationError = nil
        let didRegister = hotkeyService.register(combo: combo)
        if !didRegister, let combo {
            hotkeyRegistrationError = "快捷键 \(combo.displayString) 已被系统或其他应用占用，请更换组合键。"
            _ = hotkeyService.register(combo: preferences.toggleHotkey)
            return
        }
        preferences.toggleHotkey = combo
        saveConfigSilently()
    }

    func setHoverToExpand(_ enabled: Bool) {
        preferences.hoverToExpand = enabled
        hoverMonitor.setEnabled(enabled && operationalMode == .full)
        saveConfigSilently()
    }

    func setTriggerIconStyle(_ style: TriggerIconStyle) {
        preferences.triggerIconStyle = style
        statusBarManager.configure(
            mode: operationalMode,
            iconStyle: style,
            isSecondaryBarOpen: isSecondaryBarOpen
        )
        syncInPlaceExpandedFlag()
        saveConfigSilently()
    }

    func dismissAutoHideNotice() {
        preferences.autoHideNoticeDismissed = true
        saveConfigSilently()
    }

    func setLastSelectedSettingsTab(_ tab: SettingsTabID) {
        guard preferences.lastSelectedTab != tab else { return }
        preferences.lastSelectedTab = tab
        saveConfigSilently()
    }

    func applySpacingPreset(_ preset: SpacingPreset) {
        spacingFeedbackError = nil
        logoutFallbackHint = nil
        do {
            try spacingManager.apply(preset: preset)
            preferences.spacingPreset = preset
            customSpacingValuesSummary = Self.formatCustomSpacingSummary(preset: preset, manager: spacingManager)
            showSpacingNoticeBanner = true
            saveConfigSilently()
        } catch SpacingManagerError.unsupportedOSVersion {
            isSpacingSupported = false
        } catch {
            spacingFeedbackError = "写入系统间距偏好失败，请稍后重试。"
        }
    }

    func restoreDefaultSpacing() {
        applySpacingPreset(.systemDefault)
    }

    func dismissSpacingNoticeBanner() {
        showSpacingNoticeBanner = false
        logoutFallbackHint = nil
        logoutCheckTask?.cancel()
        logoutCheckTask = nil
    }

    /// 注销二次确认后执行：仅先展开幕布还原图标，再经辅助功能发送 `⇧⌘Q`，绝不提前移除 `triggerItem`
    func executeGracefulLogoutAfterConfirmation() {
        logoutFallbackHint = nil
        logoutCheckTask?.cancel()

        closeSecondaryBar(animated: false)
        if operationalMode == .full {
            setCurtainStateAndSync(.expanded)
        }

        let posted = clickForwarder.triggerGracefulLogoutViaAccessibility()
        if !posted {
            logoutFallbackHint = "未能自动唤起系统注销确认窗口，请前往左上角  菜单点击“退出登录”。"
            return
        }

        logoutCheckTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 1_200_000_000)
            } catch {
                return
            }
            guard let self, !self.isTerminating else { return }
            self.logoutFallbackHint = "若系统未弹出注销确认窗口，请前往左上角  菜单点击“退出登录”。"
        }
    }

    /// 重置所有配置：收起 Popover 与原位展开，清除 config.json 并恢复系统默认间距
    func resetAllConfiguration() {
        resetFeedbackError = nil

        promoteToVisibleItem = nil
        cancelActiveClickForwardTask()
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        promoteFinishTaskToken &+= 1
        promoteFinishTask?.cancel()
        promoteFinishTask = nil
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        isOrganizingTopBar = false
        isFinishingOrganizeTopBar = false
        isSyncingMenuBar = false
        closeSecondaryBar(animated: false)
        if isInPlaceExpanded {
            collapseInPlaceExpand()
        }

        var errors: [String] = []
        do {
            let defaultsDoc = try configStore.resetAll()
            persistedConfigs = defaultsDoc.items
            preferences = defaultsDoc.preferences
            preferences.hasCompletedOnboarding = (operationalMode == .full)
        } catch {
            NSLog("BarDeck resetAllConfiguration configStore error: %@", "\(error)")
            errors.append("配置文件清理失败（\(error.localizedDescription)）")
        }

        hotkeyService.register(combo: nil)
        hotkeyRegistrationError = nil
        hoverMonitor.setEnabled(false)

        if loginItemManager.isEnabled {
            do {
                try loginItemManager.setEnabled(false)
            } catch {
                NSLog("BarDeck resetAllConfiguration loginItem error: %@", "\(error)")
                errors.append("登录项关闭失败（\(error.localizedDescription)）")
            }
        }
        preferences.launchAtLogin = loginItemManager.isEnabled

        if spacingManager.isSupported {
            do {
                try spacingManager.restoreSystemDefault()
                preferences.spacingPreset = .systemDefault
                customSpacingValuesSummary = nil
            } catch {
                NSLog("BarDeck resetAllConfiguration spacing error: %@", "\(error)")
                preferences.spacingPreset = spacingManager.detectCurrentPreset()
                customSpacingValuesSummary = Self.formatCustomSpacingSummary(
                    preset: preferences.spacingPreset,
                    manager: spacingManager
                )
                errors.append("系统间距恢复默认失败")
            }
        }

        showSpacingNoticeBanner = false
        spacingFeedbackError = nil
        logoutFallbackHint = nil
        if !errors.isEmpty {
            resetFeedbackError = errors.joined(separator: "；")
        }

        statusBarManager.configure(
            mode: operationalMode,
            iconStyle: preferences.triggerIconStyle,
            isSecondaryBarOpen: false
        )
        syncInPlaceExpandedFlag()
        refreshMenuBarScan()
    }

    // MARK: - 引导窗与设置窗调度

    func openOnboardingWindow() {
        if onboardingWindowController == nil {
            onboardingWindowController = OnboardingWindowController(controller: self)
        }
        onboardingWindowController?.present()
        permissionService.startOnboardingPolling { [weak self] _ in
            self?.syncPermissionsAndRuntimeState()
        }
    }

    func handleOnboardingWindowClosed() {
        permissionService.stopOnboardingPolling()
    }

    func completeOnboarding(enableLaunchAtLogin: Bool, openSettingsAfter: Bool) {
        permissionService.stopOnboardingPolling()
        preferences.hasCompletedOnboarding = true
        if enableLaunchAtLogin {
            setLaunchAtLogin(true)
        }
        saveConfigSilently()
        onboardingWindowController?.close()
        syncPermissionsAndRuntimeState()
        if openSettingsAfter {
            openSettingsWindow(tab: .grouping)
        } else {
            refreshMenuBarScan()
        }
    }

    func openSettingsWindow(tab: SettingsTabID? = nil) {
        closeSecondaryBar(animated: false)
        syncPermissionsAndRuntimeState()

        if let targetTab = tab {
            setLastSelectedSettingsTab(targetTab)
        }
        if settingsWindowController == nil {
            settingsWindowController = SettingsWindowController(controller: self)
        }
        settingsWindowController?.present(selectedTab: preferences.lastSelectedTab)
        refreshMenuBarScan()
    }

    func handleSettingsWindowClosed() {
        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }
    }

    // MARK: - 内部绑定与辅助方法

    private func bindServiceCallbacks() {
        statusBarManager.onLeftClick = { [weak self] in
            guard let self else { return }
            // 仅拦截同一 `.leftMouseDown` 刚触发 `.transient` 关闭 Popover 时的重复重开，绝不阻断全局快捷键
            if self.secondaryMenuPopover.consumeDidDismissOnCurrentLeftMouseDown() {
                self.hoverMonitor.suppressReopenUntilCursorLeavesTrigger()
                return
            }
            self.handlePrimaryToggle()
        }
        statusBarManager.onToggleInPlaceExpand = { [weak self] in
            self?.toggleInPlaceExpand()
        }
        statusBarManager.onOpenSettings = { [weak self] in
            self?.openSettingsWindow(tab: nil)
        }
        statusBarManager.onQuitRequested = { [weak self] in
            self?.requestQuitApplication()
        }

        hotkeyService.onTrigger = { [weak self] in
            self?.handlePrimaryToggle()
        }

        hoverMonitor.triggerWindowFrameProvider = { [weak self] in
            self?.statusBarManager.triggerWindowFrameInAppKit()
        }
        hoverMonitor.popoverWindowFrameProvider = { [weak self] in
            self?.secondaryMenuPopover.popoverWindowScreenFrame
        }
        hoverMonitor.isPopoverOpenProvider = { [weak self] in
            guard let self else { return false }
            return self.isSecondaryBarOpen || self.secondaryMenuPopover.isShown
        }
        hoverMonitor.wasOpenedByHoverProvider = { [weak self] in
            self?.openedSecondaryByHover ?? false
        }
        hoverMonitor.onHoverOpen = { [weak self] in
            guard let self,
                  !self.isTerminating,
                  self.operationalMode == .full,
                  !self.isSecondaryBarOpen,
                  !self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil else {
                return
            }
            self.openSecondaryBar(openedByHover: true)
        }
        hoverMonitor.onHoverClose = { [weak self] in
            guard let self,
                  !self.isTerminating,
                  self.isSecondaryBarOpen,
                  self.openedSecondaryByHover else {
                return
            }
            self.closeSecondaryBar()
        }
    }

    private func currentActiveGeometry() -> ScreenMenuBarGeometry? {
        if let triggerFrame = statusBarManager.triggerWindowFrameInAppKit(),
           let screen = permissionService.screen(forMenuBarWindowFrame: triggerFrame) {
            return permissionService.readScreenGeometry(for: screen)
        }
        return permissionService.readScreenGeometry()
    }

    /// 原位展开 / Tier 2 自动收起监听（零全局 `.keyDown`，使用临时 Carbon `Esc` 热键 + 本地 `.keyDown`）
    private func installInPlaceAutoCollapseMonitors() {
        removeInPlaceAutoCollapseMonitors()

        inPlaceCollapseMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseUp, .rightMouseUp]
        ) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                self?.handleGlobalMouseUpDuringInPlaceExpand(at: point)
            }
        }

        inPlaceCollapseLocalMouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseUp, .rightMouseUp]
        ) { [weak self] event in
            guard let self,
                  !self.isTerminating,
                  self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil else {
                return event
            }
            let point = NSEvent.mouseLocation
            if let triggerFrame = self.statusBarManager.triggerWindowFrameInAppKit(),
               triggerFrame.insetBy(dx: -2, dy: -2).contains(point) {
                return event
            }
            self.collapseInPlaceExpand()
            return event
        }

        inPlaceCollapseLocalKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil else {
                return event
            }
            if event.keyCode == 53 {
                self.collapseInPlaceExpand()
                return nil
            }
            return event
        }

        hotkeyService.registerTemporaryEscapeHotKey { [weak self] in
            guard let self,
                  self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil else {
                return
            }
            self.collapseInPlaceExpand()
        }
    }

    private func handleGlobalMouseUpDuringInPlaceExpand(at appKitPoint: CGPoint) {
        guard !isTerminating, isInPlaceExpanded, !isOrganizingTopBar, promoteToVisibleItem == nil else {
            return
        }

        if let clickedScreen = permissionService.screen(containingAppKitPoint: appKitPoint),
           let clickedGeo = permissionService.readScreenGeometry(for: clickedScreen) {
            let menuBarBottom = Double(clickedScreen.frame.maxY) - clickedGeo.menuBarHeight
            if Double(appKitPoint.y) >= menuBarBottom && Double(appKitPoint.y) <= Double(clickedScreen.frame.maxY) {
                return
            }
        }

        if clickForwarder.isPointInsideThirdPartyPopupWindow(appKitPoint: appKitPoint) {
            return
        }

        collapseInPlaceExpand()
    }

    private func removeInPlaceAutoCollapseMonitors() {
        if let monitor = inPlaceCollapseMouseMonitor {
            NSEvent.removeMonitor(monitor)
            inPlaceCollapseMouseMonitor = nil
        }
        if let monitor = inPlaceCollapseLocalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            inPlaceCollapseLocalMouseMonitor = nil
        }
        if let monitor = inPlaceCollapseLocalKeyMonitor {
            NSEvent.removeMonitor(monitor)
            inPlaceCollapseLocalKeyMonitor = nil
        }
        if !isSecondaryBarOpen {
            hotkeyService.unregisterTemporaryEscapeHotKey()
        }
    }

    private func saveConfigSilently() {
        let persistableItems = SectionReconciler.configsForDiskPersistence(persistedConfigs)
        let document = BarDeckConfigDocument(
            preferences: preferences,
            items: persistableItems
        )
        do {
            try configStore.save(document)
        } catch {
            NSLog("BarDeck failed to save config.json: %@", "\(error)")
        }
    }

    /// 清理历史版本遗留的 `~/Library/Application Support/BarDeck/icon-cache` 目录（v2.0 100% 零图片落盘）
    private static func cleanupLegacyIconCacheDirectory(relativeTo configFileURL: URL) {
        let iconCacheURL = configFileURL
            .deletingLastPathComponent()
            .appendingPathComponent("icon-cache", isDirectory: true)
        let fm = FileManager.default
        guard fm.fileExists(atPath: iconCacheURL.path) else {
            return
        }
        do {
            try fm.removeItem(at: iconCacheURL)
        } catch {
            NSLog("BarDeck failed to remove legacy icon-cache directory: %@", "\(error)")
        }
    }

    private static func formatCustomSpacingSummary(
        preset: SpacingPreset,
        manager: SpacingManager
    ) -> String? {
        guard preset == .custom else { return nil }
        let values = manager.readCurrentValues()
        let spacingText = values.spacing.map(String.init) ?? "未设"
        let paddingText = values.selectionPadding.map(String.init) ?? "未设"
        return "当前系统自定义值：间距 \(spacingText) / 选中留白 \(paddingText)"
    }
}
