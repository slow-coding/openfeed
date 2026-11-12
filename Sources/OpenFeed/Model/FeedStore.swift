import Foundation
import Combine

@MainActor
final class FeedStore: ObservableObject {
    enum Phase: Equatable {
        case idle
        case running(String)
        case failed(String)

        var isRunning: Bool { if case .running = self { return true }; return false }
    }

    @Published private(set) var snapshot: FeedSnapshot
    @Published private(set) var phase: Phase = .idle
    /// 外网那一路的状态。与 `phase` 分开：两件事不共用一个转圈，
    /// 手抽一次外网不该把「今天」那一页的头改成拉 GitHub。
    @Published private(set) var signalPhase: Phase = .idle
    @Published private(set) var prefs: Preferences
    @Published private(set) var lastAdded: Int = 0
    /// 收藏的条目，新收的在上。来源是 bookmarks.json，不跟着 feed 那两天的窗口过期。
    @Published private(set) var bookmarks: [Bookmark] = []
    /// 指针停在哪一条上（预览窗靠它决定显示什么）
    @Published var hoveredID: String?

    private(set) var config: FeedConfig

    private var seen: SeenIndex
    private var savedIDs: Set<String> = []
    private var retryAfter: Date?

    init() {
        Paths.ensure()
        config = FeedConfig.load()
        snapshot = Self.loadSnapshot()
        seen = SeenIndex.load()
        prefs = Preferences.load()
        bookmarks = BookmarksFile.load()
        savedIDs = Set(bookmarks.map { $0.id })
        NotificationCenter.default.addObserver(forName: .openFeedCoreLine, object: nil, queue: .main) { note in
            guard let id = note.userInfo?["id"] as? String,
                  let line = note.userInfo?["line"] as? String else { return }
            Task { @MainActor in FeedStore.shared?.applyCoreLine(id: id, line: line) }
        }
        warmImages()
    }

    /// 面板上的图提前抓好：等鼠标停上去才抓，卡里要空好几秒。
    /// 抓过的直接从盘上命中，所以开机、拉完都跑一遍不贵。
    private func warmImages() {
        let ordered = sections().flatMap { $0.items }
        Task.detached(priority: .utility) { await KeyImage.prewarm(items: ordered) }
    }

    /// AppDelegate 建的这一个；通知和自检口子都要能找到它。
    static weak var shared: FeedStore?

    // MARK: - 读

    var items: [FeedItem] { snapshot.items }

    func item(_ id: String) -> FeedItem? { snapshot.items.first { $0.id == id } }

    var hoveredItem: FeedItem? { hoveredID.flatMap(item) }

    func unread(todayOnly: Bool = true) -> Int {
        snapshot.items.filter { item in
            guard item.visitedAt == nil else { return false }
            return todayOnly ? item.isNewToday : true
        }.count
    }

    /// 按「发现的那一天」分节；同一天里按你拖过的顺序，没拖过的按价值排。
    func sections() -> [(day: Date, items: [FeedItem])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [FeedItem]] = [:]
        for item in snapshot.items {
            let day = calendar.startOfDay(for: item.foundAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(item)
        }
        return order.map { day in
            let bucket = buckets[day] ?? []
            let stored = snapshot.order[ImageStore.dayKey(day)] ?? []
            guard !stored.isEmpty else {
                return (day, bucket.sorted { $0.value > $1.value })
            }
            let rank = Dictionary(uniqueKeysWithValues: stored.enumerated().map { ($1, $0) })
            let sorted = bucket.sorted { lhs, rhs in
                let left = rank[lhs.id] ?? Int.max
                let right = rank[rhs.id] ?? Int.max
                if left == right { return lhs.value > rhs.value }
                return left < right
            }
            return (day, sorted)
        }
    }

    var cacheText: String { ImageStore.shared.totalText }

    // MARK: - 收藏（稍后再读）

    func isSaved(_ id: String) -> Bool { savedIDs.contains(id) }

    /// 收藏不动「看过没看过」：收起来的意思是还没读，标记读过是另一件事。
    func toggleSaved(_ item: FeedItem) {
        if savedIDs.contains(item.id) {
            bookmarks.removeAll { $0.id == item.id }
            savedIDs.remove(item.id)
        } else {
            bookmarks.insert(Bookmark(savedAt: Date(), item: item), at: 0)
            savedIDs.insert(item.id)
        }
        BookmarksFile.save(bookmarks)
    }

    /// 收藏列表按「哪天收的」分节，新的在上。组的不是找到的那一天：
    /// 这一列是留给自己回头读的排队，收的那天才是它的位置。
    func savedSections() -> [(day: Date, items: [FeedItem])] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [FeedItem]] = [:]
        for bookmark in bookmarks.sorted(by: { $0.savedAt > $1.savedAt }) {
            let day = calendar.startOfDay(for: bookmark.savedAt)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(bookmark.item)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    /// 还留在 feed 里的收藏，内容跟着最新那份走：星数、一句话、看过没看过都会变。
    /// 已经被裁掉的保持收下来时那份，这正是收藏要的效果。
    private func syncBookmarkCopies() {
        guard !bookmarks.isEmpty else { return }
        var byID: [String: FeedItem] = [:]
        for item in snapshot.items { byID[item.id] = item }
        var changed = false
        for index in bookmarks.indices {
            guard let fresh = byID[bookmarks[index].id], fresh != bookmarks[index].item else { continue }
            bookmarks[index].item = fresh
            changed = true
        }
        if changed { BookmarksFile.save(bookmarks) }
    }

    // MARK: - 写

    func setHour(_ hour: Int) {
        config.hour = hour
        config.save()
    }

    /// code 空串 = 跟系统语言。
    func setLanguage(_ code: String) {
        config.uiLang = code
        config.save()
        L.reset()
        objectWillChange.send()
    }

    func setHover(_ item: FeedItem?) {
        let next = item?.id
        if hoveredID != next { hoveredID = next }
    }

    func markVisited(_ item: FeedItem) {
        let now = Date()
        if let index = snapshot.items.firstIndex(where: { $0.id == item.id }),
           snapshot.items[index].visitedAt == nil {
            snapshot.items[index].visitedAt = now
            prefs.noteClick(item)
            prefs.save()
            save()
        }
        // 从收藏栏里点开的那条，回来也该是逼下去的——它可能早不在 feed 里了。
        if let index = bookmarks.firstIndex(where: { $0.id == item.id }),
           bookmarks[index].item.visitedAt == nil {
            bookmarks[index].item.visitedAt = now
            BookmarksFile.save(bookmarks)
        }
    }

    /// 复制 = 要拿去用的信号。算读过了，也记偏好——比点开重一档。
    /// 真往剪贴板里写的事由界面做，这里只管记账：模型层不该 import AppKit。
    func recordCopy(_ item: FeedItem) {
        guard let index = snapshot.items.firstIndex(where: { $0.id == item.id }) else { return }
        if snapshot.items[index].visitedAt == nil {
            snapshot.items[index].visitedAt = Date()
        }
        prefs.noteCopy(item)
        prefs.save()
        save()
    }

    func markAllVisited() {
        let now = Date()
        for index in snapshot.items.indices where snapshot.items[index].visitedAt == nil {
            snapshot.items[index].visitedAt = now
        }
        save()
    }

    func mute(_ item: FeedItem) {
        if item.isRepo {
            let key = item.subtitle.lowercased() + "/" + item.title.lowercased()
            if !seen.muted.contains(key) { seen.muted.append(key) }
            seen.save()
        }
        snapshot.items.removeAll { $0.id == item.id }
        // 静音也是信号：这条线往后少推。
        prefs.noteMute(item)
        prefs.save()
        save()
    }

    /// 拖一次：重排这一天，并把「谁该在谁上面」喂给偏好。
    func move(_ id: String, before targetID: String, day: Date) {
        guard id != targetID else { return }
        let key = ImageStore.dayKey(day)
        let current = sections().first { Calendar.current.isDate($0.day, inSameDayAs: day) }?.items ?? []
        var ids = current.map { $0.id }
        guard let from = ids.firstIndex(of: id), let targetIndex = ids.firstIndex(of: targetID) else { return }

        var to = targetIndex
        if from < to { to -= 1 }
        guard from != to else { return }

        let passed = from < targetIndex
            ? Array(ids[(from + 1)...targetIndex])
            : Array(ids[targetIndex..<from])
        ids.remove(at: from)
        ids.insert(id, at: to)
        snapshot.order[key] = ids

        if let moved = item(id) {
            for otherID in passed.prefix(3) {
                guard let other = item(otherID) else { continue }
                if from > targetIndex {
                    prefs.learn(winner: moved, loser: other)
                } else {
                    prefs.learn(winner: other, loser: moved)
                }
            }
            prefs.save()
            rescore()
        }
        save()
    }

    /// 偏好变了就当场重算价值：拖完立刻能看到「价值」跟着动，这才叫在学我。
    func rescore() {
        let now = Date()
        for index in snapshot.items.indices {
            let scored = ValueModel.score(snapshot.items[index], prefs: prefs, now: now)
            snapshot.items[index].value = scored.value
            snapshot.items[index].reasons = scored.reasons
        }
    }

    func applyCoreLine(id: String, line: String) {
        guard let index = snapshot.items.firstIndex(where: { $0.id == id }) else { return }
        guard snapshot.items[index].coreLine != line else { return }
        snapshot.items[index].coreLine = line
        save()
    }

    /// 预热算完的、以及别的窗口算好的，都从这里补进条目。
    func fillCoreLines() {
        var changed = false
        for index in snapshot.items.indices where snapshot.items[index].coreLine == nil {
            if let line = CoreValue.cached(snapshot.items[index].id) {
                snapshot.items[index].coreLine = line
                changed = true
            }
        }
        if changed { save() }
    }

    /// 打分。当场把今天的顺序钉住：正在评的时候列表不该跳。
    func setRating(_ stars: Int, for item: FeedItem) {
        let key = ImageStore.dayKey(item.foundAt)
        if snapshot.order[key] == nil {
            let current = sections().first { Calendar.current.isDate($0.day, inSameDayAs: item.foundAt) }?
                .items.map { $0.id } ?? []
            if !current.isEmpty { snapshot.order[key] = current }
        }
        Ratings.set(item.id, stars: stars)
        if let index = snapshot.items.firstIndex(where: { $0.id == item.id }) {
            snapshot.items[index].rating = max(0, min(5, stars))
            if stars > 0 { prefs.noteRating(item, stars: stars) }
            prefs.save()
        }
        rescore()
        save()
    }

    /// 偏好文档改了：重算所有条目的价值并按新权重排。
    func applyPreferencesDoc(_ text: String) {
        PreferencesDoc.save(text)
        // 文档变了就取消手动顺序，让新权重立刻生效
        snapshot.order = [:]
        rescore()
        save()
    }

    func resetPreferences() {
        prefs = Preferences()
        prefs.save()
        snapshot.order = [:]
        save()
    }

    @discardableResult
    func clearCache() -> Int {
        let count = ImageStore.shared.clear()
        snapshot.lastCacheSweep = Date()
        snapshot.lastCacheSweepCount = count
        save()
        return count
    }

    // MARK: - 拉取

    /// - Parameter manual: 手点的。手点的不管今天是第几次都跑；自动的看时间窗。
    func refresh(manual: Bool) async {
        guard !phase.isRunning else { return }
        if !manual, let retryAfter, Date() < retryAfter { return }

        let fetcher = Fetcher()
        let now = Date()
        let authorized = fetcher.authorized
        let queries = config.queries.filter { authorized || !$0.needsAuth }
        let total = queries.count

        // 手动刷新 = 再掃一遍：第一页照拉（防漏新爆款），再接一页更深的结果。
        // 连戳几次刷新就是往后翻页，不会每轮拿回同一批——这就是「不够看再掃一下」。
        // 未认证时搜索额度只有 10 次/分钟，翻页会把第一页也拖成 403，所以只在认证后翻。
        let deepPage: Int? = manual ? 2 + (snapshot.scanRound % 8) : nil
        // 未认证时搜索额度只有 10 次/分钟，只有前三条线翻深页，不然第一页也会被拖成 403。
        let deepBudget = authorized ? queries.count : 3

        phase = .running(L.t("搜索 0/\(total)", "search 0/\(total)"))

        async let releaseHits = loadReleases(fetcher: fetcher, since: now.addingTimeInterval(-14 * 86_400))
        async let storyHits = loadStories(fetcher: fetcher, since: now.addingTimeInterval(-14 * 86_400),
                                          page: deepPage.map { $0 - 1 })

        var repos: [RepoHit] = []
        var report: [String] = []
        var failures = 0
        var done = 0
        var rateLimited = false

        // 三条一并发：一条 0.8 秒，串着跑就是十几秒的转圈。
        for chunk in Array(queries.enumerated()).chunked(3) {
            if rateLimited { break }
            let results = await withTaskGroup(of: (QueryConfig, Result<[RepoHit], Error>).self) { group in
                for (index, query) in chunk {
                    let deeper = index < deepBudget ? deepPage : nil
                    group.addTask {
                        do {
                            var hits = try await fetcher.search(query, now: now)
                            // 深页拿不到只算「这一轮没有库存」，不算这条线挂了。
                            if let deeper, let more = try? await fetcher.search(query, now: now, page: deeper) {
                                hits.append(contentsOf: more)
                            }
                            return (query, .success(hits))
                        }
                        catch { return (query, .failure(error)) }
                    }
                }
                var collected: [(QueryConfig, Result<[RepoHit], Error>)] = []
                for await result in group { collected.append(result) }
                return collected
            }
            for (query, result) in results {
                done += 1
                phase = .running(L.t("搜索 \(done)/\(total) · \(query.lane)", "search \(done)/\(total) · \(query.lane)"))
                switch result {
                case .success(let hits):
                    repos.append(contentsOf: hits)
                    report.append("\(query.lane) \(hits.count)")
                case .failure(let error):
                    failures += 1
                    report.append("\(query.lane) ✗ \(error.localizedDescription)")
                    if let fetchError = error as? FetchError, fetchError.isRateLimit {
                        rateLimited = true
                        if case .rateLimited(_, let reset) = fetchError {
                            retryAfter = reset ?? Date().addingTimeInterval(60)
                        }
                    }
                }
            }
        }

        phase = .running(L.t("版本与讨论", "releases & discussions"))
        let releases = await releaseHits
        let stories = await storyHits
        report.append(L.t("版本 \(releases.count) 条 / 讨论 \(stories.count) 条",
                              "releases \(releases.count) / discussions \(stories.count)"))

        // 榜单不能跟搜索挤在一起发：这台机器上 URLSession 对 github.com 的连接
        // 在并发风里会整批超时，空下来一次拿一页是稳的。
        let trend = await loadTrending(fetcher: fetcher, now: now)
        repos.append(contentsOf: trend.hits)
        if let error = trend.error {
            report.append(L.t("榜单 \(trend.hits.count) 条 ✗ \(error)",
                              "trending \(trend.hits.count) ✗ \(error)"))
        } else if config.trending.enabled {
            report.append(L.t("榜单 \(trend.total) 条 · 留下 \(trend.hits.count) 条",
                              "trending \(trend.total) → \(trend.hits.count) in lanes"))
        }
        if !authorized {
            report.append(L.t("未授权：只跑 \(total) 条查询，额度 10 次/分",
                             "unauthorized: \(total) queries only, 10/min"))
        }

        prefs.decay()
        prefs.save()

        let merged = Merge.run(repos: repos, releases: releases, stories: stories,
                               existing: snapshot.items, seen: seen, prefs: prefs,
                               order: snapshot.order, exploreLanes: Set(config.exploreLanes), now: now,
                               postKeepDays: config.signals.keepDays)
        seen = merged.seen
        seen.save()
        lastAdded = merged.added

        // 撞额度算「没拉全」：这一批先用着，但不算今天已完成，额度回来后会再补一次。
        let succeeded = !rateLimited && failures <= max(1, queries.count / 4)
        snapshot = FeedSnapshot(
            generatedAt: now,
            items: merged.items,
            lastSuccessAt: succeeded ? now : snapshot.lastSuccessAt,
            report: report,
            order: merged.order,
            lastCacheSweep: snapshot.lastCacheSweep,
            lastCacheSweepCount: snapshot.lastCacheSweepCount,
            scanRound: manual ? snapshot.scanRound + 1 : snapshot.scanRound,
            lastSignalAt: snapshot.lastSignalAt,
            signalFound: snapshot.signalFound,
            signalAdded: snapshot.signalAdded,
            signalReport: snapshot.signalReport
        )

        if succeeded {
            warmImages()
            Task { [weak self] in
                guard let self else { return }
                let pending = self.snapshot.items
                await CoreValue.prewarm(items: pending, limit: 40)
                self.fillCoreLines()
            }
            // 只留今天和昨天的图，更老的在盘上不该继续占地方。
            let keep: Set<String> = [
                ImageStore.dayKey(now),
                ImageStore.dayKey(now.addingTimeInterval(-86_400))
            ]
            let removed = ImageStore.shared.prune(keeping: keep)
            snapshot.lastCacheSweep = Date()
            snapshot.lastCacheSweepCount = removed
            phase = .idle
            retryAfter = nil
        } else {
            phase = .failed(rateLimited ? L.t("搜索额度用完了，过一会再试", "Search quota used up — try again later")
                                        : L.t("搜索全挂了：\(report.first ?? "")", "all searches failed: \(report.first ?? "")"))
            if !rateLimited { retryAfter = Date().addingTimeInterval(15 * 60) }
        }
        syncBookmarkCopies()
        save()
    }

    private struct TrendingPull {
        var hits: [RepoHit] = []
        var total: Int = 0
        var error: String?
    }

    /// 榜是 HTML，跟搜索线并行跑；挂了只报一行，不拖垮今天这一轮。
    private func loadTrending(fetcher: Fetcher, now: Date) async -> TrendingPull {
        let trending = config.trending
        guard trending.enabled else { return TrendingPull() }
        let lanes = Lanes.table(config)
        let periods = trending.periods.filter { ["daily", "weekly", "monthly"].contains($0) }
        guard !periods.isEmpty else { return TrendingPull() }

        var pull = TrendingPull()
        // 一次发一页：两个榜并行发在这台机器上会把整个域名拖成超时。
        for period in periods {
            let out = await fetcher.trending(period: period, lanes: lanes,
                                             limit: trending.limit, now: now)
            pull.hits.append(contentsOf: out.hits)
            pull.total += out.total
            if let error = out.error { pull.error = error }
        }
        return pull
    }

    private func loadReleases(fetcher: Fetcher, since: Date) async -> [ReleaseHit] {
        var all: [ReleaseHit] = []
        await withTaskGroup(of: [ReleaseHit].self) { group in
            var queue = config.releases.makeIterator()
            var running = 0
            while running < 6, let repo = queue.next() {
                group.addTask { await fetcher.releases(for: repo, since: since) }
                running += 1
            }
            while let done = await group.next() {
                all.append(contentsOf: done)
                if let repo = queue.next() {
                    group.addTask { await fetcher.releases(for: repo, since: since) }
                }
            }
        }
        return all.sorted { $0.publishedAt > $1.publishedAt }
    }

    // MARK: - 外网那一路（手抽）

    /// 手点才跑：X 与博客都在墙外，定时去撞只会每早白等一轮超时。
    /// 抽一次就重读一遍 config，改完中转地址不用重启 app。
    func pullSignals() async {
        guard !signalPhase.isRunning else { return }
        config = FeedConfig.load()
        let signals = config.signals
        guard signals.enabled else {
            signalPhase = .failed(L.t("外部源在 config 里关着", "external sources are off in config"))
            return
        }
        let sources = Signals.sources(signals)
        guard !sources.isEmpty else {
            signalPhase = .failed(L.t("没有配源：feeds 与 xRelay 都是空的",
                                      "no sources: feeds and xRelay are both empty"))
            return
        }

        signalPhase = .running(L.t("抽 \(sources.count) 个源", "pulling \(sources.count) sources"))
        let now = Date()
        let (hits, report) = await Signals.fetch(signals, now: now)

        let merged = Merge.signals(hits: hits, existing: snapshot.items, prefs: prefs,
                                   now: now, keepDays: signals.keepDays)
        snapshot.items = merged.items
        snapshot.lastSignalAt = now
        snapshot.signalFound = hits.count
        snapshot.signalAdded = merged.added
        snapshot.signalReport = report

        // 新抽到的顶在今天最上面：抽出来的东西该出现在你看它的地方。
        let liveIDs = Set(merged.items.map { $0.id })
        let todayKey = ImageStore.dayKey(now)
        let kept = (snapshot.order[todayKey] ?? [])
            .filter { liveIDs.contains($0) && !merged.newIDs.contains($0) }
        snapshot.order[todayKey] = merged.newIDs + kept

        // 有源挂了但拿到了东西，就不算失败：哪几个挂了写在状态行里。
        let failed = report.filter { $0.contains("✗") }
        if hits.isEmpty {
            signalPhase = .failed(failed.isEmpty
                ? L.t("这次没有命中", "nothing matched this time")
                : L.t("都没通：\(failed.first ?? "")", "all sources down: \(failed.first ?? "")"))
        } else {
            signalPhase = .idle
        }
        save()
    }

    private func loadStories(fetcher: Fetcher, since: Date, page: Int? = nil) async -> [StoryHit] {
        var all: [StoryHit] = []
        await withTaskGroup(of: [StoryHit].self) { group in
            for query in config.stories {
                group.addTask {
                    var hits = await fetcher.stories(query: query, since: since)
                    if let page, !hits.isEmpty {
                        hits.append(contentsOf: await fetcher.stories(query: query, since: since, page: page))
                    }
                    return hits
                }
            }
            for await hits in group {
                all.append(contentsOf: hits)
            }
        }
        return all
    }

    // MARK: - 盘

    private static func loadSnapshot() -> FeedSnapshot {
        guard let data = try? Data(contentsOf: Paths.feed),
              let snapshot = try? JSONDecoder.openFeed.decode(FeedSnapshot.self, from: data)
        else {
            return FeedSnapshot(generatedAt: .distantPast, items: [], lastSuccessAt: nil)
        }
        return snapshot
    }

    private func save() {
        guard let data = try? JSONEncoder.openFeed.encode(snapshot) else { return }
        try? data.write(to: Paths.feed, options: .atomic)
    }
}

/// 每天的那个点 + 睡醒补跑。规则只有一条：过了点、今天还没成功拉过，就拉。
enum Scheduler {
    static func isDue(lastSuccess: Date?, now: Date = Date(), hour: Int) -> Bool {
        let calendar = Calendar.current
        guard let today = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) else { return false }
        guard now >= today else { return false }
        guard let lastSuccess else { return true }
        return lastSuccess < today
    }

    static func nextRun(hour: Int, now: Date = Date()) -> Date {
        let calendar = Calendar.current
        let today = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: now) ?? now
        if now < today { return today }
        return calendar.date(byAdding: .day, value: 1, to: today) ?? today
    }
}

extension Array {
    func chunked(_ size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map { Array(self[$0..<Swift.min($0 + size, count)]) }
    }
}
