import Foundation

/// 见过的仓库。星数每天记一次，第二天就能算出「这一周涨了多少」。
struct SeenRepo: Codable {
    var stars: Int
    var firstSeen: Date
    var lastSeen: Date
}

struct SeenIndex: Codable {
    var repos: [String: SeenRepo] = [:]
    var muted: [String] = []

    var mutedSet: Set<String> { Set(muted) }

    static func load() -> SeenIndex {
        guard let data = try? Data(contentsOf: Paths.seen),
              let index = try? JSONDecoder.openFeed.decode(SeenIndex.self, from: data)
        else { return SeenIndex() }
        return index
    }

    func save() {
        guard let data = try? JSONEncoder.openFeed.encode(self) else { return }
        try? data.write(to: Paths.seen, options: .atomic)
    }
}

enum Merge {
    /// 只留今天和昨天：默认只看当天，最多回退一天。
    static let keepDays = 2
    /// 外网帖子另算：抽一次不容易，留得比 GitHub 那两天久。
    static let postKeepDays = 21

    static func run(repos: [RepoHit], releases: [ReleaseHit], stories: [StoryHit],
                    existing: [FeedItem], seen: SeenIndex, prefs: Preferences,
                    order: [String: [String]], exploreLanes: Set<String>, now: Date,
                    postKeepDays: Int = Merge.postKeepDays)
        -> (items: [FeedItem], seen: SeenIndex, added: Int, order: [String: [String]]) {
        var index = seen
        let muted = seen.mutedSet
        var byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        // release 的标题改成取正文了，副标题里也带上版本号：盘上旧行（副标题只有 owner/repo）整体丢掉，下次抓取按新规则重建。
        byID = byID.filter { $0.value.kind != .release || $0.value.subtitle.contains(" ") }
        var added = 0

        // 同一条仓库可能被好几条查询命中：留第一次出现的那条兴趣线，星数取最大值；
        // 星数一样时榜上的那条更值钱——它有「今天涨了多少」，也知道该归哪条线。
        var uniqueRepos: [String: RepoHit] = [:]
        for hit in repos {
            let key = hit.fullName.lowercased()
            if let old = uniqueRepos[key] {
                if hit.stars > old.stars || (hit.stars == old.stars && hit.trending && !old.trending) {
                    uniqueRepos[key] = hit
                }
                continue
            }
            uniqueRepos[key] = hit
        }

        var freshIDs: [String] = []

        for (key, hit) in uniqueRepos {
            guard !muted.contains(key) else { continue }
            // 「awesome 列表」不算新东西：搜 topic 时它们永远排在前面，一进来就把 feed 淹了。
            guard !Self.isList(key, description: hit.description) else { continue }
            let previous = index.repos[key]
            let delta = previous.map { hit.stars - $0.stars } ?? nil
            let isFirstSighting = previous == nil

            let existingItem = byID["repo:\(key)"]
            let climbed = (delta ?? 0) >= 300

            // 榜上还在：只更新星数和今天涨了多少，不降成「新进来的一条」。
            // 反复手动刷新时，同一批榜不该每次都被算成新增。
            if !isFirstSighting, hit.trending, let existingItem {
                var live = existingItem
                live.stars = hit.stars
                live.language = hit.language ?? live.language
                if let gained = hit.starsGained { live.starsDelta = gained }
                live.trendPeriod = hit.trendPeriod ?? live.trendPeriod
                byID[live.id] = live
                continue
            }

            if isFirstSighting {
                // 「还在涨」那几条查询一把能拉回几百个老项目：第一次只记账，不上版面。
                // 从第二天起它们有了星数差，真涨起来的才冒头。
                if hit.velocity {
                    index.repos[key] = SeenRepo(stars: hit.stars, firstSeen: now, lastSeen: now)
                    continue
                }
            } else if let existingItem {
                // 见过的项目不再进今天的流，只有这几天又涨了不少才重新冒上来。
                let days = now.timeIntervalSince(existingItem.foundAt) / 86_400
                if !(climbed && days >= 3) { continue }
            } else {
                // 上一轮被上限挤掉的：只有涨星才给它第二次机会；榜上的除外，
                // 它这次又是榜上今天在涨的那批。
                if !climbed, hit.trendPeriod == nil { continue }
            }

            index.repos[key] = SeenRepo(
                stars: hit.stars,
                firstSeen: previous?.firstSeen ?? now,
                lastSeen: now
            )

            let exploration = exploreLanes.contains(hit.lane)
            var item = FeedItem(
                id: "repo:\(key)",
                kind: .repo,
                title: hit.fullName.split(separator: "/").last.map(String.init) ?? hit.fullName,
                subtitle: String(hit.fullName.split(separator: "/").first ?? ""),
                summary: hit.description.plainSummary,
                url: hit.url,
                imageURL: hit.imageURL,
                avatarURL: hit.avatarURL,
                stars: hit.stars,
                language: hit.language,
                starsDelta: hit.trendPeriod != nil ? (hit.starsGained ?? delta) : delta,
                trendPeriod: hit.trendPeriod,
                createdAt: hit.createdAt,
                foundAt: existingItem?.foundAt ?? now,
                lane: hit.lane,
                visitedAt: existingItem?.visitedAt,
                isExploration: exploration
            )
            let scored = ValueModel.score(item, prefs: prefs, now: now)
            item.value = scored.value
            item.reasons = scored.reasons
            if byID[item.id] == nil { added += 1; freshIDs.append(item.id) }
            byID[item.id] = item
        }

        for hit in releases {
            let key = "release:\(hit.repo.lowercased())@\(hit.tag)"
            let seen = byID[key]
            if var old = seen {
                // 标题的取法会改：同样的版本号，标题和原文跟着最新的取法走，看过没看过不变。
                old.title = hit.title
                old.subtitle = "\(hit.repo) \(hit.tag)"
                old.summary = String(hit.notes.prefix(220))
                byID[key] = old
                continue
            }
            var item = FeedItem(
                id: key,
                kind: .release,
                title: hit.title,
                subtitle: "\(hit.repo) \(hit.tag)",
                summary: String(hit.notes.prefix(220)),
                url: hit.url,
                imageURL: URL(string: "https://opengraph.githubassets.com/1/\(hit.repo)"),
                avatarURL: nil,
                stars: nil,
                language: nil,
                starsDelta: nil,
                createdAt: hit.publishedAt,
                foundAt: now,
                lane: "关注项目"
            )
            let scored = ValueModel.score(item, prefs: prefs, now: now)
            item.value = scored.value
            item.reasons = scored.reasons
            byID[key] = item
            added += 1
            freshIDs.append(item.id)
        }

        for hit in stories {
            let key = "story:\(hit.url.absoluteString)"
            if byID[key] != nil { continue }
            var item = FeedItem(
                id: key,
                kind: .story,
                title: hit.title,
                subtitle: hit.domain,
                summary: "",
                url: hit.url,
                imageURL: nil,
                avatarURL: nil,
                stars: hit.points,
                language: nil,
                starsDelta: nil,
                createdAt: hit.publishedAt,
                foundAt: now,
                lane: "讨论"
            )
            let scored = ValueModel.score(item, prefs: prefs, now: now)
            item.value = scored.value
            item.reasons = scored.reasons
            byID[key] = item
            added += 1
            freshIDs.append(item.id)
        }

        // 一天最多进 60 条，按价值挑；被挤掉的照样在 seen 里，只是今天不上版面。
        // 版本 / 讨论 / 自己写的帖有明确来源，一天就十几条：先占位，上限挤的是搜来的项目。
        let existingIDs = Set(existing.map { $0.id })
        let fresh = byID.values.filter { $0.foundAt == now && !existingIDs.contains($0.id) }
        if fresh.count > 60 {
            var keep = Set(fresh.filter { $0.kind != .repo }.map(\.id))
            for item in fresh.filter({ $0.kind == .repo }).sorted(by: { $0.value > $1.value })
            where keep.count < 60 {
                keep.insert(item.id)
            }
            for item in fresh where !keep.contains(item.id) {
                byID.removeValue(forKey: item.id)
            }
            // 报「新增几条」要报真上屏面的条数，不能报搜到的条数。
            added = fresh.filter { byID[$0.id] != nil }.count
        }

        let cutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        let postCutoff = now.addingTimeInterval(-Double(postKeepDays) * 86_400)
        var items = byID.values.filter { item in
            item.kind == .post ? item.foundAt >= postCutoff : item.foundAt >= cutoff
        }

        // 今天的一律不裁：新扫到的是往顶上叠、把旧的往下挤，不是把已经见过的刷掉。
        // 只有 days 窗口（keepDays）和总量安全线上限会减，见下。

        // 偏好会变：每次拉取都按当前权重重算一遍价值，排序才是「动态」的。
        for index in items.indices {
            let scored = ValueModel.score(items[index], prefs: prefs, now: now)
            items[index].value = scored.value
            items[index].reasons = scored.reasons
            if items[index].coreLine == nil {
                items[index].coreLine = CoreValue.cached(items[index].id)
            }
            if items[index].rating == 0 {
                items[index].rating = Ratings.value(items[index].id)
            }
        }

        // 偏好变了，没手动排过的那部分要跟着重排。
        items.sort { lhs, rhs in
            if Calendar.current.isDate(lhs.foundAt, inSameDayAs: rhs.foundAt) {
                return lhs.value > rhs.value
            }
            return lhs.foundAt > rhs.foundAt
        }
        if items.count > 400 { items = Array(items.prefix(400)) }

        // 今天新进来的顶在最上面，剩下的保持你拖过的顺序。
        let todayKey = ImageStore.dayKey(now)
        let keptToday = (order[todayKey] ?? []).filter { id in items.contains { $0.id == id } }
        let newToday = items
            .filter { ImageStore.dayKey($0.foundAt) == todayKey && !keptToday.contains($0.id) }
            .sorted { $0.value > $1.value }
            .map { $0.id }
        var nextOrder = order
        nextOrder[todayKey] = newToday + keptToday
        // 过期的日子不再占地方
        for key in nextOrder.keys where key < ImageStore.dayKey(postCutoff) {
            nextOrder.removeValue(forKey: key)
        }

        return (items, index, added, nextOrder)
    }

    /// 外网帖子那一路：只增不去，见过的 URL 不再重排。
    /// 它跟 GitHub 的合并互不影响——那边每天跑，这边手抽一次。
    static func signals(hits: [SignalHit], existing: [FeedItem], prefs: Preferences,
                        now: Date, keepDays: Int = Merge.postKeepDays)
        -> (items: [FeedItem], added: Int, newIDs: [String]) {
        var byID = Dictionary(uniqueKeysWithValues: existing.map { ($0.id, $0) })
        var newIDs: [String] = []

        for hit in hits {
            let key = "post:\(hit.url.absoluteString)"
            // 见过的就这样过去：帖子的时间是发的那个时间，不该因为又抽一遍而变得「新」。
            if byID[key] != nil { continue }
            var item = FeedItem(
                id: key,
                kind: .post,
                title: hit.title,
                subtitle: hit.site,
                summary: hit.summary,
                url: hit.url,
                imageURL: nil,
                avatarURL: nil,
                stars: nil,
                language: nil,
                starsDelta: nil,
                createdAt: hit.publishedAt,
                foundAt: now,
                lane: "外部"
            )
            let scored = ValueModel.score(item, prefs: prefs, now: now)
            item.value = scored.value
            item.reasons = scored.reasons
            byID[key] = item
            newIDs.append(key)
        }

        let postCutoff = now.addingTimeInterval(-Double(keepDays) * 86_400)
        let feedCutoff = now.addingTimeInterval(-Double(Merge.keepDays) * 86_400)
        var items = byID.values.filter { item in
            item.kind == .post ? item.foundAt >= postCutoff : item.foundAt >= feedCutoff
        }

        // 偏好变了，新抽的那几条得按当前权重重排一遍（老的帖子沿用当时的分，不跟着跳）。
        for index in items.indices where newIDs.contains(items[index].id) {
            let scored = ValueModel.score(items[index], prefs: prefs, now: now)
            items[index].value = scored.value
            items[index].reasons = scored.reasons
        }
        items.sort { lhs, rhs in
            if Calendar.current.isDate(lhs.foundAt, inSameDayAs: rhs.foundAt) {
                return lhs.value > rhs.value
            }
            return lhs.foundAt > rhs.foundAt
        }
        if items.count > 400 { items = Array(items.prefix(400)) }
        return (items, newIDs.count, newIDs)
    }

    static func isList(_ fullName: String, description: String) -> Bool {
        let name = fullName.lowercased()
        if name.contains("awesome-") || name.hasSuffix("/awesome") { return true }
        let text = description.lowercased()
        return text.hasPrefix("a curated list") || text.hasPrefix("curated list of")
            || text.contains("awesome list")
    }
}

enum Scoring {
    /// 越新越加分，14 天内线性，之后归零。
    static func ageBonus(_ date: Date, now: Date) -> Double {
        let days = now.timeIntervalSince(date) / 86_400
        return max(0, 14 - days)
    }
}

extension JSONEncoder {
    static var openFeed: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }
}
