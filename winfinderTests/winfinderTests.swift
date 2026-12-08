import Foundation
import AppKit
import Testing
@testable import Win_Finder

@Suite(.serialized)
@MainActor
struct FileExplorerTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func write(_ text: String, to url: URL) throws {
        try Data(text.utf8).write(to: url)
    }

    private func finishCompression(_ model: FileExplorerModel) async throws {
        for _ in 0..<500 {
            if !model.isCompressing { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Compression did not finish within 10 seconds")
    }

    private func unzip(_ archive: URL, member: String) throws -> String {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", archive.path, member]
        process.standardOutput = output
        try process.run()
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return String(decoding: bytes, as: UTF8.self)
    }

    @Test func reloadRemovesDeletedSelection() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("test.txt")
        try write("original", to: file)
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.selection = [file]
        try FileManager.default.removeItem(at: file)
        model.reload()
        #expect(model.selection.isEmpty)
        #expect(model.displayed.isEmpty)
    }

    @Test func sortingSurvivesReloadAndKeepsFoldersFirst() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", to: root.appendingPathComponent("small.txt"))
        try write("abcdef", to: root.appendingPathComponent("large.txt"))
        try FileManager.default.createDirectory(at: root.appendingPathComponent("folder"), withIntermediateDirectories: false)
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.sort(using: [KeyPathComparator(\FileItem.size, order: .reverse)])
        model.reload()
        #expect(model.displayed.map(\.name) == ["folder", "large.txt", "small.txt"])
        // Search results use the same ordering, regardless of arrival order.
        model.searchText = "zz"
        model.searchResults = model.items.reversed()
        #expect(model.displayed.map(\.name) == ["folder", "large.txt", "small.txt"])
        model.searchText = ""
    }

    @Test func renameCollisionPreservesBothFilesAndReportsError() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("first", to: root.appendingPathComponent("a.txt"))
        try write("second", to: root.appendingPathComponent("b.txt"))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let item = try #require(model.items.first { $0.name == "a.txt" })
        model.rename(item, to: "b.txt")
        #expect(model.operationError != nil)
        #expect(try String(contentsOf: root.appendingPathComponent("a.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: root.appendingPathComponent("b.txt"), encoding: .utf8) == "second")
    }

    @Test func newFileDoesNotOverwriteExistingContent() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("keep", to: root.appendingPathComponent("note.txt"))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.createFileNamed("note.txt")
        #expect(try String(contentsOf: root.appendingPathComponent("note.txt"), encoding: .utf8) == "keep")
        #expect(model.items.count == 2)
        #expect(model.pendingSelectURL != root.appendingPathComponent("note.txt"))
    }

    @Test func compressionPreservesNestedNamesAndReturnsImmediately() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["one", "two"] {
            let dir = root.appendingPathComponent(folder)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            try write(folder, to: dir.appendingPathComponent("same.txt"))
        }
        // A root-level namesake must not be accidentally archived.
        try write("wrong", to: root.appendingPathComponent("same.txt"))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let nested = ["one", "two"].map { folder in
            FileItem(url: root.appendingPathComponent(folder + "/same.txt"), name: "same.txt",
                     modificationDate: .now, size: 3, isDirectory: false)
        }
        model.compress(nested)
        #expect(model.isCompressing)
        try await finishCompression(model)
        #expect(model.operationError == nil)
        let zip = try #require(model.pendingSelectURL)
        #expect(try unzip(zip, member: "one/same.txt") == "one")
        #expect(try unzip(zip, member: "two/same.txt") == "two")
    }

    @Test func compressionFailureDoesNotPublishPartialArchive() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let missing = FileItem(url: root.appendingPathComponent("missing.txt"), name: "missing.txt",
                               modificationDate: .now, size: 0, isDirectory: false)
        model.compress([missing])
        try await finishCompression(model)
        #expect(model.operationError != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func compressionDoesNotReplaceExistingZIP() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("original ZIP", to: root.appendingPathComponent("note.zip"))
        try write("new content", to: root.appendingPathComponent("note.txt"))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let item = try #require(model.items.first { $0.name == "note.txt" })
        model.compress([item])
        try await finishCompression(model)
        #expect(model.operationError == nil)
        #expect(try String(contentsOf: root.appendingPathComponent("note.zip"), encoding: .utf8) == "original ZIP")
        let output = try #require(model.pendingSelectURL)
        #expect(output.lastPathComponent != "note.zip")
        #expect(try unzip(output, member: "note.txt") == "new content")
    }
    @Test(arguments: ["-options.txt", "O'Brien notes.txt", "$(echo hello).txt"])
    func compressionAcceptsLiteralFilenames(_ filename: String) async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("literal content", to: root.appendingPathComponent(filename))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let item = try #require(model.items.first)
        model.compress([item])
        try await finishCompression(model)
        #expect(model.operationError == nil)
        let output = try #require(model.pendingSelectURL)
        #expect(try unzip(output, member: filename) == "literal content")
    }

    private func finishTransfer(_ model: FileExplorerModel) async throws {
        for _ in 0..<500 {
            if !model.isTransferring { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Transfer timed out")
    }

    private func finishSearch(_ model: FileExplorerModel) async throws {
        for _ in 0..<500 {
            if !model.isSearching { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        Issue.record("Search timed out")
    }

    @Test func asyncCopyPreservesSourceAndExistingDestination() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("note.txt")
        try write("source", to: source)
        try write("existing", to: destination.appendingPathComponent("note.txt"))
        let model = FileExplorerModel(startPath: destination.path, enableIntegration: false)
        model.moveFiles([source], to: destination.path, copy: true)
        #expect(model.isTransferring)
        try await finishTransfer(model)
        #expect(model.operationError == nil)
        #expect(model.transferCompleted == 1)
        #expect(try String(contentsOf: source, encoding: .utf8) == "source")
        #expect(try String(contentsOf: destination.appendingPathComponent("note.txt"), encoding: .utf8) == "existing")
        let copied = try #require(model.selection.first)
        #expect(copied.lastPathComponent != "note.txt")
        #expect(try String(contentsOf: copied, encoding: .utf8) == "source")
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).count == 2)
    }

    @Test func asyncMoveReportsPartialFailureAndKeepsSuccessfulMove() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("note.txt")
        try write("source", to: source)
        let model = FileExplorerModel(startPath: destination.path, enableIntegration: false)
        model.moveFiles([root.appendingPathComponent("missing.txt"), source], to: destination.path, copy: false)
        try await finishTransfer(model)
        #expect(model.transferCompleted == 2)
        #expect(model.operationError?.contains("missing.txt") == true)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        #expect(try String(contentsOf: destination.appendingPathComponent("note.txt"), encoding: .utf8) == "source")
    }

    @Test func movingIntoSameDirectoryDoesNotRename() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("note.txt")
        try write("keep", to: file)
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.moveFiles([file], to: root.path, copy: false)
        try await finishTransfer(model)
        #expect(model.operationError == nil)
        #expect(model.items.map(\.name) == ["note.txt"])
    }

    @Test func copyingFolderIntoDescendantIsRejected() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let destination = root.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.moveFiles([root], to: destination.path, copy: true)
        try await finishTransfer(model)
        #expect(model.operationError != nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: destination.path).isEmpty)
    }

    @Test func searchRefreshesAfterFilesystemReload() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("child")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let first = folder.appendingPathComponent("first.txt")
        try write("one", to: first)
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.searchText = ".txt"
        try await finishSearch(model)
        #expect(model.displayed.map(\.name) == ["first.txt"])
        try FileManager.default.removeItem(at: first)
        try write("two", to: folder.appendingPathComponent("second.txt"))
        model.reload() // Same entry point used by the filesystem event callback.
        try await finishSearch(model)
        #expect(model.displayed.map(\.name) == ["second.txt"])
    }

    @Test func searchOnlyPublishesLatestQueryAndSortOrder() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        try write("a", to: root.appendingPathComponent("small.txt"))
        try write("abcde", to: root.appendingPathComponent("large.txt"))
        try write("other", to: root.appendingPathComponent("other.pdf"))
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.searchText = ".pdf"
        model.searchText = ".txt"
        model.sort(using: [KeyPathComparator(\FileItem.size, order: .reverse)])
        try await finishSearch(model)
        #expect(model.displayed.map(\.name) == ["large.txt", "small.txt"])
        model.searchText = ".pdf"
        model.searchText = ""
        try await Task.sleep(for: .milliseconds(300))
        #expect(!model.isSearching)
        #expect(model.searchResults.isEmpty)
        #expect(model.displayed.count == 3)
    }

    @Test func searchReportsTruncationOnlyWhenMoreThan500Match() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        for number in 0..<501 { try write("x", to: root.appendingPathComponent("\(number).txt")) }
        let model = FileExplorerModel(startPath: root.path, enableIntegration: false)
        model.searchText = ".txt"
        try await finishSearch(model)
        #expect(model.displayed.count == 500)
        #expect(model.searchIsTruncated)
        try FileManager.default.removeItem(at: root.appendingPathComponent("500.txt"))
        model.reload()
        try await finishSearch(model)
        #expect(model.displayed.count == 500)
        #expect(!model.searchIsTruncated)
    }

    @Test func clipboardMoveBetweenModelsUpdatesPathsForNextPaste() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let source = root.appendingPathComponent("note.txt")
        try write("original", to: source)
        let from = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let to = FileExplorerModel(startPath: destination.path, enableIntegration: false)
        let item = try #require(from.items.first { $0.name == "note.txt" })
        from.cut([item], pasteboard: board)
        to.paste(pasteboard: board)
        try await finishTransfer(to)
        #expect(to.operationError == nil)
        #expect(!FileManager.default.fileExists(atPath: source.path))
        to.paste(pasteboard: board)
        try await finishTransfer(to)
        #expect(to.operationError == nil)
        #expect(to.items.count == 2)
    }

    @Test func clipboardRetryOnlyMovesFailedItems() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let destination = root.appendingPathComponent("destination")
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        for name in ["first.txt", "second.txt"] { try write(name, to: root.appendingPathComponent(name)) }
        let from = FileExplorerModel(startPath: root.path, enableIntegration: false)
        let to = FileExplorerModel(startPath: destination.path, enableIntegration: false)
        from.cut(from.items.filter { !$0.isDirectory }, pasteboard: board)
        let second = root.appendingPathComponent("second.txt")
        try FileManager.default.removeItem(at: second)
        to.paste(pasteboard: board)
        try await finishTransfer(to)
        #expect(to.operationError != nil)
        #expect(to.items.count == 1)
        try write("restored", to: second)
        to.operationError = nil
        to.paste(pasteboard: board)
        try await finishTransfer(to)
        #expect(to.operationError == nil)
        #expect(!FileManager.default.fileExists(atPath: second.path))
        #expect(Set(to.items.map(\.name)) == ["first.txt", "second.txt"])
    }

}

@Suite
@MainActor
struct FolderTreeTests {
    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let fm = FileManager.default
        for dir in ["b/inner/deep", "a", ".hidden/sub", "Pkg.app/Contents"] {
            try fm.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: root.appendingPathComponent("file.txt"))
        return root
    }

    @Test func expandListsOnlyVisibleSubfoldersSorted() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = FolderTree()
        let roots = [FolderTree.Root(name: "R", icon: "folder", path: root.path)]

        tree.expand(tree.rows(for: roots)[0])
        let rows = tree.rows(for: roots)
        // No files, no hidden folders, no packages.
        #expect(rows.map(\.name) == ["R", "a", "b"])
        #expect(rows.map(\.depth) == [0, 1, 1])
        #expect(rows[0].isExpanded)
    }

    @Test func revealExpandsAncestorsUnderClosestRoot() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = FolderTree()
        let inner = root.appendingPathComponent("b/inner")
        let roots = [
            FolderTree.Root(name: "Disk", icon: "internaldrive", path: "/"),
            FolderTree.Root(name: "R", icon: "folder", path: root.path),
        ]

        let id = tree.reveal(inner.appendingPathComponent("deep").path, roots: roots)
        #expect(id == FolderTree.nodeID(root: root.path, path: inner.appendingPathComponent("deep").path))

        let rows = tree.rows(for: roots).filter { $0.root == root.path }
        #expect(rows.map(\.name) == ["R", "a", "b", "inner", "deep"])
        #expect(rows.last?.depth == 3)
        #expect(rows.last?.isExpanded == false)
    }

    @Test func revealShowsVisitedHiddenFolder() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = FolderTree()
        let roots = [FolderTree.Root(name: "R", icon: "folder", path: root.path)]

        tree.reveal(root.appendingPathComponent(".hidden/sub").path, roots: roots)
        let names = tree.rows(for: roots).map(\.name)
        #expect(names.contains(".hidden"))
        #expect(names.contains("sub"))
    }

    @Test func refreshPicksUpNewFolders() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = FolderTree()
        let roots = [FolderTree.Root(name: "R", icon: "folder", path: root.path)]
        tree.expand(tree.rows(for: roots)[0])

        try FileManager.default.createDirectory(at: root.appendingPathComponent("c"), withIntermediateDirectories: false)
        tree.refresh(root.path)
        #expect(tree.rows(for: roots).map(\.name) == ["R", "a", "b", "c"])
    }
}

@Suite
@MainActor
struct ColumnLayoutTests {
    private func defaults() -> UserDefaults {
        let name = "winfinder.tests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func defaultsShowNameDateAndSize() {
        let layout = ColumnLayout(defaults: defaults())
        #expect(layout.fixedColumns == [.dateModified, .size])
        #expect(layout.width(.dateModified) == 160)
    }

    @Test func widthIsClampedAndNameKeepsRoom() {
        let layout = ColumnLayout(defaults: defaults())
        layout.setWidth(.size, 10)
        #expect(layout.width(.size) == FileColumn.minWidth)
        // 600 total: date 160 + name 120 leaves at most 320 for size.
        layout.setWidth(.size, 1000, totalWidth: 600)
        #expect(layout.width(.size) == 320)
    }

    @Test func visibilityAndWidthsPersist() {
        let d = defaults()
        let layout = ColumnLayout(defaults: d)
        layout.setVisible(.type, true)
        layout.setVisible(.size, false)
        layout.setVisible(.name, false)          // Name can't be hidden
        layout.setWidth(.type, 200)

        let reloaded = ColumnLayout(defaults: d)
        #expect(reloaded.isVisible(.name))
        #expect(reloaded.fixedColumns == [.dateModified, .type])
        #expect(reloaded.width(.type) == 200)

        reloaded.reset()
        #expect(reloaded.fixedColumns == [.dateModified, .size])
        #expect(reloaded.width(.type) == 140)
    }

    @Test func kindDescribesFoldersAndFiles() {
        #expect(FileItem.kind(name: "Docs", isDirectory: true) == String(localized: "Folder"))
        #expect(!FileItem.kind(name: "a.pdf", isDirectory: false).isEmpty)
        #expect(FileItem.kind(name: "a.pdf", isDirectory: false) != FileItem.kind(name: "b.zip", isDirectory: false))
    }
}
