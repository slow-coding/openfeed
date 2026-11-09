import SwiftUI
import AppKit

/// 预览窗里显示哪一条。换条目只是改这个值，视图自己在里面做淡入，
/// 不再整块重建——重建就没有过渡，看起来是「啪」地一下。
final class PreviewModel: ObservableObject {
    @Published var item: FeedItem

    init(item: FeedItem) { self.item = item }
}

struct PreviewCard: View {
    @ObservedObject var model: PreviewModel
    let onOpen: () -> Void
    var onRate: (Int) -> Void = { _ in }
    /// 卡上也放一颗书签：看完这条当场决定留着，不用再回列表里找那一行。
    var isSaved: () -> Bool = { false }
    var onBookmark: () -> Void = {}

    static let width: CGFloat = 380
    static let imageHeight: CGFloat = 196

    var body: some View {
        ZStack {
            CardBody(item: model.item, onOpen: onOpen, onRate: onRate,
                     isSaved: isSaved(), onBookmark: onBookmark)
                .id(model.item.id)
                .transition(.opacity)
        }
        .animation(.easeOut(duration: 0.16), value: model.item.id)
    }
}

/// 一条卡的全部内容。它按条目 id 重建，所以图和一句话不会串到上一条去。
private struct CardBody: View {
    let item: FeedItem
    let onOpen: () -> Void
    var onRate: (Int) -> Void = { _ in }
    var onBookmark: () -> Void = {}

    @State private var image: NSImage?
    @State private var coreLine: String?
    @State private var rating: Int
    @State private var saved: Bool
    @State private var hoverStar: Int?

    init(item: FeedItem, onOpen: @escaping () -> Void, onRate: @escaping (Int) -> Void = { _ in },
         isSaved: Bool = false, onBookmark: @escaping () -> Void = {}) {
        self.item = item
        self.onOpen = onOpen
        self.onRate = onRate
        self.onBookmark = onBookmark
        _rating = State(initialValue: item.rating)
        _saved = State(initialValue: isSaved)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsHero { hero }
            VStack(alignment: .leading, spacing: 9) {
                header
                if let coreLine {
                    Text(coreLine)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(coreLine == nil ? 5 : 3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !topics.isEmpty { tags }
                Divider().overlay(T.hairline)
                footer
            }
            .padding(14)
        }
        .frame(width: PreviewCard.width, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(T.hairline, lineWidth: 0.5)
        )
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        // 整卡可点开；页脚那 5 颗星是自己的手势，会先接住点击，不会误开浏览器
        .onTapGesture { onOpen() }
        .task(id: item.id) {
            if let url = item.imageURL, let data = ImageStore.shared.cached("og|\(url.absoluteString)") {
                image = NSImage(data: data)
            }
            coreLine = item.coreLine ?? CoreValue.cached(item.id)
            async let picture = KeyImage.display(item)
            if let line = await CoreValue.line(for: item) {
                coreLine = line
                NotificationCenter.default.post(name: .openFeedCoreLine, object: nil,
                                                userInfo: ["id": item.id, "line": line])
            }
            if let data = await picture { image = NSImage(data: data) }
        }
    }

    /// 帖子与讨论没有图可放：不当一块空底色充场面，直接从标题开。
    private var showsHero: Bool {
        item.kind == .repo || item.kind == .release
    }

    private var hero: some View {
        ZStack {
            Rectangle().fill(T.tile)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: PreviewCard.width, height: PreviewCard.imageHeight)
                    .clipped()
            }
            // 图没到之前只留一块底色：抓图在后台先跑，卡里不该等在那里。
            // 真没有图的条目也就一直空着，不当故障说。
        }
        .frame(width: PreviewCard.width, height: PreviewCard.imageHeight)
        .clipped()
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.title)
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(2)
                Spacer(minLength: 4)
                if let stars = item.stars, item.kind != .story {
                    Label(stars.starText, systemImage: "star.fill")
                        .font(.system(size: 11, weight: .medium))
                        .labelStyle(.titleAndIcon)
                        .imageScale(.small)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()
                }
                if item.kind == .story, let points = item.stars {
                    Text(L.t("\(points) 分", "\(points) points"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }
            HStack(spacing: 5) {
                Text(item.repoSlug ?? item.subtitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let language = item.language {
                    Text("·")
                    Text(language)
                }
                Text("·")
                Text(item.createdAt.agoText)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(.tertiary)
        }
    }

    private var topics: [String] {
        var list: [String] = []
        if item.isExploration { list.append(L.t("探索", "explore")) }
        list.append(L.lane(item.lane))
        return list
    }

    private var tags: some View {
        HStack(spacing: 5) {
            ForEach(topics, id: \.self) { topic in
                Text(topic)
                    .font(.system(size: 10))
                    .foregroundStyle(topic == L.t("探索", "explore") ? T.accent : .secondary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(Capsule().fill(topic == L.t("探索", "explore") ? T.accent.opacity(0.12) : T.tile.opacity(0.8)))
            }
            Spacer(minLength: 0)
        }
    }

    /// 打分放在页脚右侧：不占高度，也不会跟「打开」抢点击。
    private var stars: some View {
        HStack(spacing: 3) {
            ForEach(1...5, id: \.self) { n in
                Button {
                    let next = (n == rating) ? 0 : n
                    rating = next
                    onRate(next)
                } label: {
                    Image(systemName: n <= rating ? "star.fill" : "star")
                        .font(.system(size: 12.5))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(color(for: n))
                        .frame(width: 14, height: 14)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside { hoverStar = n } else if hoverStar == n { hoverStar = nil }
                }
                .help(n == rating ? L.t("点一下取消", "click to clear") : "打 \(n) 星")
            }
        }
        .animation(.easeOut(duration: 0.08), value: rating)
    }

    private func color(for n: Int) -> Color {
        if n <= rating { return T.star }
        if let hoverStar, n <= hoverStar { return T.star.opacity(0.55) }
        return Color.secondary.opacity(0.4)
    }

    private var footer: some View {
        HStack(spacing: 6) {
            // 帖子的价值分全是同一个数（没有星、没有涨），写上去只是噪声。
            if item.kind != .post {
                Text(L.t("价值 \(Int(item.value.rounded()))", "value \(Int(item.value.rounded()))"))
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                if !item.reasons.isEmpty {
                    Text("·").foregroundStyle(.quaternary)
                    Text(item.reasons.joined(separator: " · "))
                        .font(.system(size: 10.5))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            saveButton
            stars
        }
    }

    private var saveButton: some View {
        Button {
            saved.toggle()
            onBookmark()
        } label: {
            Image(systemName: saved ? "bookmark.fill" : "bookmark")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(saved ? T.accent : Color.secondary)
                .frame(width: 18, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(saved ? L.t("取消收藏", "Remove from saved") : L.t("收藏，稍后再读", "Save for later"))
    }
}
