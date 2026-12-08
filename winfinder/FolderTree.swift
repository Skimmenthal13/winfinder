import Foundation
import Observation

// MARK: - FolderTree
//
// Lazily loaded folder hierarchy for the sidebar "Folders" section, in the spirit
// of the Windows Explorer navigation pane. The tree is rendered as a flat list of
// visible rows (with a depth for indentation), which lets the sidebar reveal and
// scroll to any folder reliably.
//
// The same folder can be reachable from several roots (e.g. the home folder is a
// root of its own and also lives under "/Users"), so every node is identified by
// the pair (root, path).

@Observable
final class FolderTree {

    struct Root: Hashable {
        let name: String
        let icon: String
        let path: String
    }

    struct Row: Identifiable, Hashable {
        let id: String          // FolderTree.nodeID(root:path:)
        let root: String
        let path: String
        let name: String
        let icon: String?       // only roots carry an icon of their own
        let depth: Int
        let isExpanded: Bool
        let hasChildren: Bool
    }

    private(set) var expanded: Set<String> = []
    /// Subfolder paths per folder path; nil entry = not loaded yet.
    private var children: [String: [String]] = [:]

    @ObservationIgnored private let fm = FileManager.default

    // MARK: Identity

    static func nodeID(root: String, path: String) -> String {
        root + "\u{0}" + path
    }

    static func path(fromNodeID id: String) -> String? {
        guard let sep = id.firstIndex(of: "\u{0}") else { return nil }
        return String(id[id.index(after: sep)...])
    }

    // MARK: Rows

    func rows(for roots: [Root]) -> [Row] {
        var out: [Row] = []
        for root in roots {
            append(root: root.path, path: root.path, name: root.name,
                   icon: root.icon, depth: 0, into: &out)
        }
        return out
    }

    private func append(root: String, path: String, name: String, icon: String?,
                        depth: Int, into out: inout [Row]) {
        let id = Self.nodeID(root: root, path: path)
        let kids = children[path]
        let isExpanded = expanded.contains(id) && kids != nil
        out.append(Row(
            id: id, root: root, path: path, name: name, icon: icon, depth: depth,
            isExpanded: isExpanded,
            hasChildren: kids.map { !$0.isEmpty } ?? true   // unknown until loaded
        ))
        guard isExpanded, let kids else { return }
        for child in kids {
            append(root: root, path: child, name: Self.displayName(child),
                   icon: nil, depth: depth + 1, into: &out)
        }
    }

    // MARK: Expand / collapse

    func toggle(_ row: Row) {
        if expanded.contains(row.id) {
            collapse(row)
        } else {
            expand(row)
        }
    }

    func expand(_ row: Row) {
        load(row.path)              // always refresh on expand
        expanded.insert(row.id)
    }

    func collapse(_ row: Row) {
        expanded.remove(row.id)
    }

    /// Re-reads a folder's subfolders if it has been loaded before.
    func refresh(_ path: String) {
        let path = Self.standardize(path)
        guard children[path] != nil else { return }
        load(path)
    }

    // MARK: Reveal

    /// Expands every ancestor of `path` under the closest root and returns the
    /// node ID of `path`, or nil if no root contains it.
    @discardableResult
    func reveal(_ path: String, roots: [Root]) -> String? {
        let target = Self.standardize(path)
        guard let root = roots
            .filter({ Self.isAncestorOrSelf($0.path, of: target) })
            .max(by: { $0.path.count < $1.path.count })
        else { return nil }

        let rootURL = URL(fileURLWithPath: root.path)
        let rootComponents = rootURL.pathComponents
        let targetComponents = URL(fileURLWithPath: target).pathComponents
        var current = root.path

        for component in targetComponents.dropFirst(rootComponents.count) {
            if children[current] == nil { load(current) }
            let next = URL(fileURLWithPath: current).appendingPathComponent(component).path
            // A hidden folder (e.g. ~/Library) is not listed; show it once visited.
            if var kids = children[current], !kids.contains(next) {
                kids.append(next)
                children[current] = Self.sorted(kids)
            }
            expanded.insert(Self.nodeID(root: root.path, path: current))
            current = next
        }
        return Self.nodeID(root: root.path, path: target)
    }

    // MARK: Loading

    private func load(_ path: String) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        let contents = (try? fm.contentsOfDirectory(
            at: URL(fileURLWithPath: path),
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )) ?? []
        let parentURL = URL(fileURLWithPath: path)
        let folders = contents.compactMap { url -> String? in
            guard let rv = try? url.resourceValues(forKeys: Set(keys)),
                  rv.isDirectory == true,
                  rv.isPackage != true,
                  rv.isSymbolicLink != true
            else { return nil }
            // Build from the parent's spelling: the returned URL may have its
            // symlinks resolved (/var → /private/var), which would not match
            // the paths the rest of the app navigates to.
            return parentURL.appendingPathComponent(url.lastPathComponent).path
        }
        // Keep hidden folders that were revealed explicitly and still exist:
        // anything visible is already in `folders`.
        let listed = Set(folders)
        let revealed = (children[path] ?? []).filter { old in
            var isDir: ObjCBool = false
            return !listed.contains(old)
                && fm.fileExists(atPath: old, isDirectory: &isDir) && isDir.boolValue
        }
        children[path] = Self.sorted(folders + revealed)
    }

    // MARK: Helpers

    static func displayName(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent.replacingOccurrences(of: ":", with: "/")
    }

    static func standardize(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    static func isAncestorOrSelf(_ ancestor: String, of path: String) -> Bool {
        if ancestor == path { return true }
        let prefix = ancestor.hasSuffix("/") ? ancestor : ancestor + "/"
        return path.hasPrefix(prefix)
    }

    private static func sorted(_ paths: [String]) -> [String] {
        paths.sorted {
            URL(fileURLWithPath: $0).lastPathComponent
                .localizedStandardCompare(URL(fileURLWithPath: $1).lastPathComponent) == .orderedAscending
        }
    }
}
