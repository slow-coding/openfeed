import SwiftUI
import AppKit

struct FeedPanel: View {
    @ObservedObject var store: FeedStore
    let onOpen: (FeedItem) -> Void
    let onRefresh: () -> Void
    let onMenu: (NSView?) -> Void

    /// 只看收藏（收起来稍后再读）。这一屏没有筛选栏：来源只有仓库那一路，不用挑。
    @State private var showingSaved = false
    @State private var dropTarget: String?
    /// 自检用：把某一行摆成悬停态
    var forceHoverID: String?
    /// 自检用：一打开就在收藏那一屏
    @State private var menuAnchor = MenuAnchor()

    init(store: FeedStore,
         onOpen: @escaping (FeedItem) -> Void,
         onRefresh: @escaping () -> Void,
         onMenu: @escaping (NSView?) -> Void,
         forceHoverID: String? = nil,
         showingSaved: Bool = false) {
        self.store = store
        self.onOpen = onOpen
        self.onRefresh = onRefresh
        self.onMenu = onMenu
        self.forceHoverID = forceHoverID
        _showingSaved = State(initialValue: showingSaved)
    }

    /// 时间线两组：今天、更早。收藏那一屏按「哪天收的」分，那是另一列。
    private var sections: [(day: Date, items: [FeedItem])] {
        showingSaved ? store.savedSections() : store.sections()
    }

    private func isToday(_ section: (day: Date, items: [FeedItem])) -> Bool {
        !showingSaved && Calendar.current.isDateInToday(section.day)
    }

    private var totalShown: Int {
        sections.reduce(0) { $0 + $1.items.count }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Rectangle().fill(T.hairline).frame(height: 0.5)
            if showingSaved {
                if store.bookmarks.isEmpty { emptyState } else { feed }
            } else if store.items.isEmpty {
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
                Text(showingSaved ? L.t("收藏", "Saved") : L.t("今天", "Today"))
                    .font(.system(size: 17, weight: .semibold))
                Text(showingSaved ? "" : statusLine)
                    .font(.system(size: T.metaSize))
                    .foregroundStyle(store.phase.isRunning ? AnyShapeStyle(T.accent) : AnyShapeStyle(.tertiary))
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            savedButton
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

    /// 收藏那一屏的开关。以前是筛选栏里的一档，栏撤了就留这一颗键。
    private var savedButton: some View {
        Button {
            showingSaved.toggle()
            store.setHover(nil)
        } label: {
            Image(systemName: showingSaved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(showingSaved ? AnyShapeStyle(T.accent) : AnyShapeStyle(.secondary))
                .frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showingSaved ? L.t("回到今天的 feed", "Back to today's feed")
                           : L.t("只看收藏（\(store.bookmarks.count)）",
                                 "Saved only (\(store.bookmarks.count))"))
    }

    private var statusLine: String {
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

    // MARK: - 列表

    private var feed: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(sections, id: \.day) { section in
                    let today = isToday(section)
                    SectionHeader(day: section.day, count: section.items.count,
                                  isEarlier: !showingSaved && !today)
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
                                // 在收藏那一屏里取消收藏，这条当场就该走：指针跟着离开，预览也收。
                                if store.hoveredID == item.id, showingSaved { store.setHover(nil) }
                            },
                            // 「更早」那一组混着好几天，拖着重排说不清排的是哪一天。
                            allowsDrag: today
                        )
                        .modifier(FeedRowDrop(
                            enabled: today,
                            target: item, day: section.day, store: store, dropTarget: $dropTarget
                        ))
                        Rectangle()
                            .fill(T.hairline)
                            .frame(height: 0.5)
                            .padding(.leading, T.pad + T.icon + T.rowGap)
                    }
                }
                if !sections.isEmpty {
                    Text(showingSaved
                         ? L.t("共 \(totalShown) 条收藏", "\(totalShown) saved")
                         : L.t("共 \(totalShown) 条", "\(totalShown) items"))
                        .font(.system(size: T.metaSize))
                        .foregroundStyle(.quaternary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 18)
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Spacer()
            Image(systemName: showingSaved ? "bookmark" : "dot.radiowaves.left.and.right")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.quaternary)
            Text(showingSaved
                 ? L.t("还没收藏过", "Nothing saved yet")
                 : (store.phase.isRunning ? L.t("正在拉第一批", "Fetching for the first time")
                                          : L.t("还没拉过", "not fetched yet")))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary)
            if !showingSaved {
                Button(action: onRefresh) {
                    Text(L.t("现在拉取", "Fetch now"))
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(T.accent.opacity(0.14)))
                        .foregroundStyle(T.accent)
                }
                .buttonStyle(.plain)
                .disabled(store.phase.isRunning)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 让 ⋯ 菜单贴着按钮弹：SwiftUI 的 Menu 在这个面板里会被裁掉，所以用 AppKit 锚点。
final class MenuAnchor {
    weak var view: NSView?
}

/// 只有「今天」那一栏的记录能重排；更早与收藏里 drop 关掉，免得把别的日子挪一遍。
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
