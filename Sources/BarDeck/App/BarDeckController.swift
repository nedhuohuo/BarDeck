import AppKit
import ApplicationServices
import BarDeckCore
import Foundation
import SwiftUI

/// BarDeck `@MainActor` 唯一状态协调器：
/// 统筹权限状态机、双 `NSStatusItem`、异步 Layer 25 扫描对账、单飞纯内存抓图、二级悬浮条、引导窗与 3 Tab 设置窗。
@MainActor
final class BarDeckController: ObservableObject {
    @Published var permissionSnapshot: PermissionSnapshot
    @Published var operationalMode: OperationalMode
    @Published var preferences: BarDeckPreferences
    @Published var visibleItems: [ScannedMenuBarItem] = []
    @Published var secondaryItems: [ScannedMenuBarItem] = []
    @Published var hiddenItems: [ScannedMenuBarItem] = []
    @Published var capturedIconsByKey: [String: CapturedMenuBarIcon] = [:]
    @Published var appIconsByKey: [String: NSImage] = [:]
    @Published var isSecondaryBarOpen: Bool = false
    /// 与 `statusBarManager.curtainState == .expanded` 保持单一真源同步
    @Published private(set) var isInPlaceExpanded: Bool = false
    /// 手动刷新二级悬浮栏图标互斥态（禁用重复点击刷新按钮）
    @Published private(set) var isRefreshingSecondaryIcons: Bool = false
    /// 显式手工「整理顶部常驻」态（展开幕布且不自动收起，等待用户点「完成并锁定」或关闭设置窗）
    @Published private(set) var isOrganizingTopBar: Bool = false
    /// 整理完成锁定执行态（禁用重复点击「完成并锁定」/「取消」）
    @Published private(set) var isFinishingOrganizeTopBar: Bool = false
    /// 设置页「立即同步」互斥态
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
    let iconDiskCache: IconDiskCache
    let spacingManager: SpacingManager
    let loginItemManager: LoginItemManager
    let permissionService: PermissionService
    let scanner: MenuBarScanner
    let iconCaptureService: IconCaptureService
    let statusBarManager: StatusBarManager
    let clickForwarder: ClickForwarder
    let hotkeyService: HotkeyService
    let hoverMonitor: HoverMonitor

    private var persistedConfigs: [MenuBarItemConfig] = []
    private var axElementsByKey: [String: AXUIElement] = [:]
    private var isTerminating = false

    private var scanTask: Task<Void, Never>?
    private var previewCaptureTask: Task<Void, Never>?
    private var secondaryRefreshTask: Task<Void, Never>?
    private var inPlaceCollapseCaptureTask: Task<Void, Never>?
    private var inPlaceCollapseTaskToken: UInt64 = 0
    private var manualRefreshTask: Task<Void, Never>?
    private var manualRefreshTaskToken: UInt64 = 0
    private var organizeFinishTask: Task<Void, Never>?
    private var organizeFinishTaskToken: UInt64 = 0
    private var syncMenuBarTask: Task<Void, Never>?
    private var syncMenuBarTaskToken: UInt64 = 0
    private var activeClickForwardTask: Task<Void, Never>?
    private var logoutCheckTask: Task<Void, Never>?

    private var themeChangeObserver: NSObjectProtocol?
    private var themeReloadDebounceTask: Task<Void, Never>?
    private var appLaunchObserver: NSObjectProtocol?
    private var appTerminateObserver: NSObjectProtocol?
    private var appLifecycleDebounceTask: Task<Void, Never>?

    private var inPlaceCollapseMouseMonitor: Any?
    private var inPlaceCollapseLocalMouseMonitor: Any?
    private var inPlaceCollapseLocalKeyMonitor: Any?
    private var secondaryBarOpenSessionID: UInt64 = 0
    private var currentSecondaryBarLayout: SecondaryBarLayoutResult?
    private let secondaryBarNavigationState = SecondaryBarNavigationState()

    private lazy var secondaryBarPanel: SecondaryBarPanel = {
        let panel = SecondaryBarPanel()
        panel.onDismissRequested = { [weak self] in
            self?.closeSecondaryBar()
        }
        panel.onLocalKeyDown = { [weak self] event in
            self?.handleSecondaryBarLocalKeyDown(event) ?? false
        }
        panel.triggerWindowFrameProvider = { [weak self] in
            self?.statusBarManager.triggerWindowFrameInAppKit()
        }
        return panel
    }()

    private var onboardingWindowController: OnboardingWindowController?
    private var settingsWindowController: SettingsWindowController?

    init(
        configStore: ConfigStore = ConfigStore(),
        iconDiskCache: IconDiskCache = IconDiskCache(),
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
        self.iconDiskCache = iconDiskCache
        self.spacingManager = spacingManager
        self.loginItemManager = loginItemManager
        self.permissionService = resolvedPermissionService
        self.scanner = resolvedScanner
        self.iconCaptureService = IconCaptureService(permissionService: resolvedPermissionService)
        self.statusBarManager = resolvedStatusBarManager
        self.clickForwarder = ClickForwarder(scanner: resolvedScanner, permissionService: resolvedPermissionService)
        self.hotkeyService = resolvedHotkeyService
        self.hoverMonitor = resolvedHoverMonitor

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
        if snapshot.operationalMode == .full {
            preloadIconsFromDiskCache()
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
        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode != .blockedOnboarding)

        if operationalMode == .blockedOnboarding || !preferences.hasCompletedOnboarding {
            openOnboardingWindow()
        } else {
            refreshMenuBarScan(capturePreviewIcons: false)
        }
    }

    /// 退出前强制同步取消全部在途任务、释放全部分隔符与后台监听（AC-13 安全红线；正常退出保留磁盘缓存供冷启动秒开）
    func prepareForTermination() {
        isTerminating = true

        scanTask?.cancel()
        scanTask = nil
        previewCaptureTask?.cancel()
        previewCaptureTask = nil
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        themeReloadDebounceTask?.cancel()
        themeReloadDebounceTask = nil
        appLifecycleDebounceTask?.cancel()
        appLifecycleDebounceTask = nil
        isRefreshingSecondaryIcons = false
        isOrganizingTopBar = false
        isFinishingOrganizeTopBar = false
        isSyncingMenuBar = false
        activeClickForwardTask?.cancel()
        activeClickForwardTask = nil
        logoutCheckTask?.cancel()
        logoutCheckTask = nil

        removeSystemEnvironmentObservers()
        permissionService.stopOnboardingPolling()
        removeInPlaceAutoCollapseMonitors()
        hoverMonitor.stopMonitoring()
        hotkeyService.unregisterAll()
        secondaryBarPanel.teardown()
        iconCaptureService.clearCache()
        capturedIconsByKey.removeAll()
        promoteToVisibleItem = nil
        statusBarManager.teardownAllAndRestoreMenuBar()
        syncInPlaceExpandedFlag()
    }

    func requestQuitApplication() {
        prepareForTermination()
        NSApp.terminate(nil)
    }

    // MARK: - 权限状态机与实时同步

    func syncPermissionsAndRuntimeState() {
        guard !isTerminating else { return }

        let snapshot = permissionService.currentSnapshot()
        let previousMode = operationalMode
        permissionSnapshot = snapshot
        operationalMode = snapshot.operationalMode

        // 撤销辅助功能时必须彻底移除原位展开监听、临时 Esc 热键、整理态与腾位引导状态
        if operationalMode == .blockedOnboarding {
            activeClickForwardTask?.cancel()
            activeClickForwardTask = nil
            organizeFinishTask?.cancel()
            organizeFinishTask = nil
            syncMenuBarTask?.cancel()
            syncMenuBarTask = nil
            isOrganizingTopBar = false
            isFinishingOrganizeTopBar = false
            isSyncingMenuBar = false
            promoteToVisibleItem = nil
            removeInPlaceAutoCollapseMonitors()
        }

        // 若屏幕录制或辅助功能权限被撤销（含月度复审拒绝），立即清空内存与磁盘缓存并平滑降级
        if operationalMode != .full {
            inPlaceCollapseCaptureTask?.cancel()
            inPlaceCollapseCaptureTask = nil
            manualRefreshTask?.cancel()
            manualRefreshTask = nil
            isRefreshingSecondaryIcons = false
            closeSecondaryBar(animated: false)
            iconCaptureService.clearCache()
            capturedIconsByKey.removeAll()
            iconDiskCache.clearAll()
        } else if previousMode != .full {
            preloadIconsFromDiskCache()
        }

        statusBarManager.configure(
            mode: operationalMode,
            iconStyle: preferences.triggerIconStyle,
            isSecondaryBarOpen: isSecondaryBarOpen
        )
        syncInPlaceExpandedFlag()

        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode != .blockedOnboarding)

        if previousMode == .blockedOnboarding && operationalMode != .blockedOnboarding {
            refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
        }
    }

    func handleScreenParametersChanged() {
        guard !isTerminating, isSecondaryBarOpen else { return }
        updateSecondaryBarLayoutAndView()
    }

    func handleSystemWake() {
        syncPermissionsAndRuntimeState()
    }

    // MARK: - 核心触发入口（左键 / 快捷键 / 悬停）

    func handlePrimaryToggle(activateKeyboardFocus: Bool = false) {
        guard !isTerminating else { return }
        syncPermissionsAndRuntimeState()

        // 若正处于「整理顶部常驻」态，忽略常规呼出切换，由用户点「完成并锁定」结束整理
        if isOrganizingTopBar {
            return
        }

        // 若「移到顶部常驻」引导浮层正处于打开态，先同步关闭并归位幕布，防止后续 openSecondaryBar 自锁
        if promoteToVisibleItem != nil {
            cancelPromoteToVisible(captureBeforeCollapse: false)
        }

        switch operationalMode {
        case .blockedOnboarding:
            openOnboardingWindow()
        case .degradedInPlace:
            // AC-02：缺屏录直接执行顶部原位展开/收起，绝不弹空框悬浮条
            toggleInPlaceExpand()
        case .full:
            if isSecondaryBarOpen {
                closeSecondaryBar()
            } else {
                openSecondaryBar(activateKeyboardFocus: activateKeyboardFocus)
            }
        }
    }

    func toggleInPlaceExpand() {
        guard !isTerminating, !isOrganizingTopBar else { return }
        syncPermissionsAndRuntimeState()
        guard operationalMode != .blockedOnboarding else {
            openOnboardingWindow()
            return
        }

        if promoteToVisibleItem != nil {
            cancelPromoteToVisible(captureBeforeCollapse: false)
        }

        // 无条件取消在途悬浮条扫描/抓图任务，防止与原位展开竞态
        closeSecondaryBar(animated: false)

        if statusBarManager.curtainState == .expanded {
            collapseInPlaceExpand()
        } else {
            enterInPlaceExpand(installAutoCollapse: true)
        }
    }

    private func enterInPlaceExpand(installAutoCollapse: Bool) {
        guard !isTerminating else { return }
        // 若需自动收起监听，先安装监听确保 inPlaceCollapseMouseMonitor != nil，再取消旧任务以防 defer 误合幕布
        if installAutoCollapse {
            installInPlaceAutoCollapseMonitors()
        }
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
        isRefreshingSecondaryIcons = false
        setCurtainStateAndSync(.expanded)
    }

    /// 收起原位展开：
    /// - `captureBeforeCollapse == false`（或退出/非完整权限/未展开态）：同步清监听、取消在途任务并同步落位 `.collapsed`
    /// - `captureBeforeCollapse == true` 且完整权限展开态：先顺手抓一帧在屏图标更新纯内存缓存（上限 350ms），`defer` 兜底保底绝不卡死在 `.expanded`
    private func collapseInPlaceExpand(captureBeforeCollapse: Bool = true) {
        removeInPlaceAutoCollapseMonitors()
        inPlaceCollapseTaskToken &+= 1
        let myToken = inPlaceCollapseTaskToken
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil

        guard captureBeforeCollapse,
              !isTerminating,
              operationalMode == .full,
              statusBarManager.curtainState == .expanded else {
            manualRefreshTask?.cancel()
            manualRefreshTask = nil
            isRefreshingSecondaryIcons = false
            setCurtainStateAndSync(.collapsed)
            return
        }

        inPlaceCollapseCaptureTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didCollapse = false
            defer {
                if self.inPlaceCollapseTaskToken == myToken {
                    self.inPlaceCollapseCaptureTask = nil
                }
                // 权限降级或中途取消时，若无新的展开/引导/整理意图则保底合上幕布，杜绝永久卡死在 .expanded
                if !didCollapse,
                   !self.isTerminating,
                   self.operationalMode != .blockedOnboarding,
                   !self.isOrganizingTopBar,
                   self.promoteToVisibleItem == nil,
                   self.inPlaceCollapseMouseMonitor == nil,
                   self.statusBarManager.curtainState == .expanded {
                    self.setCurtainStateAndSync(.collapsed)
                }
            }

            if let geometry = self.currentActiveGeometry() {
                await self.performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
                guard !self.isTerminating, !Task.isCancelled, self.isInPlaceExpanded, !self.isOrganizingTopBar else { return }
                let targets = self.secondaryItems + self.hiddenItems
                await self.captureAcrossScreensAndMerge(
                    targets: targets,
                    geometry: geometry,
                    allowCursorReveal: false,
                    batchTimeoutMs: 350
                )
            }
            guard !self.isTerminating, !Task.isCancelled, self.isInPlaceExpanded, !self.isOrganizingTopBar else { return }
            self.setCurtainStateAndSync(.collapsed)
            didCollapse = true
        }
    }

    private func setCurtainStateAndSync(_ state: CurtainPhysicalState) {
        guard !isTerminating else { return }
        statusBarManager.setCurtainState(state)
        syncInPlaceExpandedFlag()
    }

    private func syncInPlaceExpandedFlag() {
        isInPlaceExpanded = (statusBarManager.curtainState == .expanded)
    }

    // MARK: - 状态栏异步扫描与 SSOT 对账

    func refreshMenuBarScan(capturePreviewIcons: Bool) {
        guard !isTerminating else { return }
        scanTask?.cancel()
        previewCaptureTask?.cancel()
        previewCaptureTask = nil
        iconCaptureService.cancelInFlightCapture()

        scanTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performMenuBarScanAsync(capturePreviewIcons: capturePreviewIcons)
        }
    }

    private func performMenuBarScanAsync(
        capturePreviewIcons: Bool,
        skipCurtainSnapCheck: Bool = false
    ) async {
        guard !isTerminating, !Task.isCancelled else { return }
        syncPermissionsAndRuntimeState()

        // 严逻辑 #6：若启动首帧窗口尚未完成布局，短暂等待一次布局 tick 后再查真实坐标；仍取不到则 no-op 跳过，绝不编造假坐标
        if statusBarManager.triggerMinXInCG() == nil {
            do {
                try await Task.sleep(nanoseconds: 250_000_000)
            } catch {
                return
            }
            guard !isTerminating, !Task.isCancelled else { return }
        }
        guard let geometry = currentActiveGeometry(),
              statusBarManager.triggerMinXInCG() != nil else {
            return
        }

        // 每次扫描同步核验隐藏幕布是否紧贴 triggerItem 紧左侧（AC-15 插队自愈；预抓钩子内跳过以防重入）
        if !skipCurtainSnapCheck && !isOrganizingTopBar {
            statusBarManager.ensureCurtainSnappedLeftOfTrigger()
        }

        let ownWindowIDsBefore = statusBarManager.ownWindowIDs()
        let ownFramesBefore = statusBarManager.ownStatusItemFramesInCG()
        let ownBundleID = Bundle.main.bundleIdentifier ?? "com.bardeck.app"
        let activeTriggerFrame = statusBarManager.triggerWindowFrameInAppKit()
        // 使用顶部菜单栏带归属判定，防止自动隐藏收起态主屏触发器（midY ≈ maxY + 16.5）误落正上方外接屏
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

        // 多屏统一真相源：reconcile 必须使用主屏基准 primaryTriggerMinX，绝不拿外接屏触发坐标比主屏图标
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

        // 按最新已知 key 集合同步修剪内存与磁盘缓存，避免已卸载离线项长期占用空间
        pruneCapturedIconCache(alsoPruneDisk: true)

        if capturePreviewIcons && operationalMode == .full && settingsWindowController?.window?.isVisible == true {
            let previewTargets = reconciled.secondaryItems + reconciled.hiddenItems
            previewCaptureTask?.cancel()
            previewCaptureTask = Task { @MainActor [weak self] in
                guard let self else { return }
                await self.captureAcrossScreensAndMerge(
                    targets: previewTargets,
                    geometry: geometry,
                    allowCursorReveal: false,
                    batchTimeoutMs: 600
                )
            }
        }
    }

    // MARK: - 方案 A & 多屏互补抓图、0ms 呼出、显式整理与立即同步

    /// `StatusBarManager.onBeforeCurtainCollapse` 钩子：幕布落位 length=1 期间静默抓取所有在屏收纳项（上限 450ms）
    private func performPreCollapseOnScreenCapture() async {
        guard !isTerminating, operationalMode == .full, !isOrganizingTopBar, let geometry = currentActiveGeometry() else {
            return
        }
        await performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
        guard !isTerminating, !Task.isCancelled, operationalMode == .full, !isOrganizingTopBar else {
            return
        }
        let targets = secondaryItems + hiddenItems
        guard !targets.isEmpty else { return }
        await captureAcrossScreensAndMerge(
            targets: targets,
            geometry: geometry,
            allowCursorReveal: true,
            batchTimeoutMs: 700
        )
    }

    /// 方案 A 呼出二级悬浮条：
    /// 彻底移除 1.5s 周期抓图，不对离屏项发起必败抓图；完成快速扫描刷新 `axTitle`/归属后，直接用内存/磁盘缓存 0ms 零闪烁弹出。
    func openSecondaryBar(activateKeyboardFocus: Bool = false) {
        guard !isTerminating, !isOrganizingTopBar else { return }
        guard operationalMode == .full else {
            handlePrimaryToggle(activateKeyboardFocus: activateKeyboardFocus)
            return
        }

        let wasInPlaceExpanded = isInPlaceExpanded
        if wasInPlaceExpanded {
            removeInPlaceAutoCollapseMonitors()
        }

        // 互斥收口：呼出悬浮条前取消在途立即同步任务，防并发叠开
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        isSyncingMenuBar = false

        secondaryRefreshTask?.cancel()
        previewCaptureTask?.cancel()
        previewCaptureTask = nil

        secondaryRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didCollapseFromInPlace = false
            defer {
                // 若从原位展开切换呼出悬浮条期间被取消/降级，且无新的展开/引导/整理意图，保底合上幕布不卡死
                if wasInPlaceExpanded,
                   !didCollapseFromInPlace,
                   !self.isTerminating,
                   self.operationalMode != .blockedOnboarding,
                   !self.isOrganizingTopBar,
                   self.promoteToVisibleItem == nil,
                   self.inPlaceCollapseMouseMonitor == nil,
                   self.statusBarManager.curtainState == .expanded {
                    self.setCurtainStateAndSync(.collapsed)
                }
            }

            if wasInPlaceExpanded {
                // 图标此刻仍在屏内：先顺带扫描并抓一帧更新缓存，再同步收起幕布使 isInPlaceExpanded 立即归零，杜绝自锁
                await self.performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
                guard !self.isTerminating, !Task.isCancelled else { return }
                if self.operationalMode == .full, let geometry = self.currentActiveGeometry() {
                    let targets = self.secondaryItems + self.hiddenItems
                    await self.captureAcrossScreensAndMerge(
                        targets: targets,
                        geometry: geometry,
                        allowCursorReveal: false,
                        batchTimeoutMs: 350
                    )
                }
                guard !self.isTerminating, !Task.isCancelled else { return }
                self.collapseInPlaceExpand(captureBeforeCollapse: false)
                didCollapseFromInPlace = true
            } else {
                await self.performMenuBarScanAsync(capturePreviewIcons: false)
            }

            // 异步扫描返回后统一复检全部互斥条件，杜绝与原位展开、整理态、引导 Sheet、权限撤销或退出态冲突
            guard !self.isTerminating,
                  !Task.isCancelled,
                  !self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil else {
                return
            }
            self.syncPermissionsAndRuntimeState()
            guard self.operationalMode == .full,
                  !self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  self.promoteToVisibleItem == nil,
                  !self.isTerminating else {
                return
            }
            guard let geometry = self.currentActiveGeometry(),
                  let layout = self.buildSecondaryBarLayout(geometry: geometry) else {
                return
            }

            // 每次打开递增会话 ID 并清空键盘焦点环状态，避免残留上次蓝框
            self.secondaryBarOpenSessionID &+= 1
            self.secondaryBarNavigationState.reset()
            self.currentSecondaryBarLayout = layout

            self.isSecondaryBarOpen = true
            self.statusBarManager.updateSecondaryBarOpenState(true)
            self.hotkeyService.registerTemporaryEscapeHotKey { [weak self] in
                self?.closeSecondaryBar()
            }

            let initialView = self.makeSecondaryBarView(layout: layout, backingScale: geometry.backingScaleFactor)
            self.secondaryBarPanel.present(
                rootView: initialView,
                layout: layout,
                activateKeyboardFocus: activateKeyboardFocus
            )

            // 统一复用 IconCaptureService.leftmostDisplayMinX() 口径：仅顺带抓仍在屏内的二级栏项
            let leftmostMinX = IconCaptureService.leftmostDisplayMinX()
            let onScreenSecondary = self.secondaryItems.filter { Double($0.bounds.maxX) > leftmostMinX }
            if !onScreenSecondary.isEmpty {
                await self.captureAcrossScreensAndMerge(
                    targets: onScreenSecondary,
                    geometry: geometry,
                    allowCursorReveal: false,
                    batchTimeoutMs: 450
                )
                guard !self.isTerminating, !Task.isCancelled, self.isSecondaryBarOpen else { return }
                self.updateSecondaryBarLayoutAndView()
            }
        }
    }

    /// 手动点击二级悬浮条「刷新」按钮：短暂展开顶部幕布 160ms → 多屏互补并发抓图并落盘 → `defer` 保底恢复收起并刷新悬浮条
    func refreshSecondaryBarIconsInPlace() {
        guard !isTerminating,
              operationalMode == .full,
              !isOrganizingTopBar,
              !isRefreshingSecondaryIcons else {
            return
        }

        isRefreshingSecondaryIcons = true
        if isSecondaryBarOpen {
            updateSecondaryBarLayoutAndView()
        }

        manualRefreshTaskToken &+= 1
        let myToken = manualRefreshTaskToken
        manualRefreshTask?.cancel()
        manualRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didExpandCurtainForRefresh = false
            var didRestoreCurtain = false
            defer {
                if self.manualRefreshTaskToken == myToken {
                    self.manualRefreshTask = nil
                }
                self.isRefreshingSecondaryIcons = false
                // 任何中断/取消/降级退出路径统一保底恢复幕布，杜绝永久卡死在 .expanded
                if didExpandCurtainForRefresh,
                   !didRestoreCurtain,
                   !self.isTerminating,
                   self.operationalMode != .blockedOnboarding,
                   !self.isOrganizingTopBar,
                   self.promoteToVisibleItem == nil,
                   self.inPlaceCollapseMouseMonitor == nil,
                   self.statusBarManager.curtainState == .expanded {
                    self.setCurtainStateAndSync(.collapsed)
                }
                if self.isSecondaryBarOpen && !self.isTerminating {
                    self.updateSecondaryBarLayoutAndView()
                }
            }

            self.statusBarManager.setCurtainState(.expanded)
            didExpandCurtainForRefresh = true
            do {
                try await Task.sleep(nanoseconds: 160_000_000)
            } catch {
                return
            }

            guard !self.isTerminating, !Task.isCancelled, self.operationalMode == .full, !self.isOrganizingTopBar else {
                return
            }

            await self.performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
            guard !self.isTerminating, !Task.isCancelled, self.operationalMode == .full, !self.isOrganizingTopBar else {
                return
            }

            if let geometry = self.currentActiveGeometry() {
                let targets = self.secondaryItems + self.hiddenItems
                await self.captureAcrossScreensAndMerge(
                    targets: targets,
                    geometry: geometry,
                    allowCursorReveal: true,
                    batchTimeoutMs: 900
                )
            }

            if self.isSecondaryBarOpen {
                self.updateSecondaryBarLayoutAndView()
            }

            // 若期间未被退出、撤权且用户未主动进入原位展开、整理态或移到顶部常驻引导，则恢复幕布收起态
            if !self.isTerminating,
               !Task.isCancelled,
               self.operationalMode == .full,
               !self.isOrganizingTopBar,
               self.inPlaceCollapseMouseMonitor == nil,
               self.promoteToVisibleItem == nil {
                self.setCurtainStateAndSync(.collapsed)
                didRestoreCurtain = true
            }
        }
    }

    /// 显式进入「整理顶部常驻」模式：先置互斥状态再取消所有在途任务（含点击转发/收起/刷新/同步），展开幕布且不挂自动收起监听
    func beginOrganizeTopBar() {
        guard !isTerminating, operationalMode != .blockedOnboarding, !isOrganizingTopBar else {
            return
        }
        isOrganizingTopBar = true
        isFinishingOrganizeTopBar = false
        promoteToVisibleItem = nil

        activeClickForwardTask?.cancel()
        activeClickForwardTask = nil
        closeSecondaryBar(animated: false)
        removeInPlaceAutoCollapseMonitors()
        inPlaceCollapseTaskToken &+= 1
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil
        manualRefreshTaskToken &+= 1
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
        isRefreshingSecondaryIcons = false
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        isSyncingMenuBar = false
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        setCurtainStateAndSync(.expanded)
    }

    /// 完成显式顶部整理：在屏基准扫描 → 跨屏互补抓图并持久化缓存 → 跳过重复预抓直接 0pt 吸合幕布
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
                       self.operationalMode != .blockedOnboarding,
                       self.promoteToVisibleItem == nil,
                       self.inPlaceCollapseMouseMonitor == nil,
                       self.statusBarManager.curtainState == .expanded {
                        self.statusBarManager.collapseAndSnapCurtainWithoutPreCapture()
                        self.syncInPlaceExpandedFlag()
                    }
                }
            }

            await self.performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
            guard !self.isTerminating, !Task.isCancelled, self.organizeFinishTaskToken == myToken else { return }

            if self.operationalMode == .full, let geometry = self.currentActiveGeometry() {
                let targets = self.secondaryItems + self.hiddenItems
                await self.captureAcrossScreensAndMerge(
                    targets: targets,
                    geometry: geometry,
                    allowCursorReveal: true,
                    batchTimeoutMs: 900
                )
            }
            guard !self.isTerminating, !Task.isCancelled, self.organizeFinishTaskToken == myToken else { return }

            self.isOrganizingTopBar = false
            self.isFinishingOrganizeTopBar = false
            if self.operationalMode != .blockedOnboarding {
                self.statusBarManager.collapseAndSnapCurtainWithoutPreCapture()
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
        if !isTerminating && operationalMode != .blockedOnboarding {
            collapseInPlaceExpand(captureBeforeCollapse: false)
        }
    }

    /// 设置页「立即同步」：先关闭悬浮条防并发叠开；整理态下直接完成并锁定；双权限收起态下短展开 160ms → 基准扫描 + 跨屏抓图落盘 → 0pt 吸合收起
    func syncMenuBarNow() {
        guard !isTerminating else { return }
        if isOrganizingTopBar {
            finishOrganizeTopBar()
            return
        }
        guard !isSyncingMenuBar else { return }

        closeSecondaryBar(animated: false)
        isSyncingMenuBar = true
        syncMenuBarTaskToken &+= 1
        let myToken = syncMenuBarTaskToken
        syncMenuBarTask?.cancel()
        syncMenuBarTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var didExpandForSync = false
            var didRestoreCurtain = false
            defer {
                if self.syncMenuBarTaskToken == myToken {
                    self.syncMenuBarTask = nil
                    self.isSyncingMenuBar = false
                    if didExpandForSync,
                       !didRestoreCurtain,
                       !self.isTerminating,
                       self.operationalMode != .blockedOnboarding,
                       !self.isOrganizingTopBar,
                       self.promoteToVisibleItem == nil,
                       self.inPlaceCollapseMouseMonitor == nil,
                       self.statusBarManager.curtainState == .expanded {
                        self.statusBarManager.collapseAndSnapCurtainWithoutPreCapture()
                        self.syncInPlaceExpandedFlag()
                    }
                }
            }

            self.syncPermissionsAndRuntimeState()
            guard !self.isTerminating, !Task.isCancelled, self.syncMenuBarTaskToken == myToken else { return }

            if self.operationalMode == .full && !self.isInPlaceExpanded {
                self.statusBarManager.setCurtainState(.expanded)
                didExpandForSync = true
                do {
                    try await Task.sleep(nanoseconds: 160_000_000)
                } catch {
                    return
                }
                guard !self.isTerminating,
                      !Task.isCancelled,
                      self.syncMenuBarTaskToken == myToken,
                      self.operationalMode == .full,
                      !self.isOrganizingTopBar else {
                    return
                }
                await self.performMenuBarScanAsync(capturePreviewIcons: false, skipCurtainSnapCheck: true)
                guard !self.isTerminating,
                      !Task.isCancelled,
                      self.syncMenuBarTaskToken == myToken,
                      self.operationalMode == .full,
                      !self.isOrganizingTopBar else {
                    return
                }
                if let geometry = self.currentActiveGeometry() {
                    let targets = self.secondaryItems + self.hiddenItems
                    await self.captureAcrossScreensAndMerge(
                        targets: targets,
                        geometry: geometry,
                        allowCursorReveal: true,
                        batchTimeoutMs: 900
                    )
                }
                if !self.isTerminating,
                   !Task.isCancelled,
                   self.syncMenuBarTaskToken == myToken,
                   self.operationalMode == .full,
                   !self.isOrganizingTopBar,
                   self.promoteToVisibleItem == nil,
                   self.inPlaceCollapseMouseMonitor == nil {
                    self.statusBarManager.collapseAndSnapCurtainWithoutPreCapture()
                    self.syncInPlaceExpandedFlag()
                    didRestoreCurtain = true
                }
            } else {
                await self.performMenuBarScanAsync(
                    capturePreviewIcons: false,
                    skipCurtainSnapCheck: self.isInPlaceExpanded
                )
            }
        }
    }

    private func captureAcrossScreensAndMerge(
        targets: [ScannedMenuBarItem],
        geometry: ScreenMenuBarGeometry,
        allowCursorReveal: Bool,
        batchTimeoutMs: Int
    ) async {
        guard !targets.isEmpty, !isTerminating, !Task.isCancelled, operationalMode == .full else {
            return
        }
        // 抓图前采样当前系统浅/深色外观；抓完回写前复核外观未变，防止途中切主题把浅色图写进深色槽
        let captureAppearance = currentAppearanceVariant()
        let triggerFrame = statusBarManager.triggerWindowFrameInAppKit()
        let activeScreen = triggerFrame.flatMap {
            permissionService.screen(forMenuBarWindowFrame: $0)
        }
        let candidatesByKey = scanner.findCaptureCandidatesAcrossScreens(
            for: targets,
            activeScreen: activeScreen,
            activeTriggerFrame: triggerFrame,
            ownWindowIDs: statusBarManager.ownWindowIDs(),
            ownFramesInCG: statusBarManager.ownStatusItemFramesInCG(),
            ownBundleID: Bundle.main.bundleIdentifier ?? "com.bardeck.app"
        )
        if let captured = await iconCaptureService.captureItemsAcrossScreens(
            items: targets,
            candidatesByKey: candidatesByKey,
            geometry: geometry,
            allowCursorReveal: allowCursorReveal,
            batchTimeoutMs: batchTimeoutMs
        ) {
            guard !isTerminating,
                  !Task.isCancelled,
                  operationalMode == .full,
                  captureAppearance == currentAppearanceVariant() else {
                return
            }
            mergeCapturedIconsIntoMemory(captured, appearance: captureAppearance)
        }
    }

    private func currentAppearanceVariant() -> IconAppearanceVariant {
        let match = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua])
        return match == .darkAqua ? .dark : .light
    }

    /// 冷启动或系统深浅色切换时，从本地磁盘缓存秒级装载对应外观分槽图标
    private func preloadIconsFromDiskCache() {
        let appearance = currentAppearanceVariant()
        let diskPayloads = iconDiskCache.loadAll(for: appearance)
        var restored: [String: CapturedMenuBarIcon] = [:]
        restored.reserveCapacity(diskPayloads.count)
        for (itemKey, payload) in diskPayloads {
            restored[itemKey] = CapturedMenuBarIcon(
                itemKey: itemKey,
                image: payload.image,
                logicalWidth: payload.logicalWidth,
                logicalHeight: payload.logicalHeight,
                state: .valid
            )
        }
        let validKeys = currentRetainedCacheKeys().union(restored.keys)
        iconCaptureService.clearCache()
        let merged = iconCaptureService.mergeValidCapturedIcons(restored, retainingKeys: validKeys)
        capturedIconsByKey = merged
    }

    private func reloadIconsForCurrentAppearance() {
        guard !isTerminating else { return }
        syncPermissionsAndRuntimeState()
        guard operationalMode == .full else { return }
        preloadIconsFromDiskCache()
        if isSecondaryBarOpen {
            updateSecondaryBarLayoutAndView()
        }
    }

    private func installSystemEnvironmentObservers() {
        removeSystemEnvironmentObservers()

        // 监听系统浅色/深色外观切换（200ms 防抖切槽重装缓存）
        themeChangeObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("AppleInterfaceThemeChangedNotification"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleThemeCacheReload()
            }
        }

        // 监听第三方应用启动/退出（1.0s 防抖触发轻量扫描刷新，避免撞车整理或抓图）
        let wsCenter = NSWorkspace.shared.notificationCenter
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
        if let observer = themeChangeObserver {
            DistributedNotificationCenter.default().removeObserver(observer)
            themeChangeObserver = nil
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        if let observer = appLaunchObserver {
            wsCenter.removeObserver(observer)
            appLaunchObserver = nil
        }
        if let observer = appTerminateObserver {
            wsCenter.removeObserver(observer)
            appTerminateObserver = nil
        }
    }

    private func scheduleThemeCacheReload() {
        themeReloadDebounceTask?.cancel()
        themeReloadDebounceTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: 200_000_000)
            } catch {
                return
            }
            guard let self, !Task.isCancelled else { return }
            self.reloadIconsForCurrentAppearance()
        }
    }

    private func scheduleAppLifecycleScan() {
        // 入口与 1.0s 防抖后双次核对全部活跃交互态与引导完成态，避免干扰用户操作或未授权引导
        guard !isTerminating,
              preferences.hasCompletedOnboarding,
              operationalMode != .blockedOnboarding,
              !isSecondaryBarOpen,
              !isInPlaceExpanded,
              !isOrganizingTopBar,
              !isRefreshingSecondaryIcons,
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
                  self.operationalMode != .blockedOnboarding,
                  !self.isSecondaryBarOpen,
                  !self.isInPlaceExpanded,
                  !self.isOrganizingTopBar,
                  !self.isRefreshingSecondaryIcons,
                  !self.isSyncingMenuBar,
                  self.promoteToVisibleItem == nil,
                  self.activeClickForwardTask == nil else {
                return
            }
            self.refreshMenuBarScan(capturePreviewIcons: false)
        }
    }

    func closeSecondaryBar(animated: Bool = true) {
        // 无条件取消在途悬浮条扫描/抓图任务，但方案 A 保留内存图标缓存直至退出、撤权或重置
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        iconCaptureService.cancelInFlightCapture()
        currentSecondaryBarLayout = nil
        secondaryBarNavigationState.reset()

        if isSecondaryBarOpen {
            isSecondaryBarOpen = false
            secondaryBarPanel.dismiss(animated: animated)
            statusBarManager.updateSecondaryBarOpenState(false)
        }

        if !isInPlaceExpanded {
            hotkeyService.unregisterTemporaryEscapeHotKey()
        }
    }

    private func mergeCapturedIconsIntoMemory(
        _ newResults: [String: CapturedMenuBarIcon],
        appearance: IconAppearanceVariant? = nil
    ) {
        let validKeys = currentRetainedCacheKeys()
        let merged = iconCaptureService.mergeValidCapturedIcons(newResults, retainingKeys: validKeys)
        capturedIconsByKey = merged

        // 将本次新抓到的有效图标同步落盘至指定外观分槽（0o700 / 0o600）
        guard operationalMode == .full else { return }
        let targetAppearance = appearance ?? currentAppearanceVariant()
        var toPersist: [String: CachedIconPayload] = [:]
        for (key, icon) in newResults where icon.state == .valid {
            if let cgImage = icon.image, !SectionReconciler.isEphemeralUnattributedKey(key) {
                toPersist[key] = CachedIconPayload(
                    image: cgImage,
                    logicalWidth: icon.logicalWidth,
                    logicalHeight: icon.logicalHeight
                )
            }
        }
        if !toPersist.isEmpty {
            iconDiskCache.saveBatch(toPersist, appearance: targetAppearance)
        }
    }

    private func pruneCapturedIconCache(alsoPruneDisk: Bool = false) {
        let validKeys = currentRetainedCacheKeys()
        let pruned = iconCaptureService.mergeValidCapturedIcons([:], retainingKeys: validKeys)
        capturedIconsByKey = pruned
        if alsoPruneDisk {
            iconDiskCache.prune(retainingKeys: validKeys)
        }
    }

    private func currentRetainedCacheKeys() -> Set<String> {
        var keys = Set(visibleItems.map(\.itemKey))
        keys.formUnion(secondaryItems.map(\.itemKey))
        keys.formUnion(hiddenItems.map(\.itemKey))
        keys.formUnion(persistedConfigs.map(\.itemKey))
        return keys
    }

    private func updateSecondaryBarLayoutAndView() {
        guard !isTerminating, isSecondaryBarOpen,
              let geometry = currentActiveGeometry(),
              let layout = buildSecondaryBarLayout(geometry: geometry) else {
            return
        }
        currentSecondaryBarLayout = layout
        let view = makeSecondaryBarView(layout: layout, backingScale: geometry.backingScaleFactor)
        secondaryBarPanel.updateContent(rootView: view, layout: layout)
    }

    private func buildSecondaryBarLayout(geometry: ScreenMenuBarGeometry) -> SecondaryBarLayoutResult? {
        guard let triggerFrame = statusBarManager.triggerWindowFrameInAppKit() else {
            return nil
        }
        let triggerCenterX = Double(triggerFrame.midX)
        let widths = secondaryItems.map { item -> Double in
            if let captured = capturedIconsByKey[item.itemKey],
               captured.state == .valid,
               captured.image != nil {
                return captured.logicalWidth
            }
            // 无有效抓图时统一按 28pt 紧凑兜底槽位计算，避免使用未裁剪的 38~73pt 原始窗口宽度
            return max(0.0, BarLayoutCalculator.fallbackIconSlotWidth - BarLayoutCalculator.slotHorizontalInset)
        }
        return BarLayoutCalculator.calculate(
            screenFrame: geometry.screenFrame,
            menuBarHeight: geometry.menuBarHeight,
            triggerCenterX: triggerCenterX,
            capturedItemWidths: widths
        )
    }

    private func makeSecondaryBarView(layout: SecondaryBarLayoutResult, backingScale: Double) -> SecondaryBarView {
        let displayItems: [SecondaryBarDisplayItem] = secondaryItems.map { item in
            let captured = capturedIconsByKey[item.itemKey]
            let resolvedSlotWidth: Double
            if let captured, captured.state == .valid, captured.image != nil {
                resolvedSlotWidth = BarLayoutCalculator.slotWidth(forCapturedWidth: captured.logicalWidth)
            } else {
                resolvedSlotWidth = BarLayoutCalculator.fallbackIconSlotWidth
            }
            return SecondaryBarDisplayItem(
                item: item,
                capturedIcon: captured,
                fallbackAppIcon: appIconsByKey[item.itemKey],
                slotWidth: resolvedSlotWidth
            )
        }
        return SecondaryBarView(
            openSessionID: secondaryBarOpenSessionID,
            items: displayItems,
            layout: layout,
            backingScaleFactor: backingScale,
            isRefreshingIcons: isRefreshingSecondaryIcons,
            navigationState: secondaryBarNavigationState,
            onItemClick: { [weak self] item, kind in
                self?.secondaryBarPanel.hideHoverTooltip()
                self?.handleSecondaryItemClick(item: item, kind: kind)
            },
            onHoverEntered: { [weak self] payload in
                self?.secondaryBarPanel.updateHoverTooltip(payload)
            },
            onHoverExited: { [weak self] itemKey in
                self?.secondaryBarPanel.clearHoverTooltip(forItemKey: itemKey)
            },
            onInPlaceExpand: { [weak self] in
                self?.closeSecondaryBar(animated: false)
                self?.enterInPlaceExpand(installAutoCollapse: true)
            },
            onRefreshIcons: { [weak self] in
                self?.refreshSecondaryBarIconsInPlace()
            },
            onOpenSettings: { [weak self] in
                self?.closeSecondaryBar(animated: false)
                self?.openSettingsWindow(tab: .grouping)
            },
            onDismiss: { [weak self] in
                self?.closeSecondaryBar()
            }
        )
    }

    /// 面板打开后的本地键盘导航入口：非激活面板直接按方向键即可激活焦点环并导航，Return/Space 触发当前项
    private func handleSecondaryBarLocalKeyDown(_ event: NSEvent) -> Bool {
        guard isSecondaryBarOpen, let layout = currentSecondaryBarLayout else {
            return false
        }
        if layout.isEmptyCapsule {
            if event.keyCode == 36 || event.keyCode == 49 { // Return / Space 触发「去设置分组」
                closeSecondaryBar(animated: false)
                openSettingsWindow(tab: .grouping)
                return true
            }
            return false
        }

        switch event.keyCode {
        case 123: // Left Arrow
            secondaryBarPanel.activateKeyboardNavigationIfNeeded()
            secondaryBarNavigationState.moveHorizontal(delta: -1, itemCount: secondaryItems.count)
            return true
        case 124: // Right Arrow
            secondaryBarPanel.activateKeyboardNavigationIfNeeded()
            secondaryBarNavigationState.moveHorizontal(delta: 1, itemCount: secondaryItems.count)
            return true
        case 126: // Up Arrow
            secondaryBarPanel.activateKeyboardNavigationIfNeeded()
            secondaryBarNavigationState.moveVertical(rowDelta: -1, rows: layout.rows)
            return true
        case 125: // Down Arrow
            secondaryBarPanel.activateKeyboardNavigationIfNeeded()
            secondaryBarNavigationState.moveVertical(rowDelta: 1, rows: layout.rows)
            return true
        case 36, 49: // Return / Space
            guard secondaryBarNavigationState.isKeyboardFocusVisible,
                  let idx = secondaryBarNavigationState.focusedIndex,
                  idx >= 0 && idx < secondaryItems.count else {
                return false
            }
            let kind: SecondaryClickKind = event.modifierFlags.contains(.control) ? .right : .left
            handleSecondaryItemClick(item: secondaryItems[idx], kind: kind)
            return true
        default:
            return false
        }
    }

    /// 分层点击转发（带互斥防重入与退出取消守卫）
    private func handleSecondaryItemClick(item: ScannedMenuBarItem, kind: SecondaryClickKind) {
        guard !isTerminating, activeClickForwardTask == nil else {
            return
        }
        guard let geometry = currentActiveGeometry() else {
            return
        }
        let axElement = axElementsByKey[item.itemKey]

        activeClickForwardTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.activeClickForwardTask = nil
            }

            let outcome = await self.clickForwarder.forwardClick(
                item: item,
                axElement: axElement,
                kind: kind,
                geometry: geometry,
                beforeVisibleExpand: { [weak self] in
                    self?.closeSecondaryBar(animated: false)
                },
                expandCurtain: { [weak self] in
                    guard let self, !self.isTerminating else { return }
                    self.setCurtainStateAndSync(.expanded)
                }
            )

            guard !self.isTerminating, !Task.isCancelled else { return }

            switch outcome {
            case .axPressSucceeded:
                self.closeSecondaryBar(animated: false)
            case .forwardedInVisibleZone, .fellBackToInPlaceExpand:
                // 保持分隔符短暂展开直至用户完成菜单操作点击外部或按 Esc 后自动归位
                self.installInPlaceAutoCollapseMonitors()
            case .cancelled:
                break
            }
        }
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
        guard !isTerminating, operationalMode != .blockedOnboarding, !isOrganizingTopBar, !item.isSystemLocked else {
            return
        }
        // 先设置 promoteToVisibleItem 再取消在途收起/刷新任务，确保被取消任务的 defer 不会误合幕布
        promoteToVisibleItem = item
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
        isRefreshingSecondaryIcons = false
        closeSecondaryBar(animated: false)
        removeInPlaceAutoCollapseMonitors()
        setCurtainStateAndSync(.expanded)
    }

    func finishPromoteToVisible() {
        promoteToVisibleItem = nil
        collapseInPlaceExpand()
        refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
    }

    func cancelPromoteToVisible(captureBeforeCollapse: Bool = true) {
        promoteToVisibleItem = nil
        if statusBarManager.curtainState == .expanded {
            collapseInPlaceExpand(captureBeforeCollapse: captureBeforeCollapse)
        }
    }

    /// 供 `.sheet(item:onDismiss:)` 调用：即使用户按 `Esc` 关闭浮层，也可靠归位 `curtainItem`
    func handlePromoteSheetDismissed() {
        if promoteToVisibleItem != nil {
            promoteToVisibleItem = nil
        }
        if !isOrganizingTopBar && statusBarManager.curtainState == .expanded && inPlaceCollapseMouseMonitor == nil {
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

        if isSecondaryBarOpen {
            updateSecondaryBarLayoutAndView()
        }
    }

    // MARK: - 偏好设置操作（M2）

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
            // 恢复之前的有效热键，不静默丢失原有配置
            _ = hotkeyService.register(combo: preferences.toggleHotkey)
            return
        }
        preferences.toggleHotkey = combo
        saveConfigSilently()
    }

    func setHoverToExpand(_ enabled: Bool) {
        preferences.hoverToExpand = enabled
        hoverMonitor.setEnabled(enabled && operationalMode != .blockedOnboarding)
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

    /// 注销二次确认后执行：
    /// 绝不提前移除 `triggerItem`（防止用户在系统注销弹窗点取消后应用失联）；
    /// 仅先将 `curtainItem` 临时展开还原图标，再经辅助功能发送 `⇧⌘Q`，真正清理交由系统注销触发的退出链路。
    func executeGracefulLogoutAfterConfirmation() {
        logoutFallbackHint = nil
        logoutCheckTask?.cancel()

        closeSecondaryBar(animated: false)
        if operationalMode != .blockedOnboarding {
            setCurtainStateAndSync(.expanded)
        }

        let posted = clickForwarder.triggerGracefulLogoutViaAccessibility()
        if !posted {
            logoutFallbackHint = "未能自动唤起系统注销确认窗口，请前往左上角  菜单点击“退出登录”。"
            return
        }

        // 若系统注销窗口被前台拦截未唤起，1.2s 后显式展示手动前往  菜单的降级提示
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

    /// 重置所有配置：先收起悬浮条与原位展开，再清除 config.json 与恢复系统默认间距，并显式回报任何失败
    func resetAllConfiguration() {
        resetFeedbackError = nil

        if promoteToVisibleItem != nil {
            promoteToVisibleItem = nil
        }
        organizeFinishTaskToken &+= 1
        organizeFinishTask?.cancel()
        organizeFinishTask = nil
        syncMenuBarTaskToken &+= 1
        syncMenuBarTask?.cancel()
        syncMenuBarTask = nil
        isOrganizingTopBar = false
        isFinishingOrganizeTopBar = false
        isSyncingMenuBar = false
        inPlaceCollapseCaptureTask?.cancel()
        inPlaceCollapseCaptureTask = nil
        manualRefreshTask?.cancel()
        manualRefreshTask = nil
        isRefreshingSecondaryIcons = false
        closeSecondaryBar(animated: false)
        if isInPlaceExpanded {
            removeInPlaceAutoCollapseMonitors()
            setCurtainStateAndSync(.collapsed)
        }
        iconCaptureService.clearCache()
        capturedIconsByKey.removeAll()
        iconDiskCache.clearAll()

        var errors: [String] = []
        do {
            let defaultsDoc = try configStore.resetAll()
            persistedConfigs = defaultsDoc.items
            preferences = defaultsDoc.preferences
            preferences.hasCompletedOnboarding = (operationalMode != .blockedOnboarding)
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
        refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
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
            refreshMenuBarScan(capturePreviewIcons: false)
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
        refreshMenuBarScan(capturePreviewIcons: true)
    }

    func handleSettingsWindowClosed() {
        previewCaptureTask?.cancel()
        previewCaptureTask = nil
        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }
    }

    // MARK: - 内部绑定与辅助方法

    private func bindServiceCallbacks() {
        statusBarManager.onLeftClick = { [weak self] in
            // 鼠标点击触发图标呼出不抢键盘焦点（AC-16）
            self?.handlePrimaryToggle(activateKeyboardFocus: false)
        }
        statusBarManager.onToggleInPlaceExpand = { [weak self] in
            self?.toggleInPlaceExpand()
        }
        statusBarManager.onOpenSettings = { [weak self] in
            self?.openSettingsWindow(tab: nil)
        }
        statusBarManager.onOpenPermissionsRecovery = { [weak self] in
            self?.openSettingsWindow(tab: .permissionsAbout)
        }
        statusBarManager.onQuitRequested = { [weak self] in
            self?.requestQuitApplication()
        }
        statusBarManager.onBeforeCurtainCollapse = { [weak self] in
            await self?.performPreCollapseOnScreenCapture()
        }

        hotkeyService.onTrigger = { [weak self] in
            // 全局快捷键呼出时允许接管面板键盘导航
            self?.handlePrimaryToggle(activateKeyboardFocus: true)
        }

        iconCaptureService.onPermissionDenied = { [weak self] in
            self?.syncPermissionsAndRuntimeState()
        }

        hoverMonitor.onHoverExpand = { [weak self] in
            guard let self, !self.isTerminating, !self.isSecondaryBarOpen, !self.isInPlaceExpanded else {
                return
            }
            self.handlePrimaryToggle()
        }
        hoverMonitor.evaluateBlankHoverEligibility = { [weak self] appKitPoint in
            self?.isPointInTopMenuBarBlankZone(appKitPoint) ?? false
        }
    }

    /// 基于光标当前所在屏幕精确判定顶部菜单栏空白区：
    /// - 闭区间兼容顶部边缘 `y == screen.frame.maxY`
    /// - 读取前台应用 `AXMenuBar` 最大 `maxX` 作为左边界（读取失败跳过，无硬编码 340pt）
    private func isPointInTopMenuBarBlankZone(_ appKitPoint: CGPoint) -> Bool {
        guard !isTerminating, operationalMode != .blockedOnboarding else { return false }
        guard !isSecondaryBarOpen, !isInPlaceExpanded, promoteToVisibleItem == nil else { return false }
        guard let screen = permissionService.screen(containingAppKitPoint: appKitPoint),
              let geometry = permissionService.readScreenGeometry(for: screen) else {
            return false
        }

        let menuBarBottomY = Double(screen.frame.maxY) - geometry.menuBarHeight
        let y = Double(appKitPoint.y)
        guard y >= menuBarBottomY && y <= Double(screen.frame.maxY) else {
            return false
        }

        // 严逻辑 #8：动态读取前台应用左侧菜单栏右边界；无法读取时直接跳过本次悬停触发
        guard let leftMenuMaxX = scanner.frontmostAppMenuBarMaxX(on: screen.frame) else {
            return false
        }

        let x = Double(appKitPoint.x)
        if x <= leftMenuMaxX + 4.0 {
            return false
        }
        if let notchRange = geometry.notchRangeX, notchRange.contains(x) {
            return false
        }

        // 若触发图标位于当前屏幕，避开其右侧区域
        if let triggerFrame = statusBarManager.triggerWindowFrameInAppKit(),
           screen.frame.intersects(triggerFrame),
           x >= Double(triggerFrame.minX) - 4.0 {
            return false
        }
        for item in visibleItems {
            if x >= Double(item.bounds.minX) - 4.0 && x <= Double(item.bounds.maxX) + 4.0 {
                return false
            }
        }
        return true
    }

    private func currentActiveGeometry() -> ScreenMenuBarGeometry? {
        if let triggerFrame = statusBarManager.triggerWindowFrameInAppKit(),
           let screen = permissionService.screen(forMenuBarWindowFrame: triggerFrame) {
            return permissionService.readScreenGeometry(for: screen)
        }
        return permissionService.readScreenGeometry()
    }

    /// 原位展开 / Tier 2 自动收起监听：
    /// - 鼠标使用 `.leftMouseUp` / `.rightMouseUp` 并排除点击所在屏菜单栏与第三方 Popover/菜单浮层，避免误杀第三方菜单
    /// - 键盘严禁全局 `.keyDown`（零输入监控权限），改为临时 Carbon `Esc` 热键 + 本地 `.keyDown` 监听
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

        // 补充本地鼠标抬起监听：点击 BarDeck 自身设置窗/引导窗（非触发图标本身）同样自动收起原位展开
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
            if event.keyCode == 53 { // Escape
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

        // 按点击坐标所在屏幕判断菜单栏区域（兼容纵向多屏）
        if let clickedScreen = permissionService.screen(containingAppKitPoint: appKitPoint),
           let clickedGeo = permissionService.readScreenGeometry(for: clickedScreen) {
            let menuBarBottom = Double(clickedScreen.frame.maxY) - clickedGeo.menuBarHeight
            if Double(appKitPoint.y) >= menuBarBottom && Double(appKitPoint.y) <= Double(clickedScreen.frame.maxY) {
                return
            }
        }

        // 命中第三方已弹出的菜单或 Popover 浮层时不提前推走宿主图标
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
        // 统一经由 SectionReconciler.configsForDiskPersistence 剔除临时 unattributed::wid::*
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
