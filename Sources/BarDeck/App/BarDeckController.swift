import AppKit
import ApplicationServices
import BarDeckCore
import Foundation
import SwiftUI

/// BarDeck `@MainActor` 唯一状态协调器：
/// 统筹权限状态机、双 `NSStatusItem`、Layer 25 扫描对账、纯内存并发抓图、二级悬浮条、引导窗与 3 Tab 设置窗。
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
    @Published var isInPlaceExpanded: Bool = false
    @Published var isSpacingSupported: Bool
    @Published var showSpacingNoticeBanner: Bool = false
    @Published var spacingFeedbackError: String?
    @Published var logoutFallbackHint: String?
    @Published var promoteToVisibleItem: ScannedMenuBarItem?
    @Published var loginItemError: String?

    let configStore: ConfigStore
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
    private var secondaryRefreshTask: Task<Void, Never>?
    private var inPlaceCollapseMouseMonitor: Any?
    private var inPlaceCollapseKeyMonitor: Any?

    private lazy var secondaryBarPanel: SecondaryBarPanel = {
        let panel = SecondaryBarPanel()
        panel.onDismissRequested = { [weak self] in
            self?.closeSecondaryBar()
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
        self.iconCaptureService = IconCaptureService(permissionService: resolvedPermissionService)
        self.statusBarManager = resolvedStatusBarManager
        self.clickForwarder = ClickForwarder(scanner: resolvedScanner, permissionService: resolvedPermissionService)
        self.hotkeyService = resolvedHotkeyService
        self.hoverMonitor = resolvedHoverMonitor

        let loadedDocument: BarDeckConfigDocument
        do {
            loadedDocument = try configStore.load()
        } catch {
            NSLog("BarDeck failed to load config.json, using default config: %@", "\(error)")
            loadedDocument = .default
        }

        var prefs = loadedDocument.preferences
        prefs.launchAtLogin = loginItemManager.isEnabled
        if spacingManager.isSupported {
            prefs.spacingPreset = spacingManager.detectCurrentPreset()
        }

        let snapshot = resolvedPermissionService.currentSnapshot()
        self.preferences = prefs
        self.persistedConfigs = loadedDocument.items
        self.permissionSnapshot = snapshot
        self.operationalMode = snapshot.operationalMode
        self.isSpacingSupported = spacingManager.isSupported

        bindServiceCallbacks()
    }

    // MARK: - 生命周期启动与安全退出

    func start() {
        syncPermissionsAndRuntimeState()

        hotkeyService.register(combo: preferences.toggleHotkey)
        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode != .blockedOnboarding)

        if operationalMode == .blockedOnboarding || !preferences.hasCompletedOnboarding {
            openOnboardingWindow()
        } else {
            refreshMenuBarScan(capturePreviewIcons: false)
        }
    }

    /// 退出前强制同步释放全部分隔符与后台监听（AC-13 安全红线）
    func prepareForTermination() {
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        permissionService.stopOnboardingPolling()
        removeInPlaceAutoCollapseMonitors()
        hoverMonitor.stopMonitoring()
        hotkeyService.unregisterAll()
        secondaryBarPanel.teardown()
        iconCaptureService.clearCache()
        capturedIconsByKey.removeAll()
        statusBarManager.teardownAllAndRestoreMenuBar()
    }

    func requestQuitApplication() {
        prepareForTermination()
        NSApp.terminate(nil)
    }

    // MARK: - 权限状态机与实时同步

    func syncPermissionsAndRuntimeState() {
        let snapshot = permissionService.currentSnapshot()
        let previousMode = operationalMode
        permissionSnapshot = snapshot
        operationalMode = snapshot.operationalMode

        // 若屏幕录制权限在运行期被撤销（含月度复审拒绝），立即无崩溃关闭悬浮条并平滑降级
        if operationalMode != .full && isSecondaryBarOpen {
            closeSecondaryBar(animated: false)
        }

        statusBarManager.configure(
            mode: operationalMode,
            iconStyle: preferences.triggerIconStyle,
            isSecondaryBarOpen: isSecondaryBarOpen
        )
        isInPlaceExpanded = (statusBarManager.curtainState == .expanded)

        hoverMonitor.setEnabled(preferences.hoverToExpand && operationalMode != .blockedOnboarding)

        if previousMode == .blockedOnboarding && operationalMode != .blockedOnboarding {
            refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
        }
    }

    func handleScreenParametersChanged() {
        guard isSecondaryBarOpen else { return }
        updateSecondaryBarLayoutAndView()
    }

    func handleSystemWake() {
        syncPermissionsAndRuntimeState()
    }

    // MARK: - 核心触发入口（左键 / 快捷键 / 悬停）

    func handlePrimaryToggle() {
        syncPermissionsAndRuntimeState()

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
                openSecondaryBar()
            }
        }
    }

    func toggleInPlaceExpand() {
        syncPermissionsAndRuntimeState()
        guard operationalMode != .blockedOnboarding else {
            openOnboardingWindow()
            return
        }

        if isSecondaryBarOpen {
            closeSecondaryBar(animated: false)
        }

        if statusBarManager.curtainState == .expanded {
            collapseInPlaceExpand()
        } else {
            enterInPlaceExpand(installAutoCollapse: true)
        }
    }

    private func enterInPlaceExpand(installAutoCollapse: Bool) {
        statusBarManager.setCurtainState(.expanded)
        isInPlaceExpanded = true
        if installAutoCollapse {
            installInPlaceAutoCollapseMonitors()
        }
    }

    private func collapseInPlaceExpand() {
        removeInPlaceAutoCollapseMonitors()
        statusBarManager.setCurtainState(.collapsed)
        isInPlaceExpanded = false
    }

    // MARK: - 状态栏扫描与 SSOT 对账

    func refreshMenuBarScan(capturePreviewIcons: Bool) {
        syncPermissionsAndRuntimeState()

        let geometry = currentActiveGeometry()
        let scanOutput = scanner.scan(accessibilityTrusted: permissionSnapshot.accessibilityTrusted)
        let triggerMinX = statusBarManager.triggerMinXInCG(fallbackScreenMaxX: Double(geometry.screenFrame.maxX))
        let ownWindowIDs = statusBarManager.ownWindowIDs()

        let reconciled = SectionReconciler.reconcile(
            scanned: scanOutput.items,
            persisted: persistedConfigs,
            triggerMinX: triggerMinX,
            ownWindowIDs: ownWindowIDs
        )

        axElementsByKey = scanOutput.axElementsByKey
        appIconsByKey = scanOutput.appIconsByKey
        visibleItems = reconciled.visibleItems
        secondaryItems = reconciled.secondaryItems
        hiddenItems = reconciled.hiddenItems
        persistedConfigs = reconciled.updatedPersistedConfigs
        saveConfigSilently()

        if capturePreviewIcons && operationalMode == .full {
            let previewTargets = reconciled.secondaryItems + reconciled.hiddenItems
            Task { @MainActor [weak self] in
                guard let self else { return }
                let captured = await self.iconCaptureService.captureSecondaryItems(previewTargets, geometry: geometry)
                self.capturedIconsByKey = captured
            }
        }
    }

    // MARK: - 二级悬浮条生命周期与并发抓图刷新

    func openSecondaryBar() {
        guard operationalMode == .full else {
            handlePrimaryToggle()
            return
        }

        if isInPlaceExpanded {
            collapseInPlaceExpand()
        }

        let geometry = currentActiveGeometry()
        refreshMenuBarScan(capturePreviewIcons: false)

        isSecondaryBarOpen = true
        statusBarManager.updateSecondaryBarOpenState(true)

        // 先按当前扫描尺寸立即呈现框架，并随即并发抓图填充首帧（目标 <= 200ms）
        let initialLayout = buildSecondaryBarLayout(geometry: geometry)
        let initialView = makeSecondaryBarView(layout: initialLayout, backingScale: geometry.backingScaleFactor)
        secondaryBarPanel.present(rootView: initialView, layout: initialLayout)

        let itemsToCapture = secondaryItems
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !itemsToCapture.isEmpty {
                let captured = await self.iconCaptureService.captureSecondaryItems(itemsToCapture, geometry: geometry)
                guard !Task.isCancelled, self.isSecondaryBarOpen else { return }
                self.capturedIconsByKey = captured
                self.updateSecondaryBarLayoutAndView()
            }

            // 悬浮条保持打开期间每 1.5s 轻量刷新，收起时立即取消确保待机 CPU ≈ 0%
            while !Task.isCancelled && self.isSecondaryBarOpen {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard !Task.isCancelled, self.isSecondaryBarOpen else { break }

                let latestSnapshot = self.permissionService.currentSnapshot()
                if latestSnapshot.operationalMode != .full {
                    self.syncPermissionsAndRuntimeState()
                    break
                }

                let activeGeo = self.currentActiveGeometry()
                if !self.secondaryItems.isEmpty {
                    let refreshed = await self.iconCaptureService.captureSecondaryItems(
                        self.secondaryItems,
                        geometry: activeGeo
                    )
                    guard !Task.isCancelled, self.isSecondaryBarOpen else { break }
                    self.capturedIconsByKey = refreshed
                    self.updateSecondaryBarLayoutAndView()
                }
            }
        }
    }

    func closeSecondaryBar(animated: Bool = true) {
        secondaryRefreshTask?.cancel()
        secondaryRefreshTask = nil
        isSecondaryBarOpen = false
        secondaryBarPanel.dismiss(animated: animated)
        statusBarManager.updateSecondaryBarOpenState(false)

        // 若设置窗也未打开，立即清空纯内存图标缓存
        if settingsWindowController?.window?.isVisible != true {
            iconCaptureService.clearCache()
            capturedIconsByKey.removeAll()
        }
    }

    private func updateSecondaryBarLayoutAndView() {
        let geometry = currentActiveGeometry()
        let layout = buildSecondaryBarLayout(geometry: geometry)
        let view = makeSecondaryBarView(layout: layout, backingScale: geometry.backingScaleFactor)
        secondaryBarPanel.updateContent(rootView: view, layout: layout)
    }

    private func buildSecondaryBarLayout(geometry: ScreenMenuBarGeometry) -> SecondaryBarLayoutResult {
        let triggerFrame = statusBarManager.triggerWindowFrameInAppKit()
        let triggerCenterX = triggerFrame.map { Double($0.midX) } ?? (Double(geometry.screenFrame.maxX) - 120.0)
        let widths = secondaryItems.map { item -> Double in
            if let captured = capturedIconsByKey[item.itemKey] {
                return captured.logicalWidth
            }
            return max(18.0, Double(item.bounds.width))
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
            let rawWidth = captured?.logicalWidth ?? max(18.0, Double(item.bounds.width))
            return SecondaryBarDisplayItem(
                item: item,
                capturedIcon: captured,
                fallbackAppIcon: appIconsByKey[item.itemKey],
                slotWidth: BarLayoutCalculator.slotWidth(forCapturedWidth: rawWidth)
            )
        }
        return SecondaryBarView(
            items: displayItems,
            layout: layout,
            backingScaleFactor: backingScale,
            onItemClick: { [weak self] item, kind in
                self?.handleSecondaryItemClick(item: item, kind: kind)
            },
            onInPlaceExpand: { [weak self] in
                self?.closeSecondaryBar(animated: false)
                self?.enterInPlaceExpand(installAutoCollapse: true)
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

    private func handleSecondaryItemClick(item: ScannedMenuBarItem, kind: SecondaryClickKind) {
        let geometry = currentActiveGeometry()
        let axElement = axElementsByKey[item.itemKey]

        Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await self.clickForwarder.forwardClick(
                item: item,
                axElement: axElement,
                kind: kind,
                geometry: geometry,
                beforeVisibleExpand: { [weak self] in
                    self?.closeSecondaryBar(animated: false)
                },
                expandCurtain: { [weak self] in
                    self?.statusBarManager.setCurtainState(.expanded)
                    self?.isInPlaceExpanded = true
                }
            )

            switch outcome {
            case .axPressSucceeded:
                self.closeSecondaryBar(animated: false)
            case .forwardedInVisibleZone, .fellBackToInPlaceExpand:
                // 保持分隔符短暂展开直至用户完成菜单操作点击外部或按 Esc 后自动归位
                self.installInPlaceAutoCollapseMonitors()
            }
        }
    }

    // MARK: - 设置页 0ms 逻辑分组、调序与「移到顶部常驻」引导

    func moveItem(itemKey: String, to targetSection: MenuBarSection, at targetIndex: Int? = nil) {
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
        let result = SectionReconciler.nudgeItem(itemKey: itemKey, offset: offset, in: persistedConfigs)
        applyMutationResult(result)
    }

    func beginPromoteToVisible(item: ScannedMenuBarItem) {
        guard !item.isSystemLocked else { return }
        if isSecondaryBarOpen {
            closeSecondaryBar(animated: false)
        }
        removeInPlaceAutoCollapseMonitors()
        promoteToVisibleItem = item
        statusBarManager.setCurtainState(.expanded)
        isInPlaceExpanded = true
    }

    func finishPromoteToVisible() {
        promoteToVisibleItem = nil
        collapseInPlaceExpand()
        refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
    }

    func cancelPromoteToVisible() {
        promoteToVisibleItem = nil
        collapseInPlaceExpand()
    }

    private func applyMutationResult(_ result: Result<[MenuBarItemConfig], SectionMutationError>) {
        guard case .success(let updatedConfigs) = result else {
            return
        }
        persistedConfigs = updatedConfigs
        saveConfigSilently()

        // 按新逻辑顺序 0ms 即时重排内存视图数组，不重扫不闪烁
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
        preferences.toggleHotkey = combo
        hotkeyService.register(combo: combo)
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
    }

    /// 注销二次确认后执行：先同步还原菜单栏，再经辅助功能发送系统原生 `⇧⌘Q`（零 AppleEvents 权限）
    func executeGracefulLogoutAfterConfirmation() {
        logoutFallbackHint = nil
        statusBarManager.teardownAllAndRestoreMenuBar()
        let posted = clickForwarder.triggerGracefulLogoutViaAccessibility()
        if !posted {
            logoutFallbackHint = "未能自动唤起系统注销确认窗口，请前往左上角  菜单点击“退出登录”。"
            statusBarManager.configure(
                mode: operationalMode,
                iconStyle: preferences.triggerIconStyle,
                isSecondaryBarOpen: isSecondaryBarOpen
            )
        }
    }

    /// 重置所有配置（清除 config.json、恢复系统默认间距、清空快捷键与内存记忆）
    func resetAllConfiguration() {
        do {
            let defaultsDoc = try configStore.resetAll()
            persistedConfigs = defaultsDoc.items
            preferences = defaultsDoc.preferences
            preferences.hasCompletedOnboarding = (operationalMode != .blockedOnboarding)
            hotkeyService.register(combo: nil)
            hoverMonitor.setEnabled(false)
            if loginItemManager.isEnabled {
                try? loginItemManager.setEnabled(false)
            }
            if spacingManager.isSupported {
                try? spacingManager.restoreSystemDefault()
            }
            showSpacingNoticeBanner = false
            spacingFeedbackError = nil
            logoutFallbackHint = nil
            statusBarManager.configure(
                mode: operationalMode,
                iconStyle: preferences.triggerIconStyle,
                isSecondaryBarOpen: false
            )
            refreshMenuBarScan(capturePreviewIcons: settingsWindowController?.window?.isVisible == true)
        } catch {
            NSLog("BarDeck resetAllConfiguration error: %@", "\(error)")
        }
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
        if isSecondaryBarOpen {
            closeSecondaryBar(animated: false)
        }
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
        if promoteToVisibleItem != nil {
            cancelPromoteToVisible()
        }
        if !isSecondaryBarOpen {
            iconCaptureService.clearCache()
            capturedIconsByKey.removeAll()
        }
    }

    // MARK: - 内部绑定与辅助方法

    private func bindServiceCallbacks() {
        statusBarManager.onLeftClick = { [weak self] in
            self?.handlePrimaryToggle()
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

        hotkeyService.onTrigger = { [weak self] in
            self?.handlePrimaryToggle()
        }

        hoverMonitor.onHoverExpand = { [weak self] in
            guard let self, !self.isSecondaryBarOpen, !self.isInPlaceExpanded else { return }
            self.handlePrimaryToggle()
        }
        hoverMonitor.evaluateBlankHoverEligibility = { [weak self] appKitPoint in
            self?.isPointInTopMenuBarBlankZone(appKitPoint) ?? false
        }
    }

    private func isPointInTopMenuBarBlankZone(_ appKitPoint: CGPoint) -> Bool {
        guard operationalMode != .blockedOnboarding else { return false }
        guard !isSecondaryBarOpen, !isInPlaceExpanded, promoteToVisibleItem == nil else { return false }
        guard let screen = permissionService.screen(containingAppKitPoint: appKitPoint) else { return false }

        let geometry = permissionService.readScreenGeometry(for: screen)
        let menuBarBottomY = Double(screen.frame.maxY) - geometry.menuBarHeight
        guard Double(appKitPoint.y) >= menuBarBottomY && Double(appKitPoint.y) <= Double(screen.frame.maxY) else {
            return false
        }

        let x = Double(appKitPoint.x)
        // 避开左侧应用菜单区域与刘海区域
        let leftReserveEnd = Double(screen.frame.minX) + 340.0
        if x < leftReserveEnd {
            return false
        }
        if let notchRange = geometry.notchRangeX, notchRange.contains(x) {
            return false
        }

        // 避开已知物理可见状态栏图标与触发图标自身
        if let triggerFrame = statusBarManager.triggerWindowFrameInAppKit(),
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

    private func currentActiveGeometry() -> ScreenMenuBarGeometry {
        if let triggerFrame = statusBarManager.triggerWindowFrameInAppKit(),
           let screen = permissionService.screen(containingAppKitPoint: CGPoint(x: triggerFrame.midX, y: triggerFrame.midY)) {
            return permissionService.readScreenGeometry(for: screen)
        }
        return permissionService.readScreenGeometry()
    }

    private func installInPlaceAutoCollapseMonitors() {
        removeInPlaceAutoCollapseMonitors()

        inPlaceCollapseMouseMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            let point = NSEvent.mouseLocation
            Task { @MainActor [weak self] in
                guard let self, self.isInPlaceExpanded, self.promoteToVisibleItem == nil else { return }
                let geo = self.currentActiveGeometry()
                let menuBarBottom = Double(geo.screenFrame.maxY) - geo.menuBarHeight
                // 点击顶部菜单栏自身时允许用户点选已展开图标；点击菜单栏外部自动收起恢复
                if Double(point.y) < menuBarBottom {
                    self.collapseInPlaceExpand()
                }
            }
        }

        inPlaceCollapseKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                Task { @MainActor [weak self] in
                    guard let self, self.isInPlaceExpanded, self.promoteToVisibleItem == nil else { return }
                    self.collapseInPlaceExpand()
                }
            }
        }
    }

    private func removeInPlaceAutoCollapseMonitors() {
        if let monitor = inPlaceCollapseMouseMonitor {
            NSEvent.removeMonitor(monitor)
            inPlaceCollapseMouseMonitor = nil
        }
        if let monitor = inPlaceCollapseKeyMonitor {
            NSEvent.removeMonitor(monitor)
            inPlaceCollapseKeyMonitor = nil
        }
    }

    private func saveConfigSilently() {
        let document = BarDeckConfigDocument(
            preferences: preferences,
            items: persistedConfigs
        )
        do {
            try configStore.save(document)
        } catch {
            NSLog("BarDeck failed to save config.json: %@", "\(error)")
        }
    }
}
