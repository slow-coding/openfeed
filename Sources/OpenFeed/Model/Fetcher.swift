import Foundation

struct RepoHit {
    let fullName: String
    let description: String
    let language: String?
    let stars: Int
    let url: URL
    let imageURL: URL?
    let avatarURL: URL?
    let createdAt: Date
    let pushedAt: Date?
    let topics: [String]
    let lane: String
    /// 「还在涨」那一类查询：只在已经跟踪过的项目上用来算涨星，不直接往 feed 里塞
    let velocity: Bool
    /// 从 GitHub Trending 榜抄来的：星数是总数，涨幅用榜上写的那个数
    var trending: Bool = false
    /// "daily" / "weekly" / "monthly"
    var trendPeriod: String? = nil
    /// 榜上写的这段时间涨了多少星
    var starsGained: Int? = nil
}

struct Fetcher {
    private let session: URLSession
    private let token: String?

    init(token: String? = Auth.token) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.httpAdditionalHeaders = ["User-Agent": "OpenFeed/1.0"]
        self.session = URLSession(configuration: config)
        self.token = token
    }

    var authorized: Bool { token != nil }

    // MARK: - GitHub 搜索

    func search(_ query: QueryConfig, now: Date, page: Int = 1) async throws -> [RepoHit] {
        let since = Self.day(now.addingTimeInterval(-Double(query.days) * 86_400))
        let recent = Self.day(now.addingTimeInterval(-7 * 86_400))
        let text = query.q
            .replacingOccurrences(of: "{since}", with: since)
            .replacingOccurrences(of: "{recent}", with: recent)
        guard var components = URLComponents(string: "https://api.github.com/search/repositories") else {
            return []
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: text),
            URLQueryItem(name: "sort", value: query.sort),
            URLQueryItem(name: "order", value: "desc"),
            URLQueryItem(name: "per_page", value: String(min(query.limit, 50))),
            URLQueryItem(name: "page", value: String(max(1, page)))
        ]
        guard let url = components.url else { return [] }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { return [] }
        if http.statusCode != 200 {
            let message = (try? JSONDecoder().decode(GitHubError.self, from: data))?.message ?? "HTTP \(http.statusCode)"
            if http.statusCode == 403 || http.statusCode == 429 {
                // 额度是按分钟滚的，响应头里有准确的恢复时刻
                let reset = http.value(forHTTPHeaderField: "x-ratelimit-reset").flatMap(TimeInterval.init)
                throw FetchError.rateLimited(message, reset: reset.map { Date(timeIntervalSince1970: $0) })
            }
            throw FetchError.search(message)
        }
        let decoded = try JSONDecoder.openFeed.decode(GitHubSearch.self, from: data)
        let hits = decoded.items.map { repo in
            RepoHit(
                fullName: repo.fullName,
                description: repo.description ?? "",
                language: repo.language,
                stars: repo.stargazersCount,
                url: repo.htmlURL,
                imageURL: URL(string: "https://opengraph.githubassets.com/1/\(repo.fullName)"),
                avatarURL: URL(string: repo.owner.avatarURL.absoluteString + "&s=80"),
                createdAt: repo.createdAt,
                pushedAt: repo.pushedAt,
                topics: repo.topics ?? [],
                lane: query.lane,
                velocity: query.sort == "updated"
            )
        }
        guard !query.must.isEmpty else { return hits }
        let anchors = query.must.map { $0.lowercased() }
        return hits.filter { hit in
            let text = (hit.fullName + " " + hit.description + " " + hit.topics.joined(separator: " ")).lowercased()
            return anchors.contains { text.contains($0) }
        }
    }

    // MARK: - GitHub Trending 榜

    /// 榜是 HTML，没有 API。跟搜索一样占一并发位置，但不要额度。
    func trending(period: String, lanes: [Lanes.Lane], limit: Int, now: Date = Date())
        async -> (hits: [RepoHit], total: Int, error: String?) {
        guard let url = URL(string: "https://github.com/trending?since=\(period)") else {
            return ([], 0, "bad url")
        }
        var request = URLRequest(url: url, timeoutInterval: 8)
        // 不给 UA 的话 github.com 会当成脚本：它一直是 200，但拿到的壳不一定有榜。
        request.setValue("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                         + "AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                         forHTTPHeaderField: "User-Agent")
        request.setValue("text/html", forHTTPHeaderField: "Accept")

        // 这台机器上 URLSession 连 github.com 会成片超时（curl 一直是通的），
        // 一页一两秒就能拿到的请求，值得给三次机会。
        var html: String?
        var lastError = "no response"
        for attempt in 1...3 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let status = response as? HTTPURLResponse else { lastError = "not http"; continue }
                guard status.statusCode == 200 else { lastError = "HTTP \(status.statusCode)"; break }
                guard let text = String(data: data, encoding: .utf8) else {
                    lastError = "\(data.count)B not utf8"; break
                }
                html = text
                break
            } catch {
                lastError = (error as NSError).localizedDescription
                if attempt < 3 { try? await Task.sleep(nanoseconds: 600_000_000) }
            }
        }
        guard let html else { return ([], 0, lastError) }

        var parsed = Self.parseTrending(html, period: period, lanes: lanes, now: now)
        if parsed.hits.count > limit { parsed.hits = Array(parsed.hits.prefix(limit)) }
        return (parsed.hits, parsed.total, nil)
    }

    /// 纯解析，夹具能直接喂。榜上没有建仓日期、没有 topics，只有语言、总星和这段时间涨的星；
    /// 能不能留下看 `laneKeywords` 对不上的就丢——榜是大家的榜，feed 只看你那几条线。
    static func parseTrending(_ html: String, period: String, lanes: [Lanes.Lane], now: Date = Date())
        -> (hits: [RepoHit], total: Int) {
        let rows = matches(#"<article class="Box-row">([\s\S]*?)</article>"#, in: html)
        var hits: [RepoHit] = []

        for row in rows {
            guard let slug = firstMatch(#"<h2[^>]*>[\s\S]*?href="/([\w.\-]+/[\w.\-]+)""#, in: row),
                  let starsText = firstMatch(#"/stargazers"[^>]*>[\s\S]*?</svg>\s*([\d,]+)"#, in: row),
                  let stars = Int(starsText.replacingOccurrences(of: ",", with: ""))
            else { continue }

            let gained = firstMatch(#"([\d,]+)\s+stars\s+(?:today|this week|this month)"#, in: row)
                .flatMap { Int($0.replacingOccurrences(of: ",", with: "")) }
            let language = firstMatch(#"itemprop="programmingLanguage">([^<]+)<"#, in: row)
            let description = firstMatch(#"<p class="col-9 color-fg-muted my-1[^"]*">([\s\S]*?)</p>"#, in: row)
                .map(plainText) ?? ""
            guard let lane = Lanes.match(text: slug + " " + description, table: lanes) else { continue }

            hits.append(RepoHit(
                fullName: slug,
                description: description,
                language: language,
                stars: stars,
                url: URL(string: "https://github.com/\(slug)")!,
                imageURL: URL(string: "https://opengraph.githubassets.com/1/\(slug)"),
                avatarURL: nil,
                createdAt: now,
                pushedAt: nil,
                topics: [],
                lane: lane,
                velocity: false,
                trending: true,
                trendPeriod: period,
                starsGained: gained
            ))
        }
        return (hits, rows.count)
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).compactMap { match in
            match.numberOfRanges > 1 ? ns.substring(with: match.range(at: 1)) : ns.substring(with: match.range)
        }
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        matches(pattern, in: text).first
    }

    // MARK: - 小工具

    static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// 网页里混着标签与实体，抹成一句能读的话。
    static func plainText(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: "<br\\s*/?>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "</p>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        for (entity, plain) in [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""),
                                ("&#39;", "'"), ("&nbsp;", " ")] {
            text = text.replacingOccurrences(of: entity, with: plain)
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum FetchError: LocalizedError {
    case search(String)
    case rateLimited(String, reset: Date?)

    var errorDescription: String? {
        switch self {
        case .search(let message), .rateLimited(let message, _): return message
        }
    }

    var isRateLimit: Bool {
        if case .rateLimited = self { return true }
        return false
    }
}

private struct GitHubError: Decodable {
    let message: String
}

private struct GitHubSearch: Decodable {
    let items: [GitHubRepo]
}

private struct GitHubRepo: Decodable {
    private enum CodingKeys: String, CodingKey {
        case fullName = "full_name"
        case htmlURL = "html_url"
        case description
        case stargazersCount = "stargazers_count"
        case language
        case topics
        case createdAt = "created_at"
        case pushedAt = "pushed_at"
        case owner
    }

    let fullName: String
    let htmlURL: URL
    let description: String?
    let stargazersCount: Int
    let language: String?
    let topics: [String]?
    let createdAt: Date
    let pushedAt: Date?
    let owner: GitHubOwner

    struct GitHubOwner: Decodable {
        private enum CodingKeys: String, CodingKey {
            case avatarURL = "avatar_url"
        }
        let avatarURL: URL
    }
}

extension JSONDecoder {
    static var openFeed: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}
