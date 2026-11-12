import Foundation

/// 把一段文字（仓库名 + 简介）对到某条兴趣线上。
/// 词表就是 config 里那份 `laneKeywords`——Trending 榜没有 topic 字段，
/// 只能靠「这条线平时用什么词」来筛。
enum Lanes {
    struct Lane {
        let name: String
        let words: [String]
    }

    /// 顺序就是同分时的优先级：查询里写过的那几条线先来，其余按名字排，
    /// 不跟着字典的遍历顺序漂。
    static func table(_ config: FeedConfig) -> [Lane] {
        var seen = Set<String>()
        var lanes: [Lane] = []
        func add(_ name: String) {
            guard !name.isEmpty, !seen.contains(name) else { return }
            seen.insert(name)
            let words = config.laneKeywords[name] ?? [name.lowercased()]
            lanes.append(Lane(name: name, words: words.map { $0.lowercased() }))
        }
        for query in config.queries { add(query.lane) }
        for name in config.laneKeywords.keys.sorted() { add(name) }
        for name in config.exploreLanes { add(name) }
        return lanes
    }

    /// 每条线把命中的词长度加起来，最具体的胜出：「design system」要比「agent」这种泛词硬。
    /// 一条都没命中的返回 nil——榜上那些跟你无关的项目不该占行。
    static func match(text: String, table: [Lane]) -> String? {
        let lowered = text.lowercased()
        var best: (lane: String, score: Int)?
        for lane in table {
            let score = lane.words.reduce(0) { $0 + (lowered.contains($1) ? $1.count : 0) }
            if score > 0, score > (best?.score ?? 0) { best = (lane.name, score) }
        }
        return best?.lane
    }
}
