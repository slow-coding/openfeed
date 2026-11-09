import SwiftUI
import AppKit

enum FeedFilter: String, CaseIterable, Identifiable {
    case all, repo, release, story, posts, saved

    var id: String { rawValue }

    var label: String {
        switch self {
        case .all: return L.t("全部", "All")
        case .repo: return L.t("仓库", "Repos")
        case .release: return L.t("版本", "Releases")
        case .story: return L.t("讨论", "Discussions")
        case .posts: return L.t("外部", "Posts")
        case .saved: return L.t("收藏", "Saved")
        }
    }

    var kind: FeedKind? {
        switch self {
        case .all, .saved: return nil
        case .repo: return .repo
        case .release: return .release
        case .story: return .story
        case .posts: return .post
        }
    }
}

struct FeedPanel: View {
    @ObservedObject var store: FeedStore
    let onOpen: (FeedItem) -> Void
    let onRefresh: () -> Void
    let onMenu: (NSView?) -> Void
    /// 手抽一次外网源。跟 GitHub 那个刷新分开：那一路上午自己跑，这一路只有手点才动。
    var onPullSignals: () -> Void = {}

    @State private var filter: FeedFilter
    @State private var dropTarget: String?
    /// 自检用：把某一行摆成悬停态
    var forceHoverID: String?
    @State private var menuAnchor = MenuAnchor()

    init(store: FeedStore,
         onOpen: @escaping (FeedItem) -> Void,
         onRefresh: @escaping () -> Void,
         onMenu: @escaping (NSView?) -> Void,
         onPullSignals: @escaping () -> Void = {},
         forceHoverID: String? = nil,
         initialFilter: FeedFilter? = nil) {
        self.store = store
        self.onOpen = onOpen
        self.onRefresh = onRefresh
        self.onMenu = onMenu
        self.onPullSignals = onPullSignals
        self.forceHoverID = forceHoverID
        // 选过的栏记在盘上：popover 关掉再开不该又跳回「全部」，
        // 也不能靠 @State 能不能活下来这种没人保证的事。
        let stored = UserDefaults.standard.string(forKey: "feedFilter").flatMap(FeedFilter.init(rawValue:))
        _filter = State(initialValue: initialFilter ?? stored ?? .all)
    }

    private var shownSections: [(day: Date, items: [FeedItem])] {
        if filter == .saved { return store.savedSections() }
        return store.sections().compactMap { section in
            guard let kind = filter.kind else { return section }
            let kept = section.items.filter { $0.kind == kind }
            return kept.isEmpty ? nil : (section.day, kept)
        }
    }

    private var totalShown: Int {
        shownSections.reduce(0) { $0 + $1.items.count }
    }

    /// 这一栏里最老的能留几天：外网帖子留得比 GitHub 那两天久。
    private var windowDays: Int {
        if filter == .posts { return store.config.signals.keepDays }
        return store.items.contains { $0.kind == .post } ? store.config.signals.keepDays : Merge.keepDays
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            filterBar
            Rectangle().fill(T.hairline).frame(height: 0.5)
            if filter != .saved, store.items.isEmpty {
                emptyState
            } else if filter == .posts, count(for: .posts) == 0 {
                emptyState
            } else {
                feed
            }
        }
        .frame(width: T.width, height: T.height)
    }

    // MARK: - 头

    private var header: some View {
        HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(filter == .saved ? L.t("收藏", "Saved") : L.t("今天", "Today"))
                    .font(.system(size: 17, weight: .semibold))
                Text(filter == .saved ? "" : statusLine)
                    .font(.system(size: T.metaSize))
                    .foregroundStyle(store.phase.isRunning ? AnyShapeStyle(T.accent) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            // 外部那一栅的「抽一次」放头里，不占 chip 那一行的宽度：
            // 六个 chip 在英文下已经搭满 428。
            if filter == .posts { pullButton }
            Button(action: onRefresh) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(.clear)
                        .frame(width: 26, height: 24)
                    if store.phase.isRunning {
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.7)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L.t("现在拉一次", "Fetch now"))
            .disabled(store.phase.isRunning)

            Button {
                onMenu(menuAnchor.view)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 26, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(L.t("更多", "More"))
            .background(MenuAnchorView(anchor: menuAnchor).frame(width: 0, height: 0))
        }
        .padding(.horizontal, T.pad)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    private var statusLine: String {
        if filter == .posts { return signalLine }
        if case .running(let text) = store.phase { return text }
        if case .failed(let text) = store.phase {
            return store.snapshot.items.isEmpty ? text : L.t("上次没拉全：\(text)", "Partial fetch: \(text)")
        }
        guard let last = store.snapshot.lastSuccessAt
        else { return L.t("还没拉过 · 每天 09:00 自动", "not fetched yet · auto at 09:00 daily") }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: L.isEN ? "en_US_POSIX" : "zh_Hans_CN")
        formatter.dateFormat = L.isEN ? "MMM d" : "M月d日"
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        let stamp = Calendar.current.isDateInToday(last) ? clock.string(from: last)
            : formatter.string(from: last)
        let fresh = L.t("\(stamp) 更新", "updated \(stamp)")
        let new = store.unread(todayOnly: true)
        let leading = new > 0 ? L.t("\(new) 条没看 · ", "\(new) unread · ") : ""
        return "\(leading)\(fresh) · " + L.t("每天 09:00 自动", "auto at 09:00 daily")
    }

    /// 外网那一路的状态：抽过就说抽到几条、哪几个源没通；没抽过就说没抽过。
    private var signalLine: String {
        if case .running(let text) = store.signalPhase { return text }
        if case .failed(let text) = store.signalPhase { return text }
        guard let last = store.snapshot.lastSignalAt else {
            return L.t("还没抽过", "never pulled")
        }
        let stamp: String
        if Calendar.current.isDateInToday(last) {
            let clock = DateFormatter()
            clock.dateFormat = "HH:mm"
            stamp = clock.string(from: last)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: L.isEN ? "en_US_POSIX" : "zh_Hans_CN")
            formatter.dateFormat = L.isEN ? "MMM d HH:mm" : "M月d日 HH:mm"
            stamp = formatter.string(from: last)
        }
        let found = store.snapshot.signalFound
        let added = store.snapshot.signalAdded
        let failed = store.snapshot.signalReport.filter { $0.contains("✗") }.count
        var line = L.t("\(stamp) 抽到 \(found) 条 · 新增 \(added)", "\(stamp) pulled \(found) · \(added) new")
        if failed > 0 { line += L.t(" · \(failed) 个源没通", " · \(failed) down") }
        return line
    }

    // MARK: - 筛选

    private var filterBar: some View {
        HStack(spacing: 4) {
            ForEach(FeedFilter.allCases) { option in
                chip(option)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, T.pad)
        .padding(.bottom, 11)
        .onChange(of: filter) { next in
            UserDefaults.standard.set(next.rawValue, forKey: "feedFilter")
        }
    }

    /// 抽卡那颗键：与刷新分开，这样外网没通的时候，GitHub 那边照旧不抖。
    private var pullButton: some View {
        Button(action: onPullSignals) {
            ZStack {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 10.5, weight: .medium))
                    Text(L.t("抽一次", "Pull"))
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                }
                .foregroundStyle(store.signalPhase.isRunning ? AnyShapeStyle(.tertiary) : AnyShapeStyle(T.accent))
                .opacity(store.signalPhase.isRunning ? 0 : 1)
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.55)
                    .opacity(store.signalPhase.isRunning ? 1 : 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(Capsule(style: .continuous).fill(T.tile.opacity(0.7)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(store.signalPhase.isRunning)
        .help(L.t("手抽一次外网的 X / 博客（需要能通外网）",
                  "Pull X / blogs once (needs outside access)"))
    }

    private func chip(_ option: FeedFilter) -> some View {
        let selected = filter == option
        let count = count(for: option)
        // 99 以上写成 99+：宽度有个上限，不会到某一天把一行 chip 挤成两行。
        let countText = count > 99 ? "99+" : "\(count)"
        return Button {
            filter = option
        } label: {
            HStack(spacing: 4) {
                Text(option.label)
                    .lineLimit(1)
                    .fixedSize()
                Text(countText)
                    .monospacedDigit()
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(selected ? T.accent.opacity(0.75) : Color.secondary.opacity(0.7))
            }
            .font(.system(size: 10.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? T.accent : Color.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3.5)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? T.accent.opacity(0.13) : T.tile.opacity(0.7))
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func count(for option: FeedFilter) -> Int {
        switch option {
        case .all: return store.items.count
        case .saved: return store.bookmarks.count
        case .repo, .release, .story, .posts:
            guard let kind = option.kind else { return 0 }
            return store.items.filter { $0.kind == kind }.count
        }
    }

    // MARK: - 列表

    private var feed: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if shownSections.isEmpty {
                    Text(filter == .saved ? L.t("还没收藏过", "Nothing saved yet")
                                          : L.t("这一类今天没有", "Nothing in this lane today"))
                        .font(.system(size: T.metaSize))
                        .foregroundStyle(.tertiary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.top, 40)
                }
                ForEach(shownSections, id: \.day) { section in
                    SectionHeader(day: section.day, count: section.items.count)
                    ForEach(section.items) { item in
                        FeedRow(
                            item: item,
                            isDropTarget: dropTarget == item.id,
                            onOpen: {
                                store.markVisited(item)
                                onOpen(item)
                            },
                            onCopy: {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(item.copyText, forType: .string)
                                store.recordCopy(item)
                            },
                            onMute: { store.mute(item) },
                            onHover: { inside in
                                if inside {
                                    store.setHover(item)
                                } else if store.hoveredID == item.id {
                                    store.setHover(nil)
                                }
                            },
                            onRate: { stars in store.setRating(stars, for: item) },
                            forceHover: forceHoverID == item.id,
                            isSaved: store.isSaved(item.id),
                            onBookmark: {
                                store.toggleSaved(item)
                                // 在收藏那一栏里取消收藏，这条当场就该走：指针跟着离开，预览也收。
                                if store.hoveredID == item.id, filter == .saved { store.setHover(nil) }
                            },
                            // 收藏列表不是「今天」那一列，拖着重排没意义。
                            allowsDrag: filter != .saved
                        )
                        .modifier(FeedRowDrop(
                            enabled: filter != .saved,
                            target: item, day: section.day, store: store, dropTarget: $dropTarget
                        ))
                        Rectangle()
                            .fill(T.hairline)
                            .frame(height: 0.5)
                            .padding(.leading, T.pad + T.icon + T.rowGap)
                    }
                }
                if !shownSections.isEmpty {
                    Text(filter == .saved
                         ? L.t("共 \(totalShown) 条收藏", "\(totalShown) saved")
                         : L.t("最近 \(windowDays) 天 · 共 \(totalShown) 条",
                               "last \(windowDays) days · \(totalShown) items"))
                        .font(.system(size: T.metaSize))
                        .foregroundStyle(.quaternary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 18)
                }
            }
        }
    }

    private var emptyState: some View {
        let isPosts = filter == .posts
        let running = isPosts ? store.signalPhase.isRunning : store.phase.isRunning
        return VStack(spacing: 10) {
            Spacer()
            Image(systemName: isPosts ? "newspaper" : "dot.radiowaves.left.and.right")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.quaternary)
            Text(isPosts
                 ? (running ? L.t("正在抽", "Pulling") : L.t("还没抽过", "not pulled yet"))
                 : (store.phase.isRunning ? L.t("正在拉第一批", "Fetching for the first time")
                                          : L.t("还没拉过", "not fetched yet")))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            Button(action: isPosts ? onPullSignals : onRefresh) {
                Text(isPosts ? L.t("抽一次", "Pull once") : L.t("现在拉取", "Fetch now"))
                    .font(.system(size: 11.5, weight: .medium))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(T.accent.opacity(0.14)))
                    .foregroundStyle(T.accent)
            }
            .buttonStyle(.plain)
            .disabled(running)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 让 ⋯ 菜单贴着按钮弹：SwiftUI 的 Menu 在这个面板里会被裁掉，所以用 AppKit 锚点。
final class MenuAnchor {
    weak var view: NSView?
}

/// 只有「今天」那一栏的记录能重排；收藏栏里 drop 关掉，免得把别的日子挪一遍。
private struct FeedRowDrop: ViewModifier {
    let enabled: Bool
    let target: FeedItem
    let day: Date
    let store: FeedStore
    @Binding var dropTarget: String?

    func body(content: Content) -> some View {
        if enabled {
            content.onDrop(of: [.text], delegate: RowDropDelegate(
                target: target, day: day, store: store, dropTarget: $dropTarget
            ))
        } else {
            content
        }
    }
}

private struct MenuAnchorView: NSViewRepresentable {
    let anchor: MenuAnchor

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}
