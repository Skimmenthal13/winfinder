import SwiftUI
import AppKit

// MARK: - FileColumn
//
// Columns of the file list, in the spirit of Windows Explorer's details view.
// "Name" is always shown and takes the remaining width; every other column has
// its own width, can be resized by dragging the divider on its left, and can be
// shown or hidden from the header's context menu.

enum FileColumn: String, CaseIterable, Identifiable {
    case name, dateModified, type, size, dateCreated

    var id: String { rawValue }

    var title: LocalizedStringKey {
        switch self {
        case .name:         "Name"
        case .dateModified: "Date Modified"
        case .type:         "Type"
        case .size:         "Size"
        case .dateCreated:  "Date Created"
        }
    }

    var titleString: String {
        switch self {
        case .name:         String(localized: "Name")
        case .dateModified: String(localized: "Date Modified")
        case .type:         String(localized: "Type")
        case .size:         String(localized: "Size")
        case .dateCreated:  String(localized: "Date Created")
        }
    }

    var defaultWidth: CGFloat {
        switch self {
        case .name:         0           // flexible
        case .dateModified: 160
        case .type:         140
        case .size:         90
        case .dateCreated:  160
        }
    }

    static let minWidth: CGFloat = 50
    static let minNameWidth: CGFloat = 120

    var isDefaultVisible: Bool {
        switch self {
        case .name, .dateModified, .size: true
        case .type, .dateCreated:         false
        }
    }

    var alignment: Alignment { self == .size ? .trailing : .leading }

    /// Sort key used by FileListView.
    var sortKey: String { rawValue }
}

// MARK: - ColumnLayout

/// Visible columns and their widths, shared by all windows and kept across launches.
@Observable
final class ColumnLayout {
    static let shared = ColumnLayout()

    private(set) var visible: Set<FileColumn>
    private(set) var widths: [FileColumn: CGFloat]

    @ObservationIgnored private let defaults: UserDefaults
    private static let visibleKey = "winfinder.columns.visible"
    private static let widthsKey = "winfinder.columns.widths"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let saved = defaults.stringArray(forKey: Self.visibleKey) {
            visible = Set(saved.compactMap(FileColumn.init(rawValue:))).union([.name])
        } else {
            visible = Set(FileColumn.allCases.filter(\.isDefaultVisible))
        }
        var widths: [FileColumn: CGFloat] = [:]
        let saved = defaults.dictionary(forKey: Self.widthsKey) as? [String: Double] ?? [:]
        for column in FileColumn.allCases where column != .name {
            widths[column] = saved[column.rawValue].map { CGFloat($0) } ?? column.defaultWidth
        }
        self.widths = widths
    }

    /// Fixed-width columns currently shown, in display order (Name excluded).
    var fixedColumns: [FileColumn] {
        FileColumn.allCases.filter { $0 != .name && visible.contains($0) }
    }

    func isVisible(_ column: FileColumn) -> Bool { visible.contains(column) }

    func width(_ column: FileColumn) -> CGFloat {
        widths[column] ?? column.defaultWidth
    }

    func setVisible(_ column: FileColumn, _ isVisible: Bool) {
        guard column != .name else { return }
        if isVisible { visible.insert(column) } else { visible.remove(column) }
        save()
    }

    /// Sets a width, keeping it at least `minWidth` and leaving the Name column
    /// at least `minNameWidth` out of `totalWidth` (when known).
    func setWidth(_ column: FileColumn, _ width: CGFloat, totalWidth: CGFloat? = nil) {
        guard column != .name else { return }
        var upper = CGFloat.greatestFiniteMagnitude
        if let totalWidth, totalWidth > 0 {
            let others = fixedColumns.filter { $0 != column }.reduce(0) { $0 + self.width($1) }
            upper = max(FileColumn.minWidth, totalWidth - others - FileColumn.minNameWidth)
        }
        widths[column] = min(max(width.rounded(), FileColumn.minWidth), upper)
        save()
    }

    func reset() {
        visible = Set(FileColumn.allCases.filter(\.isDefaultVisible))
        for column in FileColumn.allCases where column != .name {
            widths[column] = column.defaultWidth
        }
        save()
    }

    private func save() {
        defaults.set(visible.map(\.rawValue).sorted(), forKey: Self.visibleKey)
        defaults.set(
            Dictionary(uniqueKeysWithValues: widths.map { ($0.key.rawValue, Double($0.value)) }),
            forKey: Self.widthsKey
        )
    }
}

// MARK: - Fit to content

enum ColumnFit {
    /// Horizontal padding inside a cell (header buttons use 8 pt on each side).
    static let cellPadding: CGFloat = 16

    static func textWidth(_ text: String, font: NSFont = .systemFont(ofSize: NSFont.systemFontSize)) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: font]).width)
    }

    /// Width that fits the header title and every value in `values`.
    static func width(title: String, values: [String]) -> CGFloat {
        let header = textWidth(title, font: .systemFont(ofSize: NSFont.smallSystemFontSize, weight: .medium)) + 14
        let content = values.reduce(0) { max($0, textWidth($1)) }
        return max(header, content) + cellPadding
    }
}

// MARK: - ColumnResizeHandle

/// A header divider that resizes the column on its right when dragged.
/// Double-click sizes that column to fit its content.
struct ColumnResizeHandle: View {
    let currentWidth: () -> CGFloat
    let onResize: (CGFloat) -> Void
    let onFit: () -> Void

    @State private var startWidth: CGFloat?
    @State private var isHovering = false

    var body: some View {
        Divider()
            .frame(height: 14)
            .overlay(
                Color.clear
                    .frame(width: 9, height: 26)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        guard hovering != isHovering else { return }
                        isHovering = hovering
                        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let base = startWidth ?? currentWidth()
                                if startWidth == nil { startWidth = base }
                                // Dragging right moves the divider right: the column
                                // on its right gets narrower and Name gets wider.
                                onResize(base - value.translation.width)
                            }
                            .onEnded { _ in startWidth = nil }
                    )
                    .simultaneousGesture(TapGesture(count: 2).onEnded { onFit() })
            )
            .onDisappear {
                if isHovering { NSCursor.pop(); isHovering = false }
            }
    }
}
