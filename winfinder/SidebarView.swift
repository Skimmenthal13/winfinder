import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Bindable var model: FileExplorerModel
    @State private var selection: String? = nil
    @State private var dropTargetPath: String? = nil
    @State private var tree = FolderTree()

    private let fm = FileManager.default
    private static let treeTagPrefix = "tree:"

    private var treeRoots: [FolderTree.Root] {
        [FolderTree.Root(name: homeName, icon: "house.fill", path: homePath),
         FolderTree.Root(name: "Macintosh HD", icon: "internaldrive.fill", path: "/")]
        + model.mountedVolumes
            .filter { $0.path != "/" }
            .map { FolderTree.Root(name: volumeName($0), icon: volumeIcon($0), path: $0.path) }
    }

    private var homePath: String { fm.homeDirectoryForCurrentUser.path }
    private var homeName: String { fm.homeDirectoryForCurrentUser.lastPathComponent }

    private var favoriteItems: [(name: String, icon: String, path: String)] {
        [
            ("Desktop",   "menubar.dock.rectangle", folderPath(.desktopDirectory)),
            ("Documenti", "doc.fill",                folderPath(.documentDirectory)),
            ("Download",  "arrow.down.circle.fill",  folderPath(.downloadsDirectory)),
            ("Immagini",  "photo.fill",               folderPath(.picturesDirectory)),
        ].filter { !$0.path.isEmpty }
    }

    var body: some View {
        ScrollViewReader { proxy in
            sidebarList(proxy)
        }
    }

    @ViewBuilder
    private func sidebarList(_ proxy: ScrollViewProxy) -> some View {
        let treeRows = tree.rows(for: treeRoots)
        List(selection: $selection) {

            // MARK: Preferiti
            Section("Preferiti") {
                ForEach(favoriteItems, id: \.path) { item in
                    dropRow(name: item.name, icon: item.icon, path: item.path)
                }
            }

            // MARK: Posizioni
            Section("Posizioni") {
                dropRow(name: homeName, icon: "house.fill", path: homePath)
                dropRow(name: "Macintosh HD", icon: "internaldrive.fill", path: "/")
            }

            // MARK: Dispositivi
            if !model.mountedVolumes.isEmpty {
                Section("Dispositivi") {
                    ForEach(model.mountedVolumes, id: \.path) { url in
                        dropRow(name: volumeName(url), icon: volumeIcon(url), path: url.path)
                    }
                }
            }

            // MARK: Recenti
            let recents = model.validRecentPaths
            if !recents.isEmpty {
                Section("Recenti") {
                    ForEach(recents, id: \.self) { path in
                        dropRow(
                            name: URL(fileURLWithPath: path).lastPathComponent,
                            icon: "clock",
                            path: path
                        )
                    }
                }
            }

            // MARK: Folders (tree)
            Section("Folders") {
                ForEach(treeRows) { row in
                    treeRow(row)
                }
            }
        }
        .listStyle(.sidebar)
        .onChange(of: selection) { _, tag in
            guard let tag, let path = Self.path(fromTag: tag) else { return }
            model.navigate(to: path)
        }
        .onChange(of: model.currentPath) { _, path in
            syncTree(to: path, proxy: proxy)
        }
        .onChange(of: model.items.map(\.url)) { _, _ in
            // The current folder changed on disk: refresh its subfolders.
            tree.refresh(model.currentPath)
        }
        .onAppear {
            syncTree(to: model.currentPath, proxy: proxy)
        }
        .onKeyPress(.rightArrow) { handleTreeArrow(expand: true, rows: treeRows) }
        .onKeyPress(.leftArrow) { handleTreeArrow(expand: false, rows: treeRows) }
    }

    // MARK: - Folder tree

    private static func treeTag(_ nodeID: String) -> String { treeTagPrefix + nodeID }

    private static func path(fromTag tag: String) -> String? {
        guard tag.hasPrefix(treeTagPrefix) else { return tag }
        return FolderTree.path(fromNodeID: String(tag.dropFirst(treeTagPrefix.count)))
    }

    /// Reveals the current folder in the tree. A click on a shortcut row
    /// (favorites, recents…) keeps that row selected; any other navigation
    /// selects the folder in the tree and scrolls to it.
    private func syncTree(to path: String, proxy: ScrollViewProxy) {
        guard let nodeID = tree.reveal(path, roots: treeRoots) else { return }
        let treeTag = Self.treeTag(nodeID)

        if let selection, Self.path(fromTag: selection) == path {
            // Selection already points at this folder (shortcut or tree click).
            if selection.hasPrefix(Self.treeTagPrefix) { scroll(to: selection, proxy) }
            return
        }
        selection = treeTag
        scroll(to: treeTag, proxy)
    }

    private func scroll(to tag: String, _ proxy: ScrollViewProxy) {
        // Wait for the newly expanded rows to be laid out.
        DispatchQueue.main.async {
            proxy.scrollTo(tag)
        }
    }

    /// Right arrow expands the selected tree folder (or moves to its first
    /// subfolder); left arrow collapses it (or moves to its parent).
    private func handleTreeArrow(expand: Bool, rows: [FolderTree.Row]) -> KeyPress.Result {
        guard let selection, selection.hasPrefix(Self.treeTagPrefix) else { return .ignored }
        let nodeID = String(selection.dropFirst(Self.treeTagPrefix.count))
        guard let index = rows.firstIndex(where: { $0.id == nodeID }) else { return .ignored }
        let row = rows[index]

        if expand {
            if !row.isExpanded {
                if row.hasChildren { tree.expand(row) }
            } else if index + 1 < rows.count, rows[index + 1].depth > row.depth {
                self.selection = Self.treeTag(rows[index + 1].id)
            }
        } else {
            if row.isExpanded {
                tree.collapse(row)
            } else if let parent = rows[..<index].last(where: { $0.depth < row.depth }) {
                self.selection = Self.treeTag(parent.id)
            }
        }
        return .handled
    }

    @ViewBuilder
    private func treeRow(_ row: FolderTree.Row) -> some View {
        let tag = Self.treeTag(row.id)
        droppable(
            HStack(spacing: 3) {
                Button {
                    tree.toggle(row)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(row.isExpanded ? 90 : 0))
                        .frame(width: 12, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(row.hasChildren ? 1 : 0)
                .disabled(!row.hasChildren)

                Label {
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: row.icon ?? "folder.fill")
                        .foregroundStyle(row.icon == nil ? Color.accentColor : Color.primary)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 12)
            .help(row.path)
            .tag(tag)
            .id(tag),
            key: tag,
            path: row.path
        )
    }

    // MARK: - Drop row

    @ViewBuilder
    private func dropRow(name: String, icon: String, path: String) -> some View {
        droppable(Label(name, systemImage: icon).tag(path), key: path, path: path)
    }

    /// Makes a sidebar row a drop target that moves (or with Cmd, copies) files
    /// into `path`. `key` identifies the row for the highlight.
    @ViewBuilder
    private func droppable<Content: View>(_ content: Content, key: String, path: String) -> some View {
        let isTarget = dropTargetPath == key
        content
            .listRowBackground(
                isTarget
                    ? RoundedRectangle(cornerRadius: 4)
                        .fill(Color.accentColor.opacity(0.25))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.accentColor, lineWidth: 1.5)
                        )
                    : nil
            )
            .onDrop(
                of: [UTType.winfinderFiles, UTType.fileURL],
                isTargeted: Binding(
                    get: { dropTargetPath == key },
                    set: { active in
                        dropTargetPath = active ? key : (dropTargetPath == key ? nil : dropTargetPath)
                    }
                )
            ) { providers in
                let shouldCopy = NSEvent.modifierFlags.contains(.command)
                loadDroppedURLs(from: providers) { urls in
                    guard !urls.isEmpty else { return }
                    model.moveFiles(urls, to: path, copy: shouldCopy)
                }
                dropTargetPath = nil
                return true
            }
    }

    // MARK: - Helpers

    private func folderPath(_ dir: FileManager.SearchPathDirectory) -> String {
        fm.urls(for: dir, in: .userDomainMask).first?.path ?? ""
    }

    private func volumeName(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeNameKey]).volumeName) ?? url.lastPathComponent
    }

    private func volumeIcon(_ url: URL) -> String {
        let rv = try? url.resourceValues(forKeys: [.volumeIsRemovableKey])
        return rv?.volumeIsRemovable == true ? "externaldrive.fill" : "internaldrive.fill"
    }
}
