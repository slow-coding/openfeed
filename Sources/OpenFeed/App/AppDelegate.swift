import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = FeedStore()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var ticker: Timer?
    private var isRefreshing = false
    private var observers: [AnyCancellable] = []
    private let preview = PreviewController()
    private lazy var tip = HoverTip(text: { [weak self] in self?.tooltip() ?? "" },
                                   anchor: { [weak self] in self?.statusButtonFrame })
    private var prefsWindow: PreferencesWindowController?
    private var hoverWork: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        FeedStore.shared = store
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                DispatchQueue.main.async { self?.render() }
            }
            .store(in: &observers)
        store.$hoveredID
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.schedulePreview() }
            .store(in: &observers)
        setupStatusItem()
        setupPopover()
        tip.start()
        observe()
        render()
        tick()

        // 第一次跑、盘上一份都没有：先拉一批，拉完自己弹一次面板，别让人对着一个空图标猜。
        if store.snapshot.items.isEmpty {
            Task {
                await refresh(manual: false)
                if !store.snapshot.items.isEmpty { togglePopover() }
            }
        }

        if UserDefaults.standard.object(forKey: "autoStart") == nil {
            if LoginItem.enable() { UserDefaults.standard.set(true, forKey: "autoStart") }
        } else if UserDefaults.standard.bool(forKey: "autoStart"), !LoginItem.isEnabled {
            LoginItem.enable()
        }

        if CommandLine.arguments.contains("--demo-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.togglePopover() }
        }

        // 自检：真开一次面板，报出它有没有弹出来、多大、状态栏那一格多宽。
        if CommandLine.arguments.contains("--self-check-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                self.togglePopover()
                var previewProbe = "hidden"
                if let first = self.store.sections().first?.items.first,
                   let window = self.popover.contentViewController?.view.window {
                    self.preview.show(item: first, beside: window) { _ in }
                    previewProbe = "\(self.preview.frameDescription) shown=\(self.preview.isShown)"
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
                    let button = self.statusItem.button
                    let report: [String: Any] = [
                        "popoverShown": self.popover.isShown,
                        "popoverSize": "\(self.popover.contentSize)",
                        "viewFrame": self.popover.contentViewController?.view.frame.debugDescription ?? "nil",
                        "statusWidth": button?.frame.width ?? -1,
                        "statusHeight": button?.frame.height ?? -1,
                        "title": button?.attributedTitle.string ?? "",
                        "imageSize": button?.image.map { "\($0.size)" } ?? "nil",
                        "items": self.store.items.count,
                        "unread": self.store.unread(todayOnly: true),
                        "previewAtShow": previewProbe,
                        "previewStillShown": self.preview.isShown,
                        "cache": self.store.cacheText,
                        "pairs": self.store.prefs.pairs
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: report,
                                                              options: [.prettyPrinted, .sortedKeys]) {
                        FileHandle.standardOutput.write(data)
                        FileHandle.standardOutput.write("\n".data(using: .utf8)!)
                    }
                    exit(0)
                }
            }
        }
    }

    // MARK: - 状态栏

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.target = self
        button.action = #selector(statusClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
    }

    private func render() {
        guard let button = statusItem.button else { return }
        button.image = StatusIcon.image()
        button.imagePosition = .imageLeading
        let unread = store.unread(todayOnly: true)
        if unread > 0 {
            let text = unread > 20 ? "20+" : "\(unread)"
            button.attributedTitle = NSAttributedString(
                string: text,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
                    .foregroundColor: NSColor.labelColor,
                    .baselineOffset: 0.5
                ]
            )
        } else {
            button.attributedTitle = NSAttributedString(string: "")
        }
        tip.refreshIfShown()
    }

    private var statusButtonFrame: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func tooltip() -> String {
        if case .running(let text) = store.phase { return text }
        guard let last = store.snapshot.lastSuccessAt else { return L.t("OpenFeed · 还没拉过", "OpenFeed · not fetched yet") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L.isEN ? "en_US_POSIX" : "zh_Hans_CN")
        formatter.dateFormat = L.isEN ? "MMM d HH:mm" : "M月d日 HH:mm"
        let clock = "\(String(format: "%02d", store.config.hour)):00"
        let stamp = formatter.string(from: last)
        return L.t("OpenFeed · 上次 \(stamp) · 每天 \(clock)",
                   "OpenFeed · last \(stamp) · daily at \(clock)")
    }

    @objc private func statusClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu(anchor: nil)
        } else {
            togglePopover()
        }
    }

    // MARK: - 面板

    private func setupPopover() {
        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: T.width, height: T.height)
        let root = FeedPanel(
            store: store,
            onOpen: { [weak self] item in
                NSWorkspace.shared.open(item.url)
                self?.popover.performClose(nil)
            },
            onRefresh: { [weak self] in
                Task { await self?.refresh(manual: true) }
            },
            onMenu: { [weak self] anchor in
                self?.showMenu(anchor: anchor)
            },
            onPullSignals: { [weak self] in
                Task { await self?.pullSignals() }
            }
        )
        popover.contentViewController = NSHostingController(rootView: root)
        // 面板自己关掉（点外面 / 按 Esc）时，左边那张卡一起收
        NotificationCenter.default.addObserver(forName: NSPopover.didCloseNotification,
                                               object: popover, queue: .main) { [weak self] _ in
            self?.preview.hide()
        }
    }

    private func togglePopover() {
        tip.hide()
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            preview.hide()
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// 悬停 180ms 才弹：划过一路不闪。
    private func schedulePreview() {
        hoverWork?.cancel()
        guard let item = store.hoveredItem else {
            // 鼠标可能是从这一行走向左边那张卡：别当场收，交给预览窗的计时器判断。
            return
        }
        guard popover.isShown else {
            preview.hide()
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, let window = self.popover.contentViewController?.view.window else { return }
            self.preview.show(item: item, beside: window, onOpen: { [weak self] item in
                guard let self else { return }
                self.store.markVisited(item)
                NSWorkspace.shared.open(item.url)
                self.popover.performClose(nil)
                self.preview.hide()
            }, onRate: { [weak self] item, stars in
                self?.store.setRating(stars, for: item)
            }, isSaved: { [weak self] item in
                self?.store.isSaved(item.id) ?? false
            }, onBookmark: { [weak self] item in
                self?.store.toggleSaved(item)
            })
        }
        hoverWork = work
        // 卡已经开着的时候立刻换内容——往下滑的时候，划到哪一条就该是哪一条；
        // 只有第一次弹出才留 0.12 秒，免得鼠标路过整个列表时挨个闪。
        if preview.isShown {
            work.perform()
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
        }
    }

    // MARK: - 菜单

    private func showMenu(anchor: NSView?) {
        let menu = NSMenu()

        let refreshItem = NSMenuItem(title: L.t("现在拉取", "Fetch now"), action: #selector(menuRefresh), keyEquivalent: "r")
        refreshItem.target = self
        refreshItem.isEnabled = !store.phase.isRunning
        menu.addItem(refreshItem)

        // 外网那一路：不自动跑，只有这一下。源清单摆在子菜单里，看得见改的是哪些。
        let signalMenu = NSMenu()
        let pullItem = NSMenuItem(title: L.t("现在抽一次", "Pull once now"),
                                  action: #selector(menuPullSignals), keyEquivalent: "")
        pullItem.target = self
        pullItem.isEnabled = !store.signalPhase.isRunning
        signalMenu.addItem(pullItem)
        signalMenu.addItem(.separator())
        let sources = Signals.sources(store.config.signals)
        if sources.isEmpty {
            let empty = NSMenuItem(title: L.t("没有配源", "no sources configured"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            signalMenu.addItem(empty)
        }
        for source in sources {
            let item = NSMenuItem(title: source.name, action: nil, keyEquivalent: "")
            item.isEnabled = false
            signalMenu.addItem(item)
        }
        if let last = store.snapshot.lastSignalAt {
            signalMenu.addItem(.separator())
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: L.isEN ? "en_US_POSIX" : "zh_Hans_CN")
            formatter.dateFormat = L.isEN ? "MMM d HH:mm" : "M月d日 HH:mm"
            let report = NSMenuItem(
                title: L.t("\(formatter.string(from: last)) 抽到 \(store.snapshot.signalFound) 条",
                          "\(formatter.string(from: last)) pulled \(store.snapshot.signalFound)"),
                action: nil, keyEquivalent: "")
            report.isEnabled = false
            signalMenu.addItem(report)
        }
        let signalItem = NSMenuItem(title: L.t("外网源 · 抽一次", "External sources · pull once"), action: nil, keyEquivalent: "e")
        signalItem.submenu = signalMenu
        menu.addItem(signalItem)

        let readItem = NSMenuItem(title: L.t("全部标为已读", "Mark all as read"), action: #selector(menuMarkRead), keyEquivalent: "")
        readItem.target = self
        menu.addItem(readItem)
        menu.addItem(.separator())

        let autoItem = NSMenuItem(title: L.t("开机自启", "Launch at login"), action: #selector(menuToggleAutoStart), keyEquivalent: "")
        autoItem.target = self
        autoItem.state = LoginItem.isEnabled ? .on : .off
        menu.addItem(autoItem)

        let hourMenu = NSMenu()
        for hour in 6...14 {
            let item = NSMenuItem(title: String(format: "%02d:00", hour), action: #selector(menuSetHour(_:)), keyEquivalent: "")
            item.target = self
            item.tag = hour
            item.state = hour == store.config.hour ? .on : .off
            hourMenu.addItem(item)
        }
        let hourItem = NSMenuItem(title: L.t("每天拉取时间", "Fetch time"), action: nil, keyEquivalent: "")
        hourItem.submenu = hourMenu
        menu.addItem(hourItem)

        // 语言：菜单里就能切，不用去改 config.json。
        let langMenu = NSMenu()
        let options: [(code: String, title: String)] = [
            ("", L.t("跟随系统", "Follow system")),
            ("en", "English"),
            ("zh", "中文")
        ]
        for option in options {
            let item = NSMenuItem(title: option.title, action: #selector(menuSetLanguage(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = option.code
            item.state = store.config.uiLang == option.code ? .on : .off
            langMenu.addItem(item)
        }
        let langItem = NSMenuItem(title: L.t("语言", "Language"), action: nil, keyEquivalent: "")
        langItem.submenu = langMenu
        menu.addItem(langItem)

        menu.addItem(.separator())

        let configItem = NSMenuItem(title: L.t("打开关注列表…", "Open watch list…"), action: #selector(menuOpenConfig), keyEquivalent: "")
        configItem.target = self
        menu.addItem(configItem)

        let prefsItem = NSMenuItem(title: L.t("当下偏好…", "Preferences…"), action: #selector(menuPreferences), keyEquivalent: ",")
        prefsItem.target = self
        menu.addItem(prefsItem)

        let folderItem = NSMenuItem(title: L.t("打开数据文件夹", "Open data folder"), action: #selector(menuOpenFolder), keyEquivalent: "")
        folderItem.target = self
        menu.addItem(folderItem)

        let cacheItem = NSMenuItem(title: L.t("图片缓存 \(store.cacheText) · 清空", "Image cache \(store.cacheText) · clear"), action: #selector(menuClearCache), keyEquivalent: "")
        cacheItem.target = self
        menu.addItem(cacheItem)

        let resetItem = NSMenuItem(title: L.t("重置排序与偏好", "Reset ranking & preferences"), action: #selector(menuResetPrefs), keyEquivalent: "")
        resetItem.target = self
        menu.addItem(resetItem)

        let authItem = NSMenuItem(title: "GitHub：\(Auth.source)", action: nil, keyEquivalent: "")
        authItem.isEnabled = false
        menu.addItem(authItem)

        let summaryItem = NSMenuItem(title: L.t("一句话摘要：\(CoreValue.keySource)", "One-line summary: \(CoreValue.keySource)"), action: nil, keyEquivalent: "")
        summaryItem.isEnabled = false
        menu.addItem(summaryItem)

        if case .failed(let text) = store.phase {
            let errorItem = NSMenuItem(title: L.t("上次失败：\(text)", "Last failure: \(text)"), action: nil, keyEquivalent: "")
            errorItem.isEnabled = false
            menu.addItem(errorItem)
        }

        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: L.t("退出 OpenFeed", "Quit OpenFeed"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)

        if let anchor {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: anchor.bounds.minY - 2), in: anchor)
        } else if let button = statusItem.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY - 2), in: button)
        }
    }

    @objc private func menuRefresh() {
        Task { await refresh(manual: true) }
    }

    @objc private func menuPullSignals() {
        Task { await pullSignals() }
    }

    @objc private func menuMarkRead() {
        store.markAllVisited()
        render()
    }

    @objc private func menuToggleAutoStart() {
        let enable = !LoginItem.isEnabled
        if enable { LoginItem.enable() } else { LoginItem.disable() }
        UserDefaults.standard.set(enable, forKey: "autoStart")
    }

    @objc private func menuSetLanguage(_ sender: NSMenuItem) {
        store.setLanguage(sender.representedObject as? String ?? "")
        render()
    }

    @objc private func menuSetHour(_ sender: NSMenuItem) {
        store.setHour(sender.tag)
    }

    @objc private func menuClearCache() {
        store.clearCache()
    }

    @objc private func menuResetPrefs() {
        store.resetPreferences()
    }

    @objc private func menuPreferences() {
        popover.performClose(nil)
        preview.hide()
        if prefsWindow == nil { prefsWindow = PreferencesWindowController(store: store) }
        prefsWindow?.present()
    }

    @objc private func menuOpenConfig() {
        NSWorkspace.shared.open(FeedConfig.fileURL)
    }

    @objc private func menuOpenFolder() {
        NSWorkspace.shared.open(Paths.root)
    }

    // MARK: - 定时

    private func observe() {
        NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.tip.hide()
            self?.popover.performClose(nil)
            self?.preview.hide()
        }
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            self?.tick()
        }
    }

    private func tick() {
        ticker?.invalidate()
        ticker = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            self?.tick()
        }
        guard !store.phase.isRunning else { return }
        if Scheduler.isDue(lastSuccess: store.snapshot.lastSuccessAt, hour: store.config.hour) {
            Task { await refresh(manual: false) }
        }
    }

    private func refresh(manual: Bool) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await store.refresh(manual: manual)
        render()
    }

    private func pullSignals() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        await store.pullSignals()
        render()
    }
}
