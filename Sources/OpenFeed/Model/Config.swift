import Foundation

/// 一条 GitHub 搜索。`{since}` 换成窗口起始日，`{recent}` 换成最近 7 天。
struct QueryConfig: Codable {
    var lane: String
    var q: String
    var sort: String = "stars"
    var days: Int = 45
    var limit: Int = 15
    /// 没登录取不到 30 次/分的额度，这些「看还在涨」的查询就先不跑
    var needsAuth: Bool = false
    /// 命中词：仓库的名字 / 简介 / 话题里至少有一个才留下。
    /// topic 是自我声明的，不设这道闸，「知识图谱」这种词会把教辅题库也拉进来。
    var must: [String] = []

    init(lane: String, q: String, sort: String = "stars", days: Int = 45,
         limit: Int = 15, needsAuth: Bool = false, must: [String] = []) {
        self.lane = lane; self.q = q; self.sort = sort; self.days = days
        self.limit = limit; self.needsAuth = needsAuth; self.must = must
    }

    // 手写解码：config.json 少写一个字段不该让整份配置失效。
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        lane = try box.decode(String.self, forKey: .lane)
        q = try box.decode(String.self, forKey: .q)
        sort = try box.decodeIfPresent(String.self, forKey: .sort) ?? "stars"
        days = try box.decodeIfPresent(Int.self, forKey: .days) ?? 45
        limit = try box.decodeIfPresent(Int.self, forKey: .limit) ?? 15
        needsAuth = try box.decodeIfPresent(Bool.self, forKey: .needsAuth) ?? false
        must = try box.decodeIfPresent([String].self, forKey: .must) ?? []
    }
}

/// GitHub 的 Trending 榜：搜索答的是「有什么」，榜答的是「今天大家在追什么」。
/// 榜上的仓库不按创建日筛，只按 config 里的兴趣线过滤。
struct TrendingConfig: Codable {
    var enabled: Bool = true
    /// 取哪几个榜，按顺序优先：daily / weekly / monthly
    var periods: [String] = ["daily", "weekly"]
    /// 每个榜最多留几条（过滤后）
    var limit: Int = 20

    init() {}

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        periods = try box.decodeIfPresent([String].self, forKey: .periods) ?? ["daily", "weekly"]
        limit = try box.decodeIfPresent(Int.self, forKey: .limit) ?? 20
    }
}

struct FeedConfig: Codable {
    var hour: Int = 9
    var queries: [QueryConfig] = FeedConfig.defaultQueries
    /// 从 github.com/trending 抄的榜，跟搜索一起进 Repos 那一栅
    var trending: TrendingConfig = TrendingConfig()
    var releases: [String] = FeedConfig.defaultReleases
    var stories: [String] = FeedConfig.defaultStories
    var allowImages: Bool = true
    /// 探索线：不在你写下的兴趣里、混进来供发现的线。列在这里的线压一档，标成「探索」。
    var exploreLanes: [String] = FeedConfig.defaultExploreLanes
    /// 某条线的一组词：preferences.md 提到这些词就算提到这条线。不配就只认线名。
    var laneKeywords: [String: [String]] = [:]
    /// 界面语言："en" / "zh"；空着跟系统语言。
    var uiLang: String = ""
    /// 选填：任何兼容 OpenAI 的 /chat/completions 端点。空着就不调模型，一勺话退回仓库原文简介。
    var llmBaseURL: String = ""
    var llmModel: String = ""
    /// 外网那一路（X / 博客）的源。它不跟着每天那一次自动跑，只有手点才抽一次。
    var signals: SignalConfig = SignalConfig()

    /// 开箱就带两条探索线：你没写进 preferences.md 的那类，压一档混在流里。
    static let defaultExploreLanes = ["Local-first", "Visualization"]

    init() {}

    // 手写解码：config.json 少写一个字段不该让整份配置失效（旧版写下的文件里没有后两个键）。
    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        hour = try box.decodeIfPresent(Int.self, forKey: .hour) ?? 9
        queries = try box.decodeIfPresent([QueryConfig].self, forKey: .queries) ?? Self.defaultQueries
        trending = try box.decodeIfPresent(TrendingConfig.self, forKey: .trending) ?? TrendingConfig()
        releases = try box.decodeIfPresent([String].self, forKey: .releases) ?? Self.defaultReleases
        stories = try box.decodeIfPresent([String].self, forKey: .stories) ?? Self.defaultStories
        allowImages = try box.decodeIfPresent(Bool.self, forKey: .allowImages) ?? true
        exploreLanes = try box.decodeIfPresent([String].self, forKey: .exploreLanes)
            ?? Self.defaultExploreLanes
        laneKeywords = try box.decodeIfPresent([String: [String]].self, forKey: .laneKeywords) ?? [:]
        uiLang = try box.decodeIfPresent(String.self, forKey: .uiLang) ?? ""
        llmBaseURL = try box.decodeIfPresent(String.self, forKey: .llmBaseURL) ?? ""
        llmModel = try box.decodeIfPresent(String.self, forKey: .llmModel) ?? ""
        signals = try box.decodeIfPresent(SignalConfig.self, forKey: .signals) ?? SignalConfig()
    }

    /// 开箱的几条线，随便改：改成你每天真在找的东西，面板才像你说的那样。
    static let defaultQueries: [QueryConfig] = [
        // 新出现的：最近 45 天建仓，按星排。
        .init(lane: "Agents", q: "topic:ai-agents stars:>200 created:>{since}"),
        .init(lane: "Agents", q: "topic:llm-agent stars:>100 created:>{since}"),
        .init(lane: "Coding agents", q: "topic:coding-assistant stars:>200 created:>{since}"),
        .init(lane: "Dev tools", q: "\"developer tools\" in:description stars:>500 created:>{since}",
              limit: 10),
        // 老的但还在涨：不按创建日筛，靠本地记下的星数差。
        .init(lane: "Agents", q: "topic:ai-agents stars:>2000 pushed:>{recent}", sort: "updated",
              limit: 20, needsAuth: true),
        // 探索线：你没写进 preferences.md 的那几条，压一档混在流里。
        .init(lane: "Local-first", q: "topic:local-first stars:>300 created:>{since}", days: 60,
              limit: 8, must: ["local-first", "offline", "sync", "crdt", "peer"]),
        .init(lane: "Visualization", q: "topic:data-visualization stars:>250 created:>{since}", days: 60,
              limit: 10, must: ["chart", "dashboard", "visual", "plot", "graph", "canvas"]),
    ]

    /// 这些有版本就够了，不需要它天天上新闻。release 走 atom，不占 API 额度。
    static let defaultReleases: [String] = [
        "modelcontextprotocol/servers",
        "vercel/ai",
        "openai/codex",
        "shadcn-ui/ui",
        "mrdoob/three.js"
    ]

    static let defaultStories: [String] = [
        "AI coding agent",
        "local-first software"
    ]

    static var directory: URL {
        // 探针与自检用：拿 OPENFEED_HOME 指到临时目录，别动他真正在看的那份。
        if let override = ProcessInfo.processInfo.environment["OPENFEED_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: (override as NSString).expandingTildeInPath, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OpenFeed", isDirectory: true)
    }

    static var fileURL: URL { directory.appendingPathComponent("config.json") }

    static func load() -> FeedConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let config = try? JSONDecoder().decode(FeedConfig.self, from: data)
        else {
            let fresh = FeedConfig()
            fresh.save()
            return fresh
        }
        return config
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(self) {
            try? data.write(to: Self.fileURL, options: .atomic)
        }
    }
}

/// 状态在 Application Support；能重新生成的图在 Caches（删了不心疼，也方便一键清）。
enum Paths {
    static var root: URL { FeedConfig.directory }
    static var feed: URL { root.appendingPathComponent("feed.json") }
    static var seen: URL { root.appendingPathComponent("seen.json") }
    static var prefs: URL { root.appendingPathComponent("prefs.json") }
    static var summaries: URL { root.appendingPathComponent("summaries.json") }
    static var ratings: URL { root.appendingPathComponent("ratings.json") }
    static var bookmarks: URL { root.appendingPathComponent("bookmarks.json") }
    static var readmes: URL { cache.appendingPathComponent("readmes", isDirectory: true) }
    static var cache: URL {
        let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("OpenFeed", isDirectory: true)
    }
    static var images: URL { cache.appendingPathComponent("images", isDirectory: true) }
    static var avatars: URL { cache.appendingPathComponent("avatars", isDirectory: true) }
    static var imageManifest: URL { cache.appendingPathComponent("images.json") }
    static func ensure() {
        for directory in [root, cache, images, avatars, readmes] {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }
}
