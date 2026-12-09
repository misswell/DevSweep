import Foundation

struct ProjectArtifactGroup: Identifiable {
    let path: URL
    let children: [ProjectArtifactGroup]
    let directItems: [CacheItem]
    let selectableIDs: Set<UUID>
    let selectedCount: Int
    let size: SizeSummary

    var id: String { path.path }

    static func make(from items: [CacheItem]) -> [Self] {
        let byProject = Dictionary(grouping: items, by: \.projectRoot)
        return byProject.compactMap { root, artifacts in
            root.map { Self(path: $0, items: artifacts) }
        }.sorted {
            if $0.size.bytes != $1.size.bytes { return $0.size.bytes > $1.size.bytes }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }

    private init(path: URL, items: [CacheItem]) {
        self.path = path
        let depth = path.pathComponents.count
        var direct: [CacheItem] = []
        var folders: [String: [CacheItem]] = [:]
        var selectable = Set<UUID>()
        var selected = 0
        for item in items {
            let relative = item.path.pathComponents.dropFirst(depth)
            if relative.count > 1, let folder = relative.first {
                folders[folder, default: []].append(item)
            } else {
                direct.append(item)
            }
            if CleanupSelection.isBatchSelectable(item) {
                selectable.insert(item.id)
                if item.isSelected { selected += 1 }
            }
        }
        directItems = direct
        children = folders.keys.sorted {
            $0.localizedStandardCompare($1) == .orderedAscending
        }.compactMap { folder in
            folders[folder].map { Self(path: path.appendingPathComponent(folder), items: $0) }
        }
        selectableIDs = selectable
        selectedCount = selected
        size = SizeSummary.of(items)
    }
}
