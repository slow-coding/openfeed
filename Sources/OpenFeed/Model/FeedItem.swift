import Foundation

extension Notification.Name {
    /// 某条的一句话摘要算好了
    static let openFeedCoreLine = Notification.Name("openfeed.coreline")
}

enum FeedKind: String, Codable, CaseIterable {
    case repo
    case release
    case story
    /// 外网的帖子：X、博客、个人站。跟 GitHub 那一路分开抽，也只留在这边。
    case post

    var label: String {
        switch self {
        case .repo: return L.t("仓库", "repos")
        case .release: return L.t("版本", "releases")
        case .story: return L.t("讨论", "discussions")
        case .post: return L.t("外部", "posts")
        }
    }
}

struct FeedItem: Codable, Identifiable, Hashable {
    var id: String
    var kind: FeedKind
    /// 仓库名 / 版本号 / 帖子标题
    var title: String
    /// owner/name / 项目名 / 站点
    var subtitle: String
    var summary: String
    var url: URL
    var imageURL: URL?
    /// OG 卡片被限流（429）时用头像顶上
    var avatarURL: URL?
    /// README 里那张主图（可能是仓库内的相对路径，存原样，取的时候再解析）
    var keyImagePath: String?
    var stars: Int?
    var language: String?
    var starsDelta: Int?
    /// 来自 GitHub Trending 榜："daily" / "weekly" / "monthly"。榜上没有建仓日期，
    /// 界面就把「几天前建的」换成「今日榜 / 本周榜」。
    var trendPeriod: String?
    var createdAt: Date
    var foundAt: Date
    var lane: String
    var visitedAt: Date?
    /// 不在你的兴趣线里、我挑进来的探索项
    var isExploration: Bool = false
    /// 价值分与理由，每次排序重算
    var value: Double = 0
    var reasons: [String] = []
    /// 「它到底做了什么」那一句话
    var coreLine: String?
    /// 你打的分，1~5，0 = 没打
    var rating: Int = 0

    var isRepo: Bool { kind == .repo }
    /// 标题那一行：release 的 title 只有版本号，有模型摘要时把摘要提上来。
    var headline: String { kind == .release ? (coreLine ?? title) : title }
    /// 标题下面那一行：release 把改动的原文留着，其余照旧用模型那一句。
    var detail: String? {
        let text = kind == .release ? summary : (coreLine ?? summary)
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }
    var isNewToday: Bool { Calendar.current.isDateInToday(foundAt) }
    /// 复制出去的那一小块：链接 + 一句话，粘到聊天里就能看。
    var copyText: String {
        let line = (coreLine ?? summary).trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .repo:
            return line.isEmpty ? "\(title)\n\(url.absoluteString)"
                                : "\(title) — \(line)\n\(url.absoluteString)"
        case .release:
            return "\(subtitle) — \(headline)\n\(url.absoluteString)"
        case .story:
            return "\(title)\n\(url.absoluteString)"
        case .post:
            return line.isEmpty ? "\(title)\n\(url.absoluteString)"
                                : "\(title) — \(line)\n\(url.absoluteString)"
        }
    }

    /// releases 的 subtitle 就是 owner/repo
    var repoSlug: String? {
        switch kind {
        case .repo: return subtitle + "/" + title
        case .release: return subtitle
        case .story, .post: return nil
        }
    }

    enum CodingKeys: String, CodingKey {
        case id, kind, title, subtitle, summary, url, imageURL, avatarURL, keyImagePath
        case stars, language, starsDelta, trendPeriod, createdAt, foundAt, lane, visitedAt
        case isExploration, value, reasons, coreLine, rating
    }

    init(id: String, kind: FeedKind, title: String, subtitle: String, summary: String, url: URL,
         imageURL: URL?, avatarURL: URL?, keyImagePath: String? = nil, stars: Int?, language: String?,
         starsDelta: Int?, trendPeriod: String? = nil, createdAt: Date, foundAt: Date, lane: String,
         visitedAt: Date? = nil,
         isExploration: Bool = false, value: Double = 0, reasons: [String] = [],
         coreLine: String? = nil, rating: Int = 0) {
        self.id = id; self.kind = kind; self.title = title; self.subtitle = subtitle
        self.summary = summary; self.url = url; self.imageURL = imageURL; self.avatarURL = avatarURL
        self.keyImagePath = keyImagePath; self.stars = stars; self.language = language
        self.starsDelta = starsDelta; self.trendPeriod = trendPeriod
        self.createdAt = createdAt; self.foundAt = foundAt
        self.lane = lane; self.visitedAt = visitedAt; self.isExploration = isExploration
        self.value = value; self.reasons = reasons; self.coreLine = coreLine
    }

    // 老快照里没有后加的字段，缺了就取默认值，别让整份数据解不出来。
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        id = try box.decode(String.self, forKey: .id)
        kind = try box.decode(FeedKind.self, forKey: .kind)
        title = try box.decode(String.self, forKey: .title)
        subtitle = try box.decode(String.self, forKey: .subtitle)
        summary = try box.decode(String.self, forKey: .summary)
        url = try box.decode(URL.self, forKey: .url)
        imageURL = try box.decodeIfPresent(URL.self, forKey: .imageURL)
        avatarURL = try box.decodeIfPresent(URL.self, forKey: .avatarURL)
        keyImagePath = try box.decodeIfPresent(String.self, forKey: .keyImagePath)
        stars = try box.decodeIfPresent(Int.self, forKey: .stars)
        language = try box.decodeIfPresent(String.self, forKey: .language)
        starsDelta = try box.decodeIfPresent(Int.self, forKey: .starsDelta)
        trendPeriod = try box.decodeIfPresent(String.self, forKey: .trendPeriod)
        createdAt = try box.decode(Date.self, forKey: .createdAt)
        foundAt = try box.decode(Date.self, forKey: .foundAt)
        lane = try box.decode(String.self, forKey: .lane)
        visitedAt = try box.decodeIfPresent(Date.self, forKey: .visitedAt)
        isExploration = try box.decodeIfPresent(Bool.self, forKey: .isExploration) ?? false
        value = try box.decodeIfPresent(Double.self, forKey: .value) ?? 0
        reasons = try box.decodeIfPresent([String].self, forKey: .reasons) ?? []
        coreLine = try box.decodeIfPresent(String.self, forKey: .coreLine)
        rating = try box.decodeIfPresent(Int.self, forKey: .rating) ?? 0
    }
}

struct FeedSnapshot: Codable {
    var generatedAt: Date
    var items: [FeedItem]
    var lastSuccessAt: Date?
    /// 每个查询上次拉回来几条，出问题时能看出是哪一条挂了
    var report: [String] = []
    /// 手动拖过之后，那一天按这个顺序摆（day key → item ids）
    var order: [String: [String]] = [:]
    /// 上次清缓存的时间与清掉多少
    var lastCacheSweep: Date?
    var lastCacheSweepCount: Int = 0
    /// 今天手动刷新过几次。靠它往后翻页：第一刷拿第 2 页，第二刷拿第 3 页。
    var scanRound: Int = 0
    /// 上次手抽外网源的时间，与那一次抽到 / 净新增几条
    var lastSignalAt: Date?
    var signalFound: Int = 0
    var signalAdded: Int = 0
    /// 每个源几条、哪个挂了
    var signalReport: [String] = []

    init(generatedAt: Date, items: [FeedItem], lastSuccessAt: Date?, report: [String] = [],
         order: [String: [String]] = [:], lastCacheSweep: Date? = nil, lastCacheSweepCount: Int = 0,
         scanRound: Int = 0, lastSignalAt: Date? = nil, signalFound: Int = 0,
         signalAdded: Int = 0, signalReport: [String] = []) {
        self.generatedAt = generatedAt; self.items = items; self.lastSuccessAt = lastSuccessAt
        self.report = report; self.order = order
        self.lastCacheSweep = lastCacheSweep; self.lastCacheSweepCount = lastCacheSweepCount
        self.scanRound = scanRound
        self.lastSignalAt = lastSignalAt; self.signalFound = signalFound
        self.signalAdded = signalAdded; self.signalReport = signalReport
    }

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        generatedAt = try box.decode(Date.self, forKey: .generatedAt)
        items = try box.decode([FeedItem].self, forKey: .items)
        lastSuccessAt = try box.decodeIfPresent(Date.self, forKey: .lastSuccessAt)
        report = try box.decodeIfPresent([String].self, forKey: .report) ?? []
        order = try box.decodeIfPresent([String: [String]].self, forKey: .order) ?? [:]
        lastCacheSweep = try box.decodeIfPresent(Date.self, forKey: .lastCacheSweep)
        lastCacheSweepCount = try box.decodeIfPresent(Int.self, forKey: .lastCacheSweepCount) ?? 0
        scanRound = try box.decodeIfPresent(Int.self, forKey: .scanRound) ?? 0
        lastSignalAt = try box.decodeIfPresent(Date.self, forKey: .lastSignalAt)
        signalFound = try box.decodeIfPresent(Int.self, forKey: .signalFound) ?? 0
        signalAdded = try box.decodeIfPresent(Int.self, forKey: .signalAdded) ?? 0
        signalReport = try box.decodeIfPresent([String].self, forKey: .signalReport) ?? []
    }
}

extension String {
    /// 没有模型时列表显示的是仓库原文：去掉 emoji 和多余空白，太长就截断。
    /// 有模型那句在 coreLine 里，不走这里。
    var plainSummary: String {
        var text = unicodeScalars.filter { scalar in
            !(scalar.properties.isEmojiPresentation || scalar.properties.isEmojiModifier
              || scalar.properties.isEmojiModifierBase
              || (0x1F000...0x1FAFF).contains(scalar.value)
              || (0x2600...0x27BF).contains(scalar.value))
        }.reduce(into: "") { $0.unicodeScalars.append($1) }
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count > 160 {
            text = String(text.prefix(160)).trimmingCharacters(in: .whitespaces) + "…"
        }
        return text
    }
}
