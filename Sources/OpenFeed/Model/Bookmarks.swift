import Foundation

/// 收藏的一条：存整份条目，不存 id。
/// feed 只留今天和昨天（Merge.keepDays），只记 id 的话过两天收藏就指向一个空处；
/// 存整份，收藏列表就跟那条流什么时候被裁掉无关。
struct Bookmark: Codable, Hashable, Identifiable {
    var savedAt: Date
    var item: FeedItem

    var id: String { item.id }
}

enum BookmarksFile {
    static func load() -> [Bookmark] {
        guard let data = try? Data(contentsOf: Paths.bookmarks),
              let list = try? JSONDecoder.openFeed.decode([Bookmark].self, from: data)
        else { return [] }
        return list.sorted { $0.savedAt > $1.savedAt }
    }

    static func save(_ list: [Bookmark]) {
        guard let data = try? JSONEncoder.openFeed.encode(list) else { return }
        try? data.write(to: Paths.bookmarks, options: .atomic)
    }
}
