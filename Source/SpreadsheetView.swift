//
//  SpreadsheetView.swift
//  Panktira
//

import SwiftUI

/// A cell address used to track selection and highlight state across the spreadsheet.
struct CellPosition: Equatable, Hashable {
    let row: Int      // -1 means header row
    let column: Int
}

/// A uniquely identified request to reveal a cell in the spreadsheet.
struct CellNavigationRequest: Equatable {
    let id = UUID()
    let position: CellPosition
    var axes: Axis.Set = [.horizontal, .vertical]
    var bottomClearance: CGFloat = 20
}

/// Computes the minimum scroll needed to reveal a cell, preserving unrequested axes.
enum CellScrollLayout {
    static func visibleRows(in rect: CGRect, rowCount: Int, cellHeight: CGFloat) -> Range<Int> {
        guard rowCount > 0, cellHeight > 0 else { return 0..<0 }
        // Overscan avoids blank edges while the viewport advances to the next frame.
        let lower = max(0, min(rowCount, Int(floor(rect.minY / cellHeight)) - 8))
        let upper = max(lower, min(rowCount, Int(ceil(rect.maxY / cellHeight)) + 8))
        return lower..<upper
    }

    static func targetOffset(
        cellFrame: CGRect,
        visibleRect: CGRect,
        pinnedHeaderHeight: CGFloat,
        pinnedLeadingWidth: CGFloat = 0,
        bottomClearance: CGFloat = 20,
        isHeader: Bool,
        axes: Axis.Set
    ) -> CGPoint {
        var offset = visibleRect.origin
        if axes.contains(.horizontal) {
            if cellFrame.minX < visibleRect.minX + pinnedLeadingWidth
                || cellFrame.width > visibleRect.width - pinnedLeadingWidth {
                offset.x = cellFrame.minX - pinnedLeadingWidth
            } else if cellFrame.maxX > visibleRect.maxX {
                offset.x = cellFrame.maxX - visibleRect.width
            }
        }
        if axes.contains(.vertical) {
            if isHeader {
                offset.y = 0
            } else if cellFrame.minY < visibleRect.minY + pinnedHeaderHeight {
                offset.y = cellFrame.minY - pinnedHeaderHeight
            } else if cellFrame.maxY > visibleRect.maxY - bottomClearance {
                offset.y = cellFrame.maxY + bottomClearance - visibleRect.height
            }
        }
        return CGPoint(x: max(0, offset.x), y: max(0, offset.y))
    }
}

// MARK: - SpreadsheetView

/// Values the grid's cells read, captured once per render instead of being looked up
/// on the observable tab state for every visible cell.
private struct GridSnapshot {
    let selection: CellRange?
    let extraSelections: [CellRange]
    let editingCell: CellPosition?
    let highlightedCells: Set<CellPosition>
    let highlightedRows: Set<Int>
    let focusedSearchCell: CellPosition?
    let cellHeight: CGFloat
    let rowNumberWidth: CGFloat
    let bodyFontSize: CGFloat
    let captionFontSize: CGFloat

    func isCellSelected(row: Int, column: Int) -> Bool {
        if selection?.contains(row: row, column: column) == true { return true }
        return extraSelections.contains { $0.contains(row: row, column: column) }
    }

    func isRowSelected(_ row: Int) -> Bool {
        if selection?.containsRow(row) == true { return true }
        return extraSelections.contains { $0.containsRow(row) }
    }

    func isColumnSelected(_ column: Int) -> Bool {
        if selection?.containsColumn(column) == true { return true }
        return extraSelections.contains { $0.containsColumn(column) }
    }

    func isAnchor(row: Int, column: Int) -> Bool {
        selection.map { $0.anchorRow == row && $0.anchorColumn == column } ?? false
    }
}

struct SpreadsheetView: View {
    @Bindable var tabState: TabState

    /// Tracks in-progress resize for the vertical indicator line.
    @State private var resizingColumn: Int? = nil
    @State private var resizingPreviewWidth: CGFloat = 0

    @State private var viewport = SpreadsheetViewport()
    @State private var visibleRange = SpreadsheetVisibleRange()
    @State private var columnLayoutCache = SpreadsheetColumnLayoutCache()

    /// The document generation this view was built for; a replaced document must not
    /// receive the old document's scroll position when this view goes away.
    @State private var shownGeneration: Int?

    private var document: CSVDocument { tabState.document }
    private var cellHeight: CGFloat { tabState.scaledCellHeight }
    private var rowNumberWidth: CGFloat { tabState.scaledRowNumberWidth }
    private var gridHeight: CGFloat { CGFloat(document.rowCount) * cellHeight }

    private var snapshot: GridSnapshot {
        GridSnapshot(
            selection: tabState.selection,
            extraSelections: tabState.extraSelections,
            editingCell: tabState.editingCell,
            highlightedCells: tabState.highlightedCells,
            highlightedRows: tabState.highlightedRows,
            focusedSearchCell: tabState.focusedSearchCell,
            cellHeight: tabState.scaledCellHeight,
            rowNumberWidth: tabState.scaledRowNumberWidth,
            bodyFontSize: tabState.scaledBodyFontSize,
            captionFontSize: tabState.scaledCaptionFontSize
        )
    }

    /// X position of the resize indicator line (leading edge of scroll content).
    private func resizeIndicatorX(in layout: SpreadsheetColumnLayout) -> CGFloat? {
        guard let col = resizingColumn else { return nil }
        guard layout.origins.indices.contains(col) else { return nil }
        return layout.origins[col] + resizingPreviewWidth
    }

    private static func leadingOffset(of columns: Range<Int>, in layout: SpreadsheetColumnLayout) -> CGFloat {
        columns.isEmpty ? 0 : layout.origins[columns.lowerBound]
    }

    var body: some View {
        // Compares the full widths array, so it's read once per body pass and passed down.
        let layout = columnLayoutCache.layout(
            widths: tabState.columnWidths, count: document.columnCount, zoom: tabState.zoomLevel
        )
        let columnCount = layout.widths.count
        let grid = snapshot
        SpreadsheetScrollView(
            cells: VisibleRangeReader(range: visibleRange, rowCount: document.rowCount, columnCount: columnCount) { rows, columns in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(rows, id: \.self) { row in
                        dataRow(row, columns: columns, layout: layout, grid: grid)
                            .frame(height: grid.cellHeight)
                    }
                }
                .offset(x: Self.leadingOffset(of: columns, in: layout), y: CGFloat(rows.lowerBound) * grid.cellHeight)
            }
            .frame(width: layout.totalWidth + 20, height: gridHeight + 20, alignment: .topLeading),
            header: VisibleRangeReader(range: visibleRange, rowCount: document.rowCount, columnCount: columnCount) { _, columns in
                headerSection(columns: columns, layout: layout, grid: grid)
                    .offset(x: Self.leadingOffset(of: columns, in: layout))
            }
            .frame(width: layout.totalWidth + 20, height: 2 * cellHeight, alignment: .topLeading),
            gutter: VisibleRangeReader(range: visibleRange, rowCount: document.rowCount, columnCount: columnCount) { rows, _ in
                VStack(spacing: 0) {
                    ForEach(rows, id: \.self) { row in
                        rowNumber(row, grid: grid)
                    }
                }
                .offset(y: CGFloat(rows.lowerBound) * grid.cellHeight)
            }
            .frame(width: rowNumberWidth, height: gridHeight + 20, alignment: .topLeading),
            corner: VStack(spacing: 0) {
                CornerCell(width: rowNumberWidth, height: cellHeight)
                RowNumberCell(number: 0, isSelected: false, width: rowNumberWidth,
                              height: cellHeight, fontSize: grid.captionFontSize)
            },
            columns: layout,
            rowCount: document.rowCount,
            rowHeight: cellHeight,
            gutterWidth: rowNumberWidth,
            guideX: resizeIndicatorX(in: layout),
            savedOffset: tabState.viewportOffset,
            viewport: viewport,
            visibleRange: visibleRange
        )
        .onAppear {
            shownGeneration = tabState.contentGeneration
            // Seed the range from the saved offset so a freshly shown tab draws its
            // rows on the first frame instead of waiting for native layout.
            let size = NSScreen.main?.visibleFrame.size ?? CGSize(width: 1600, height: 1200)
            let rect = CGRect(origin: tabState.viewportOffset, size: size)
            visibleRange.update(
                rows: CellScrollLayout.visibleRows(in: rect, rowCount: document.rowCount, cellHeight: cellHeight),
                columns: layout.visibleColumns(in: rect)
            )
        }
        .onDisappear {
            let rect = viewport.visibleRect
            guard shownGeneration == tabState.contentGeneration, rect.width > 0, rect.height > 0 else { return }
            tabState.viewportOffset = CGPoint(x: max(0, rect.minX), y: max(0, rect.minY))
        }
        .onChange(of: tabState.navigationRequest, initial: true) { _, request in
            guard let request else { return }
            viewport.request(request)
            // A consumed request must not replay when this tab reappears.
            tabState.navigationRequest = nil
        }
    }

    // MARK: - Header Section

    /// Draws only the visible columns; the caller offsets the section to the first one.
    private func headerSection(columns: Range<Int>, layout: SpreadsheetColumnLayout, grid: GridSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                ForEach(columns, id: \.self) { colIndex in
                    ColumnLetterCell(
                        index: colIndex,
                        isSelected: grid.isColumnSelected(colIndex),
                        width: layout.widths[colIndex],
                        height: grid.cellHeight,
                        fontSize: grid.captionFontSize,
                        sortOrder: document.sortOrder(for: colIndex),
                        onCycleSort: { tabState.cycleSort(for: colIndex) }
                    )
                    .overlay(alignment: .trailing) {
                        ColumnResizeHandle(
                            height: grid.cellHeight,
                            currentWidth: layout.widths[colIndex],
                            minimumWidth: tabState.scaledMinimumColumnWidth,
                            onResizeChanged: { previewWidth in
                                resizingColumn = colIndex
                                resizingPreviewWidth = previewWidth
                            },
                            onResizeEnded: { finalWidth in
                                // Stored as a base width, with zoom divided out.
                                tabState.setWidth(finalWidth / tabState.zoomLevel, forColumn: colIndex)
                                resizingColumn = nil
                            },
                            onDoubleClick: {
                                tabState.toggleAutoFit(column: colIndex)
                            }
                        )
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tabState.selectColumn(colIndex, extending: NSEvent.modifierFlags.contains(.shift))
                    }
                }
            }

            HStack(spacing: 0) {
                ForEach(columns, id: \.self) { colIndex in
                    headerCellView(column: colIndex, width: layout.widths[colIndex], grid: grid)
                }
            }
        }
    }

    // MARK: - Data Row

    /// Draws only the visible columns; the caller offsets the row to the first one.
    private func dataRow(_ rowIndex: Int, columns: Range<Int>, layout: SpreadsheetColumnLayout, grid: GridSnapshot) -> some View {
        HStack(spacing: 0) {
            ForEach(columns, id: \.self) { colIndex in
                dataCellView(row: rowIndex, column: colIndex, width: layout.widths[colIndex], grid: grid)
            }
        }
    }

    private func rowNumber(_ rowIndex: Int, grid: GridSnapshot) -> some View {
        RowNumberCell(
            number: rowIndex + 1,
            isSelected: grid.isRowSelected(rowIndex),
            isInMatchedRow: grid.highlightedRows.contains(rowIndex),
            width: grid.rowNumberWidth,
            height: grid.cellHeight,
            fontSize: grid.captionFontSize
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .contentShape(Rectangle())
        .onTapGesture {
            tabState.selectRow(rowIndex, extending: NSEvent.modifierFlags.contains(.shift))
        }
    }

    // MARK: - Header Cell

    private func headerCellView(column: Int, width: CGFloat, grid: GridSnapshot) -> some View {
        let position = CellPosition(row: -1, column: column)
        let isHighlighted = grid.highlightedCells.contains(position)
        let isFocused = grid.focusedSearchCell == position
        let isCellEditing = grid.editingCell == position
        let isSelected = grid.isCellSelected(row: -1, column: column)
        let isAnchor = grid.isAnchor(row: -1, column: column)

        return ZStack {
            Rectangle()
                .fill(CellBackgroundResolver.color(
                    isHighlighted: isHighlighted,
                    isFocused: isFocused,
                    isInSelection: isSelected,
                    isAnchor: isAnchor
                ))
                .background(.bar)

            if isCellEditing {
                TextField("", text: $tabState.editText)
                    .textFieldStyle(.plain)
                    .font(.system(size: grid.bodyFontSize, weight: .semibold))
                    .padding(.horizontal, 4)
                    .onSubmit { tabState.commitEdit() }
                    .onExitCommand { tabState.cancelEdit() }
            } else {
                Text(document.headerValue(column: column))
                    .font(.system(size: grid.bodyFontSize, weight: .semibold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 4)
            }
        }
        .frame(width: width, height: grid.cellHeight)
        .border(isFocused ? Color.accentColor : (isAnchor ? Color.accentColor.opacity(0.6) : Color.gray.opacity(0.2)), width: isFocused ? 2 : (isAnchor ? 1.5 : 0.5))
        .overlay {
            if isFocused {
                Rectangle()
                    .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                    .foregroundStyle(Color.yellow)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            tabState.clickCell(row: -1, column: column, modifiers: NSEvent.modifierFlags)
        }
    }

    // MARK: - Data Cell

    private func dataCellView(row: Int, column: Int, width colWidth: CGFloat, grid: GridSnapshot) -> some View {
        let position = CellPosition(row: row, column: column)
        let isCellEditing = grid.editingCell == position

        let visualState = DataCellView.VisualState(
            isHighlighted: grid.highlightedCells.contains(position),
            isFocused: grid.focusedSearchCell == position,
            isInMatchedRow: grid.highlightedRows.contains(row),
            isInSelection: grid.isCellSelected(row: row, column: column),
            isAnchor: grid.isAnchor(row: row, column: column)
        )

        return ZStack {
            DataCellView(
                value: document.cellValue(row: row, column: column),
                state: visualState,
                width: colWidth,
                height: grid.cellHeight,
                fontSize: grid.bodyFontSize
            )

            if isCellEditing {
                TextField("", text: $tabState.editText)
                    .textFieldStyle(.plain)
                    .font(.system(size: grid.bodyFontSize))
                    .padding(.horizontal, 4)
                    .frame(width: colWidth, height: grid.cellHeight)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .onSubmit { tabState.commitEdit() }
                    .onExitCommand { tabState.cancelEdit() }
            }
        }
        .frame(width: colWidth, height: grid.cellHeight)
        .contentShape(Rectangle())
        .onTapGesture {
            tabState.clickCell(row: row, column: column, modifiers: NSEvent.modifierFlags)
        }
    }
}

// MARK: - VisibleRangeReader

/// Reads the visible range in its own body, so scrolling invalidates only this view
/// and not the SpreadsheetView that hosts it.
private struct VisibleRangeReader<Content: View>: View {
    let range: SpreadsheetVisibleRange
    let rowCount: Int
    let columnCount: Int
    @ViewBuilder let content: (Range<Int>, Range<Int>) -> Content

    var body: some View {
        content(range.rows.clamped(to: 0..<rowCount), range.columns.clamped(to: 0..<columnCount))
    }
}

// MARK: - DataCellView (Equatable — SwiftUI skips body when inputs unchanged)

struct DataCellView: View, Equatable {
    let value: String
    let state: VisualState
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat

    struct VisualState: Equatable {
        let isHighlighted: Bool
        let isFocused: Bool
        let isInMatchedRow: Bool
        let isInSelection: Bool
        let isAnchor: Bool
    }

    static func == (lhs: DataCellView, rhs: DataCellView) -> Bool {
        lhs.value == rhs.value && lhs.state == rhs.state && lhs.width == rhs.width && lhs.height == rhs.height && lhs.fontSize == rhs.fontSize
    }

    private var borderColor: Color {
        if state.isFocused { return Color.accentColor }
        if state.isAnchor { return Color.accentColor.opacity(0.6) }
        if state.isInSelection { return Color.accentColor.opacity(0.3) }
        return Color.gray.opacity(0.15)
    }

    private var borderWidth: CGFloat {
        if state.isFocused { return 2 }
        if state.isAnchor { return 1.5 }
        return 0.5
    }

    var body: some View {
        let bgColor = CellBackgroundResolver.color(
            isHighlighted: state.isHighlighted,
            isFocused: state.isFocused,
            isInMatchedRow: state.isInMatchedRow,
            isInSelection: state.isInSelection,
            isAnchor: state.isAnchor
        )

        Rectangle()
            .fill(bgColor)
            .frame(width: width, height: height)
            .overlay(alignment: .leading) {
                Text(value)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                    .padding(.horizontal, 4)
            }
            .border(borderColor, width: borderWidth)
            .overlay {
                if state.isFocused {
                    Rectangle()
                        .strokeBorder(style: StrokeStyle(lineWidth: 2, dash: [4, 3]))
                        .foregroundStyle(Color.yellow)
                }
            }
    }
}

// MARK: - CornerCell

struct CornerCell: View, Equatable {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        ZStack {
            Rectangle().fill(.bar)
            Rectangle().fill(.quaternary.opacity(0.3))
        }
        .frame(width: width, height: height)
        .border(Color.gray.opacity(0.2), width: 0.5)
    }
}

// MARK: - ColumnLetterCell

struct ColumnLetterCell: View, Equatable {
    let index: Int
    let isSelected: Bool
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat
    let sortOrder: ColumnSortState.Order?
    let onCycleSort: () -> Void

    static func == (lhs: ColumnLetterCell, rhs: ColumnLetterCell) -> Bool {
        lhs.index == rhs.index
            && lhs.isSelected == rhs.isSelected
            && lhs.width == rhs.width
            && lhs.height == rhs.height
            && lhs.fontSize == rhs.fontSize
            && lhs.sortOrder == rhs.sortOrder
    }

    private var sortSymbol: String {
        switch sortOrder {
        case .ascending:
            "arrow.up"
        case .descending:
            "arrow.down"
        case nil:
            "arrow.up.arrow.down"
        }
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
                .background(.bar)
            HStack(spacing: 3) {
                Text(CSVDocument.columnLetter(for: index))
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button(action: onCycleSort) {
                    Label("Sort", systemImage: sortSymbol)
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
                .foregroundStyle(sortOrder == nil ? .secondary : Color.accentColor)
                .help("Sort")
            }
            .padding(.leading, 6)
            .padding(.trailing, 10)
        }
        .frame(width: width, height: height)
        .border(Color.gray.opacity(0.2), width: 0.5)
    }
}

// MARK: - RowNumberCell

struct RowNumberCell: View, Equatable {
    let number: Int?
    let isSelected: Bool
    let isInMatchedRow: Bool
    let width: CGFloat
    let height: CGFloat
    let fontSize: CGFloat

    init(number: Int?, isSelected: Bool, isInMatchedRow: Bool = false, width: CGFloat, height: CGFloat, fontSize: CGFloat) {
        self.number = number
        self.isSelected = isSelected
        self.isInMatchedRow = isInMatchedRow
        self.width = width
        self.height = height
        self.fontSize = fontSize
    }

    var body: some View {
        let bgColor: Color = isSelected
            ? Color.accentColor.opacity(0.15)
            : (isInMatchedRow ? Color.yellow.opacity(0.06) : Color.clear)

        ZStack {
            Rectangle()
                .fill(bgColor)
                .background(.bar)
            if let number {
                Text("\(number)")
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: width, height: height)
        .border(Color.gray.opacity(0.2), width: 0.5)
    }
}

// MARK: - Column Resize Handle

struct ColumnResizeHandle: View {
    let height: CGFloat
    let currentWidth: CGFloat
    let minimumWidth: CGFloat
    let onResizeChanged: (_ previewWidth: CGFloat) -> Void
    let onResizeEnded: (_ finalWidth: CGFloat) -> Void
    var onDoubleClick: (() -> Void)? = nil

    @State private var isDragging = false
    @State private var startWidth: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(Color.clear)
            .frame(width: 6, height: height)
            .contentShape(Rectangle())
            .onHover { hovering in
                if !isDragging {
                    if hovering {
                        NSCursor.resizeLeftRight.set()
                    } else {
                        NSCursor.arrow.set()
                    }
                }
            }
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        if !isDragging {
                            isDragging = true
                            startWidth = currentWidth
                            NSCursor.resizeLeftRight.set()
                        }
                        let newWidth = max(minimumWidth, startWidth + value.translation.width)
                        onResizeChanged(newWidth)
                    }
                    .onEnded { value in
                        let finalWidth = max(minimumWidth, startWidth + value.translation.width)
                        onResizeEnded(finalWidth)
                        isDragging = false
                        NSCursor.arrow.set()
                    }
            )
            .onTapGesture(count: 2) {
                onDoubleClick?()
            }
    }
}

// MARK: - Background Color Resolver

enum CellBackgroundResolver {
    static func color(
        isHighlighted: Bool = false,
        isFocused: Bool = false,
        isInMatchedRow: Bool = false,
        isInSelection: Bool = false,
        isAnchor: Bool = false
    ) -> Color {
        if isFocused { return Color.accentColor.opacity(0.25) }
        if isHighlighted { return Color.yellow.opacity(0.25) }
        if isAnchor { return Color.accentColor.opacity(0.12) }
        if isInSelection { return Color.accentColor.opacity(0.08) }
        if isInMatchedRow { return Color.yellow.opacity(0.06) }
        return Color.clear
    }
}
