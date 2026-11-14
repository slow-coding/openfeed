import SwiftUI
import AppKit
import UniformTypeIdentifiers

struct FeedRow: View {
    let item: FeedItem
    let isDropTarget: Bool
    let onOpen: () -> Void
    let onCopy: () -> Void
    let onMute: () -> Void
    let onHover: (Bool) -> Void
    let onRate: (Int) -> Void
    /// 自检用：不真的悬停也能看到悬停时的样子
    var forceHover: Bool = false
    /// 收藏了没有。书签存在自己的文件里，不跟着 feed 那两天窗口过期。
    var isSaved: Bool = false
    var onBookmark: () -> Void
    /// 收藏栏里关掉拖动：那一列按收的日子排，拖一下会把别的日子的顺序改掉。
    var allowsDrag: Bool = true

    @State private var hovering = false
    @State private var copied = false
    @State private var hoveringRating = false
    @State private var hoverStar: Int?

    private var shown: Bool { hovering || forceHover }
    private var seen: Bool { item.visitedAt != nil }

    var body: some View {
        content
            .onHover { inside in
                hovering = inside
                onHover(inside)
            }
            .contextMenu {
                Button(L.t("在浏览器打开", "Open in browser")) { onOpen() }
                Button(L.t("复制链接与一句话", "Copy link & summary")) { onCopy() }
                Button(isSaved ? L.t("取消收藏", "Remove from saved")
                               : L.t("收藏，稍后再读", "Save for later")) { onBookmark() }
                Divider()
                Menu(L.t("评分", "Rating")) {
                    ForEach(1...5, id: \.self) { n in
                        Button("\(String(repeating: "★", count: n))\(item.rating == n ? L.t("（当前）", " (current)") : "")") {
                            onRate(n)
                        }
                    }
                    if item.rating > 0 {
                        Divider()
                        Button(L.t("清除评分", "Clear rating")) { onRate(0) }
                    }
                }
                if item.isRepo {
                    Divider()
                    Button(L.t("不再显示 \(item.title)", "Hide \(item.title)")) { onMute() }
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        if allowsDrag {
            row.onDrag { NSItemProvider(object: item.id as NSString) }
        } else {
            row
        }
    }

    private var row: some View {
        Button(action: onOpen) {
            HStack(alignment: .top, spacing: T.rowGap) {
                // 看过的整个褪下去：头像褪色、标题转细转淡。
                // 不再另加未读点——那一行本来就有「·」分隔点，再叠一个圆点认不出哪个是哪个。
                RowIcon(item: item)
                    .grayscale(seen ? 0.9 : 0)
                    .opacity(seen ? 0.5 : 1)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(item.headline)
                            .font(.system(size: T.titleSize, weight: seen ? .regular : .semibold))
                            .foregroundStyle(seen ? Color.primary.opacity(0.5) : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 4)
                        topRight
                    }
                    .frame(height: T.icon, alignment: .center)

                    if let summary = item.detail {
                        Text(summary)
                            .font(.system(size: T.summarySize))
                            .foregroundStyle(.secondary)
                            .opacity(seen ? 0.62 : 1)
                            .lineLimit(item.isRepo ? 2 : 1)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    meta
                        .opacity(seen ? 0.62 : 1)
                }
                .frame(width: T.textColumn, alignment: .leading)
            }
            .padding(.horizontal, T.pad)
            .padding(.vertical, T.rowTop)
            .frame(width: T.width, alignment: .leading)
            .background(shown || seen ? T.rowHover : Color.clear)
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(T.accent)
                    .frame(height: isDropTarget ? 2 : 0)
            }
            .overlay(alignment: .bottomTrailing) {
                HStack(spacing: 2) {
                    saveButton
                    copyButton
                }
                .padding(.trailing, T.pad - 6)
                .padding(.bottom, T.rowTop - 4)
                .opacity(shown || copied ? 1 : 0)
                .allowsHitTesting(shown || copied)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// 右上角那一格：平时是 GitHub 星数，鼠标一停上去就换成 5 颗可点的星。
    /// 宽度写死 64，换成星星的时候标题不会跟着折一下。
    private var topRight: some View {
        ZStack(alignment: .trailing) {
            if hoveringRating || forceHover {
                HStack(spacing: 1) {
                    ForEach(1...5, id: \.self) { n in
                        Button {
                            onRate(n == item.rating ? 0 : n)
                        } label: {
                            Image(systemName: n <= item.rating ? "star.fill" : "star")
                                .font(.system(size: 11.5))
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(color(for: n))
                                .frame(width: 12, height: 14)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { inside in
                            if inside { hoverStar = n } else if hoverStar == n { hoverStar = nil }
                        }
                    }
                }
            } else {
                trailing
            }
        }
        .frame(width: 64, alignment: .trailing)
        .contentShape(Rectangle())
        .onHover { inside in
            hoveringRating = inside
        }
        .help(hoveringRating ? L.t("点第 N 颗打 N 星，再点一次取消", "Click a star to rate; click it again to clear") : L.t("鼠标放上去可以打分", "Hover to rate"))
    }

    private func color(for n: Int) -> Color {
        if n <= item.rating { return T.star }
        if let hoverStar, n <= hoverStar { return T.star.opacity(0.55) }
        return Color.secondary.opacity(0.45)
    }

    /// 收藏键：跟复制键一样，停上去才出来；收了就换成实心、强调色。
    private var saveButton: some View {
        Button(action: onBookmark) {
            Image(systemName: isSaved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(isSaved ? T.accent : Color.secondary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(isSaved ? L.t("取消收藏", "Remove from saved") : L.t("收藏，稍后再读", "Save for later"))
    }

    /// 列表行右下角的复制键：跟代码块上那颗一样，停上去才出来。
    private var copyButton: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.copyText, forType: .string)
            onCopy()
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(copied ? T.accent : Color.secondary)
                .frame(width: 20, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(copied ? L.t("已复制", "Copied") : L.t("复制链接与一句话", "Copy link & summary"))
    }

    @ViewBuilder
    private var trailing: some View {
        switch item.kind {
        case .repo:
            if let stars = item.stars {
                Label(stars.starText, systemImage: "star.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.system(size: T.metaSize, weight: .medium))
                    .imageScale(.small)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        case .story:
            if let points = item.stars {
                Text(L.t("\(points) 分", "\(points) points"))
                    .font(.system(size: T.metaSize, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
        case .release:
            Text(item.createdAt.agoText)
                .font(.system(size: T.metaSize))
                .foregroundStyle(.tertiary)
        case .post:
            // 时间、站点在下面那行小字里已经有了，右上角不再重复一遍。
            EmptyView()
        }
    }

    private var meta: some View {
        HStack(spacing: 5) {
            if item.isExploration {
                Text(L.t("探索", "explore"))
                    .font(.system(size: T.metaSize, weight: .medium))
                    .foregroundStyle(T.accent)
                separator
            }
            Circle()
                .fill(T.lane(item.lane))
                .frame(width: 4, height: 4)
            Text(L.lane(item.lane))
                .foregroundStyle(.secondary.opacity(0.85))
            separator
            Text(item.subtitle)
                .foregroundStyle(.secondary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            if let language = item.language, !language.isEmpty {
                separator
                Text(language).foregroundStyle(.secondary.opacity(0.85))
            }
            if item.kind == .repo, let delta = item.starsDelta, delta > 0 {
                separator
                Text("↑\(delta.starText)")
                    .foregroundStyle(T.lane(item.lane).opacity(0.9))
            }
            if item.rating > 0 {
                separator
                Text("\(String(repeating: "★", count: item.rating))")
                    .foregroundStyle(T.star)
                    .font(.system(size: T.metaSize - 0.5))
            }
            if isSaved {
                separator
                Image(systemName: "bookmark.fill")
                    .font(.system(size: T.metaSize - 1.5))
                    .foregroundStyle(T.accent)
            }
            if item.visitedAt == nil, item.isNewToday, item.kind != .post {
                separator
                Text(L.t("价值 \(Int(item.value.rounded()))", "value \(Int(item.value.rounded()))"))
                    .foregroundStyle(.quaternary)
                    .monospacedDigit()
            }
            separator
            Text(item.trendPeriod.map(L.trendPeriod) ?? item.createdAt.agoText)
                .foregroundStyle(.secondary.opacity(0.85))
                .fixedSize()
        }
        .font(.system(size: T.metaSize))
        .lineLimit(1)
    }

    private var separator: some View {
        Text("·").foregroundStyle(.quaternary)
    }
}

struct SectionHeader: View {
    let day: Date
    let count: Int
    /// 「更早」那一组装的是今天以前的所有天，不写具体哪天。
    var isEarlier: Bool = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(isEarlier ? L.t("更早", "Earlier") : day.dayHeader)
                .font(.system(size: T.sectionSize, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.system(size: T.sectionSize))
                .foregroundStyle(.tertiary)
                .monospacedDigit()
            Spacer()
        }
        .padding(.horizontal, T.pad)
        .padding(.top, 16)
        .padding(.bottom, 2)
    }
}

/// 拖到哪一行，就在那一行上面画一条线；松手才真的换位置。
struct RowDropDelegate: DropDelegate {
    let target: FeedItem
    let day: Date
    let store: FeedStore
    @Binding var dropTarget: String?

    func validateDrop(info: DropInfo) -> Bool { true }

    func dropEntered(info: DropInfo) {
        dropTarget = target.id
    }

    func dropExited(info: DropInfo) {
        if dropTarget == target.id { dropTarget = nil }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        dropTarget = nil
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        provider.loadObject(ofClass: NSString.self) { value, _ in
            guard let id = value as? String, id != target.id else { return }
            Task { @MainActor in
                store.move(id, before: target.id, day: day)
            }
        }
        return true
    }
}
