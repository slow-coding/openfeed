import Foundation

/// 外网那一路：AI 实验室与个人的博客、X 上的账号。
///
/// 跟 GitHub 那一路分开管：它不跟着每天 09:00 自动跑。这些源基本都在墙外，
/// 定时去撞等于每早白等十几秒超时，所以只有手点「抽一次」时才动一次。
struct SignalConfig: Codable {
    var enabled: Bool = true
    /// 站点自己的 Atom / RSS，直接抓。
    var feeds: [String] = SignalConfig.defaultFeeds
    /// X 的账号（不带 @）。x.com 自己的接口要付费额度，所以走一个能出 Atom / RSS 的中转；
    /// 中转模板空着就完全不碰 X。
    var xAccounts: [String] = SignalConfig.defaultAccounts
    /// 中转地址模板，`{account}` 换成账号名，回包要能当 Atom / RSS 解析。
    var xRelay: String = SignalConfig.defaultRelay
    /// 命中词：标题或摘要里出现任意一个才留下（英文按整词算）。空着就全留。
    var keywords: [String] = SignalConfig.defaultKeywords
    /// 屏蔽词：政治、时事这类不进流。同样按标题和摘要滤。
    var blocked: [String] = SignalConfig.defaultBlocked
    /// 一次最多进来几条（去重之后的条数）
    var limit: Int = 24
    /// 单个源最多贡献几条，免得一个日更博客把整次抽卡占满
    var perFeed: Int = 6
    /// 帖子在面板上留几天。GitHub 那边只留两天，这边抽一次不容易，留得久一点。
    var keepDays: Int = 21

    init() {}

    init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try box.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        feeds = try box.decodeIfPresent([String].self, forKey: .feeds) ?? Self.defaultFeeds
        xAccounts = try box.decodeIfPresent([String].self, forKey: .xAccounts) ?? Self.defaultAccounts
        xRelay = try box.decodeIfPresent(String.self, forKey: .xRelay) ?? Self.defaultRelay
        keywords = try box.decodeIfPresent([String].self, forKey: .keywords) ?? Self.defaultKeywords
        blocked = try box.decodeIfPresent([String].self, forKey: .blocked) ?? Self.defaultBlocked
        limit = try box.decodeIfPresent(Int.self, forKey: .limit) ?? 24
        perFeed = try box.decodeIfPresent(Int.self, forKey: .perFeed) ?? 6
        keepDays = try box.decodeIfPresent(Int.self, forKey: .keepDays) ?? 21
    }

    /// 开箱的源：模型实验室的工程博客、写 agent 与 web coding 的人。
    /// 哪个挂了都看得出来——抽完那一行会写「几个源没通」，坏的删掉换成你常看的。
    static let defaultFeeds: [String] = [
        "https://simonwillison.net/atom/everything/",
        "https://huggingface.co/blog/feed.xml",
        "https://blog.google/technology/ai/rss/",
        "https://www.latent.space/feed",
        "https://openai.com/news/rss.xml",
    ]

    static let defaultAccounts: [String] = [
        "karpathy", "swyx", "simonw", "omarsar0", "_akhaliq", "hwchase17",
    ]

    /// 公共 RSSHub 实例；自己有实例就换成自己的，规则一样：`{account}` 会被替换。
    static let defaultRelay = "https://rsshub.app/twitter/user/{account}"

    /// 大模型、agent、web coding、作图这几条线；科技圈的产品框架也算进来。
    static let defaultKeywords: [String] = [
        "agent", "agentic", "llm", "model", "gpt", "claude", "gemini", "deepseek", "qwen", "llama",
        "openai", "anthropic", "mistral", "moonshot", "kimi", "coding", "code", "developer", "api",
        "prompt", "inference", "open source", "release", "benchmark", "reasoning", "canvas",
        "diagram", "artifact", "figure", "chart", "skill", "mcp", "tool", "framework",
        "大模型", "智能体", "模型", "编程", "代码", "框架", "制图", "画图", "提示词",
    ]

    /// 政治与时事一律不进：这不是 feed 的目的，看起来也糟。
    static let defaultBlocked: [String] = [
        "政治", "选举", "总统", "政府", "国会", "战争", "制裁", "抗议", "移民", "关税", "外交",
        "politics", "political", "election", "president", "senate", "congress", "parliament",
        "government", "war", "sanction", "sanctions", "protest", "immigration", "tariff",
        "trump", "biden", "putin", "zelensky", "netanyahu", "gaza", "ukraine", "israel",
        "communist", "propaganda", "campaign trail",
    ]
}

struct SignalSource {
    enum Kind { case feed, x }
    let kind: Kind
    /// 面板上副标题那一行：站点域名，或 @账号
    let name: String
    let url: URL
}

struct SignalHit {
    let title: String
    let url: URL
    let summary: String
    let site: String
    let publishedAt: Date
}

enum Signals {
    static func sources(_ config: SignalConfig) -> [SignalSource] {
        var out: [SignalSource] = []
        for raw in config.feeds {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let url = URL(string: trimmed),
                  url.scheme?.hasPrefix("http") == true else { continue }
            let name = url.host?.replacingOccurrences(of: "www.", with: "") ?? trimmed
            out.append(SignalSource(kind: .feed, name: name, url: url))
        }
        let relay = config.xRelay.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !relay.isEmpty else { return out }
        for raw in config.xAccounts {
            let handle = raw.trimmingCharacters(in: CharacterSet(charactersIn: "@ \n\t"))
            guard !handle.isEmpty,
                  let url = URL(string: relay.replacingOccurrences(of: "{account}", with: handle))
            else { continue }
            out.append(SignalSource(kind: .x, name: "@\(handle)", url: url))
        }
        return out
    }

    /// 一路抓完：所有源并发，谁都拖不死这一次。
    /// 回两样东西——留下的帖子，和一份「每个源几条 / 哪个挂了」的账，
    /// 那份账是给他改 config 用的，不是拿来看的。
    static func fetch(_ config: SignalConfig, now: Date = Date()) async -> (hits: [SignalHit], report: [String]) {
        let all = sources(config)
        guard !all.isEmpty else {
            return ([], [L.t("没有可用的源", "no sources configured")])
        }
        let session: URLSession = {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 12
            configuration.timeoutIntervalForResource = 25
            configuration.httpAdditionalHeaders = ["User-Agent": "OpenFeed/1.0"]
            return URLSession(configuration: configuration)
        }()

        let cutoff = now.addingTimeInterval(-Double(config.keepDays) * 86_400)
        var collected: [(SignalSource, [SignalHit], String)] = []
        await withTaskGroup(of: (SignalSource, [SignalHit], String).self) { group in
            for source in all {
                group.addTask {
                    await one(source, session: session, config: config, cutoff: cutoff, now: now)
                }
            }
            for await result in group { collected.append(result) }
        }

        // 报告按源的顺序摆，不用随机完成顺序，不然每次看都不一样。
        let order = Dictionary(uniqueKeysWithValues: all.enumerated().map { ($1.url.absoluteString, $0) })
        collected.sort { (order[$0.0.url.absoluteString] ?? 0) < (order[$1.0.url.absoluteString] ?? 0) }

        var report: [String] = []
        var seenURLs: Set<String> = []
        var hits: [SignalHit] = []
        for (source, sourceHits, note) in collected {
            report.append("\(source.name) \(note)")
            for hit in sourceHits where seenURLs.insert(hit.url.absoluteString).inserted {
                hits.append(hit)
            }
        }
        hits.sort { $0.publishedAt > $1.publishedAt }
        if hits.count > config.limit { hits = Array(hits.prefix(config.limit)) }
        return (hits, report)
    }

    private static func one(_ source: SignalSource, session: URLSession, config: SignalConfig,
                            cutoff: Date, now: Date) async -> (SignalSource, [SignalHit], String) {
        var request = URLRequest(url: source.url)
        request.timeoutInterval = 12
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return (source, [], "✗ \(L.t("回的不是 HTTP", "not an HTTP response"))")
            }
            guard http.statusCode == 200 else {
                return (source, [], "✗ HTTP \(http.statusCode)")
            }
            guard data.count < 8_000_000 else {
                return (source, [], "✗ \(L.t("回包太大", "response too large"))")
            }
            let parser = FeedParser()
            let xml = XMLParser(data: data)
            xml.delegate = parser
            guard xml.parse(), !parser.entries.isEmpty else {
                return (source, [], "✗ \(L.t("不是能认的 Atom/RSS", "not parseable Atom/RSS"))")
            }

            var hits: [SignalHit] = []
            for entry in parser.entries {
                guard hits.count < config.perFeed else { break }
                guard let url = URL(string: entry.link), url.scheme?.hasPrefix("http") == true else { continue }
                let title = Fetcher.plainText(entry.title).plainSummary
                guard !title.isEmpty else { continue }
                let summary = Fetcher.plainText(entry.summary.isEmpty ? entry.body : entry.summary)
                if let published = entry.date, published < cutoff { continue }
                let haystack = title + " " + summary
                if SignalText.matches(haystack, any: config.blocked) { continue }
                if !config.keywords.isEmpty, !SignalText.matches(haystack, any: config.keywords) { continue }
                hits.append(SignalHit(
                    title: title,
                    url: url,
                    summary: String(summary.prefix(280)),
                    site: source.name,
                    publishedAt: entry.date ?? now
                ))
            }
            return (source, hits, "\(hits.count)")
        } catch {
            let reason = (error as NSError).code == NSURLErrorTimedOut
                ? L.t("超时", "timed out")
                : L.t("连不上", "unreachable")
            return (source, [], "✗ \(reason)")
        }
    }
}

/// 标题和摘要上的一道闸：英文按整词匹配（`war` 不该被 `software` 命中），中文按包含。
enum SignalText {
    static func matches(_ text: String, any needles: [String]) -> Bool {
        let lower = text.lowercased()
        guard !lower.isEmpty else { return false }
        for raw in needles {
            let needle = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !needle.isEmpty else { continue }
            if needle.allSatisfy({ $0.isASCII }) {
                let pattern = "(?<![a-z0-9])" + NSRegularExpression.escapedPattern(for: needle) + "(?![a-z0-9])"
                if lower.range(of: pattern, options: .regularExpression) != nil { return true }
            } else if lower.contains(needle) {
                return true
            }
        }
        return false
    }
}

/// Atom 与 RSS 的最小解析器：不引第三方，只认要用的那几个标签。
/// 两种格式的差别就在 `entry/item`、`link` 是属性还是文本、日期是 ISO 还是 RFC822。
final class FeedParser: NSObject, XMLParserDelegate {
    struct Entry {
        var title = ""
        var link = ""
        var summary = ""
        var body = ""
        var date: Date?
    }

    private(set) var entries: [Entry] = []
    private var current: Entry?
    private var capture: (field: String, text: String)?

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = local(elementName)
        if name == "entry" || name == "item" {
            current = Entry()
            capture = nil
            return
        }
        guard current != nil else { return }
        if name == "link" {
            if let href = attributeDict["href"], (attributeDict["rel"] ?? "alternate") == "alternate",
               current?.link.isEmpty == true {
                current?.link = href
            }
            capture = ("link", "")
            return
        }
        if interesting.contains(name) {
            capture = (name, "")
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        capture?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if let text = String(data: CDATABlock, encoding: .utf8) { capture?.text += text }
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?) {
        let name = local(elementName)
        if name == "entry" || name == "item" {
            if let entry = current, !entry.title.isEmpty, !entry.link.isEmpty {
                var trimmed = entry
                trimmed.title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
                trimmed.link = entry.link.trimmingCharacters(in: .whitespacesAndNewlines)
                entries.append(trimmed)
            }
            current = nil
            capture = nil
            return
        }
        guard let shot = capture, shot.field == name else { return }
        commit(shot.text, field: name)
        capture = nil
    }

    private func commit(_ raw: String, field: String) {
        guard current != nil else { return }
        switch field {
        case "title":
            current?.title = raw
        case "link":
            let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { current?.link = text }
        case "summary", "description":
            current?.summary = raw
        case "content", "encoded":
            current?.body = raw
        case "published", "pubdate", "date":
            if let date = Self.date(raw) { current?.date = date }
        case "updated":
            if current?.date == nil, let date = Self.date(raw) { current?.date = date }
        default:
            break
        }
    }

    private let interesting: Set<String> = [
        "title", "summary", "description", "content", "encoded",
        "published", "updated", "pubdate", "date",
    ]

    /// `media:thumbnail` 这种带前缀的统一剥掉前缀再认。
    private func local(_ name: String) -> String {
        (name.split(separator: ":").last.map(String.init) ?? name).lowercased()
    }

    static func date(_ raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: text) { return date }
        iso.formatOptions = [.withInternetDateTime]
        if let date = iso.date(from: text) { return date }
        for format in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z",
                       "EEE, dd MMM yyyy HH:mm Z", "dd MMM yyyy HH:mm:ss Z",
                       "yyyy-MM-dd HH:mm:ss Z", "yyyy-MM-dd"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
