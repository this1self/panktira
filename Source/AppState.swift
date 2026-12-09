//
//  AppState.swift
//  Panktira
//

import SwiftUI
import AppKit

// MARK: - CellRange

/// A rectangular cell selection defined by anchor and extent corners.
struct CellRange: Equatable {
    /// The cell where selection originated (the "active" cell for editing).
    var anchorRow: Int      // -1 = header
    var anchorColumn: Int

    /// The cell where selection was extended to.
    var extentRow: Int      // -1 = header
    var extentColumn: Int

    /// Normalized bounds (inclusive, always min...max).
    var minRow: Int { min(anchorRow, extentRow) }
    var maxRow: Int { max(anchorRow, extentRow) }
    var minColumn: Int { min(anchorColumn, extentColumn) }
    var maxColumn: Int { max(anchorColumn, extentColumn) }

    /// Whether this range covers exactly one cell.
    var isSingleCell: Bool {
        anchorRow == extentRow && anchorColumn == extentColumn
    }

    /// Whether a given cell position falls within this range.
    func contains(row: Int, column: Int) -> Bool {
        row >= minRow && row <= maxRow && column >= minColumn && column <= maxColumn
    }

    /// Whether a given row has any cells in the range.
    func containsRow(_ row: Int) -> Bool {
        row >= minRow && row <= maxRow
    }

    /// Whether a given column has any cells in the range.
    func containsColumn(_ column: Int) -> Bool {
        column >= minColumn && column <= maxColumn
    }

    /// Create a single-cell range.
    static func single(row: Int, column: Int) -> CellRange {
        CellRange(anchorRow: row, anchorColumn: column, extentRow: row, extentColumn: column)
    }

    /// A range spanning the given bounds, anchored at the top-left corner.
    static func spanning(rows: ClosedRange<Int>, columns: ClosedRange<Int>) -> CellRange {
        CellRange(anchorRow: rows.lowerBound, anchorColumn: columns.lowerBound,
                  extentRow: rows.upperBound, extentColumn: columns.upperBound)
    }

    /// This range with one cell removed, as at most four rectangles.
    func subtracting(row: Int, column: Int) -> [CellRange] {
        guard contains(row: row, column: column) else { return [self] }
        var pieces: [CellRange] = []
        if minRow < row {
            pieces.append(.spanning(rows: minRow...(row - 1), columns: minColumn...maxColumn))
        }
        if row < maxRow {
            pieces.append(.spanning(rows: (row + 1)...maxRow, columns: minColumn...maxColumn))
        }
        if minColumn < column {
            pieces.append(.spanning(rows: row...row, columns: minColumn...(column - 1)))
        }
        if column < maxColumn {
            pieces.append(.spanning(rows: row...row, columns: (column + 1)...maxColumn))
        }
        return pieces
    }

    /// The part of this range inside a document's bounds (row -1 is the header), or nil
    /// if none of it is. The anchor moves inside the bounds when it falls outside.
    func clamped(rowCount: Int, columnCount: Int) -> CellRange? {
        let lowRow = max(-1, minRow), highRow = min(maxRow, rowCount - 1)
        let lowColumn = max(0, minColumn), highColumn = min(maxColumn, columnCount - 1)
        guard lowRow <= highRow, lowColumn <= highColumn else { return nil }
        return clampingCorners(rows: lowRow...highRow, columns: lowColumn...highColumn)
    }

    /// This range with each corner moved to the nearest cell inside a document's bounds,
    /// or nil if the document has no columns.
    func pinned(rowCount: Int, columnCount: Int) -> CellRange? {
        guard columnCount > 0 else { return nil }
        return clampingCorners(rows: -1...max(-1, rowCount - 1), columns: 0...(columnCount - 1))
    }

    private func clampingCorners(rows: ClosedRange<Int>, columns: ClosedRange<Int>) -> CellRange {
        func clamp(_ value: Int, _ range: ClosedRange<Int>) -> Int { min(max(value, range.lowerBound), range.upperBound) }
        return CellRange(
            anchorRow: clamp(anchorRow, rows), anchorColumn: clamp(anchorColumn, columns),
            extentRow: clamp(extentRow, rows), extentColumn: clamp(extentColumn, columns)
        )
    }
}

extension RandomAccessCollection {
    /// The index of the first element satisfying `predicate`, by binary search. The
    /// collection must be partitioned: every failing element before every passing one.
    func partitioningIndex(where predicate: (Element) -> Bool) -> Index {
        var low = startIndex
        var count = self.count
        while count > 0 {
            let half = count / 2
            let middle = index(low, offsetBy: half)
            if predicate(self[middle]) {
                count = half
            } else {
                low = index(after: middle)
                count -= half + 1
            }
        }
        return low
    }
}

extension NSPasteboard.PasteboardType {
    /// Exact cell values for copies within Panktira, so they paste back unchanged
    /// rather than being re-split as CSV/TSV text.
    static let panktiraCells = NSPasteboard.PasteboardType("earth.pgr.panktira.cells")
}

// MARK: - TabState

/// Holds all state that is unique to a single tab: its document, selection,
/// editing state, find/replace, zoom, column widths, and scroll position.
@Observable
final class TabState: Identifiable {
    let id = UUID()

    // MARK: - Document

    private(set) var document = CSVDocument()

    /// Increases when the document is replaced, so the grid is rebuilt for it.
    private(set) var contentGeneration = 0

    /// Whether the tab holds an untitled, unmodified document that a newly opened
    /// file can replace.
    var isPristine: Bool {
        document.fileURL == nil && !document.isModified && !isEditing
    }

    /// Replaces the document's contents and resets everything that described the old one.
    func replaceDocument(with table: ParsedCSV, from url: URL?) {
        cancelEdit()
        document.load(table, from: url)
        resetColumnWidths()
        selectFirstCell()
        viewportOffset = .zero
        navigationRequest = nil
        clearSearchResults()
        refreshSearchIfNeeded()
        contentGeneration += 1
    }

    // MARK: - Zoom

    var zoomLevel: CGFloat = 1.0

    /// Each tab owns its viewport independently of the active spreadsheet view.
    var viewportOffset: CGPoint = .zero

    private static let zoomStep: CGFloat = 0.1
    private static let minZoom: CGFloat = 0.5
    private static let maxZoom: CGFloat = 2.0

    var zoomPercentageText: String {
        "\(Int(round(zoomLevel * 100)))%"
    }

    var canZoomIn: Bool { zoomLevel < Self.maxZoom - 0.001 }
    var canZoomOut: Bool { zoomLevel > Self.minZoom + 0.001 }

    func zoomIn() {
        zoomLevel = min(Self.maxZoom, ((zoomLevel + Self.zoomStep) * 10).rounded() / 10)
    }

    func zoomOut() {
        zoomLevel = max(Self.minZoom, ((zoomLevel - Self.zoomStep) * 10).rounded() / 10)
    }

    func resetZoom() {
        zoomLevel = 1.0
    }

    // MARK: - Scaled Dimensions

    static let baseCellHeight: CGFloat = 30
    static let baseRowNumberWidth: CGFloat = 50
    static let baseBodyFontSize: CGFloat = 12
    static let baseCaptionFontSize: CGFloat = 10

    var scaledCellHeight: CGFloat { Self.baseCellHeight * zoomLevel }
    var scaledRowNumberWidth: CGFloat { Self.baseRowNumberWidth * zoomLevel }
    var scaledBodyFontSize: CGFloat { Self.baseBodyFontSize * zoomLevel }
    var scaledCaptionFontSize: CGFloat { Self.baseCaptionFontSize * zoomLevel }
    var scaledMinimumColumnWidth: CGFloat { Self.minimumColumnWidth * zoomLevel }
    var scaledDefaultColumnWidth: CGFloat { Self.defaultColumnWidth * zoomLevel }

    // MARK: - Column Widths

    static let defaultColumnWidth: CGFloat = 120
    static let minimumColumnWidth: CGFloat = 40

    /// Base (unzoomed) widths keyed by the document's stable column IDs, so widths
    /// follow their columns through inserts, deletes, moves, and undo. Columns
    /// without an entry use the default width.
    private var columnWidthsByID: [Int: CGFloat] = [:]

    /// Base widths in current column order.
    var columnWidths: [CGFloat] {
        document.columnIDs.map { columnWidthsByID[$0] ?? Self.defaultColumnWidth }
    }

    /// Sets a column's base width from a manual resize.
    func setWidth(_ width: CGFloat, forColumn column: Int) {
        guard let id = columnID(at: column) else { return }
        columnWidthsByID[id] = max(Self.minimumColumnWidth, width)
        autoFittedColumnIDs.remove(id)
    }

    /// Reset all column widths to default for the current document.
    func resetColumnWidths() {
        columnWidthsByID = [:]
        widthsBeforeAutoFit = nil
        autoFittedColumnIDs = []
    }

    private func columnID(at column: Int) -> Int? {
        document.columnIDs.indices.contains(column) ? document.columnIDs[column] : nil
    }

    // MARK: - Auto-Fit

    /// Column widths captured before "Auto-Fit All Columns" was turned on; nil when the toggle is off.
    private var widthsBeforeAutoFit: [Int: CGFloat]?

    /// Columns fitted by double-clicking their resize handle; a second double-click resets them.
    private var autoFittedColumnIDs: Set<Int> = []

    var isAutoFitAllActive: Bool { widthsBeforeAutoFit != nil }

    /// Toggle between content-fitted widths for every column and the widths that were there before.
    func toggleAutoFitAllColumns() {
        if let saved = widthsBeforeAutoFit {
            columnWidthsByID = saved
            widthsBeforeAutoFit = nil
        } else {
            widthsBeforeAutoFit = columnWidthsByID
            for (column, id) in document.columnIDs.enumerated() {
                columnWidthsByID[id] = Self.autoFitWidth(for: column, in: document)
            }
        }
        autoFittedColumnIDs = []
    }

    /// Fits one column to its content, or returns it to the default width if it was fitted.
    func toggleAutoFit(column: Int) {
        guard let id = columnID(at: column) else { return }
        if autoFittedColumnIDs.remove(id) != nil {
            columnWidthsByID[id] = nil
        } else {
            columnWidthsByID[id] = Self.autoFitWidth(for: column, in: document)
            autoFittedColumnIDs.insert(id)
        }
    }

    /// Most candidates a column measurement will lay out; see `autoFitWidth`.
    static let autoFitMeasurementLimit = 500

    /// Compute the optimal base width (unscaled) for a column by measuring its content.
    ///
    /// Laying out text is the expensive part, so only plausible candidates are measured:
    /// distinct values whose UTF-8 length is at least a fifth of the longest value's.
    /// The narrowest glyphs are more than a fifth as wide per byte as the widest, so a
    /// shorter value can't render wider than the longest one.
    static func autoFitWidth(for colIndex: Int, in document: CSVDocument) -> CGFloat {
        let padding: CGFloat = 16 // horizontal padding inside cells
        let headerFont = NSFont.systemFont(ofSize: baseBodyFontSize, weight: .semibold)
        let bodyFont = NSFont.systemFont(ofSize: baseBodyFontSize)
        let attrs = [NSAttributedString.Key.font: bodyFont]
        let headerAttrs = [NSAttributedString.Key.font: headerFont]

        let headerText = document.headerValue(column: colIndex) as NSString
        var maxWidth = headerText.size(withAttributes: headerAttrs).width

        var longest = 0
        for row in document.rows where colIndex < row.count {
            longest = max(longest, row[colIndex].utf8.count)
        }
        if longest > 0 {
            var candidates = Set<String>()
            for row in document.rows where colIndex < row.count && row[colIndex].utf8.count * 5 >= longest {
                candidates.insert(row[colIndex])
            }
            let measured = candidates.count > autoFitMeasurementLimit
                ? Array(candidates.sorted { $0.utf8.count > $1.utf8.count }.prefix(autoFitMeasurementLimit))
                : Array(candidates)
            for value in measured {
                maxWidth = max(maxWidth, (value as NSString).size(withAttributes: attrs).width)
            }
        }

        return max(minimumColumnWidth, ceil(maxWidth + padding))
    }

    // MARK: - Selection

    /// The active selection range, or nil if nothing is selected. Its anchor is the
    /// active cell for editing and navigation.
    var selection: CellRange? = nil

    /// Further disjoint ranges added with Cmd+click. Stored as ranges, so adding a
    /// large selection never expands it into individual cells.
    var extraSelections: [CellRange] = []

    /// Every selected range, extras first and the active range last.
    var allSelectedRanges: [CellRange] {
        extraSelections + (selection.map { [$0] } ?? [])
    }

    /// Whether a cell is selected (in the range or in extra selections).
    func isCellSelected(row: Int, column: Int) -> Bool {
        if selection?.contains(row: row, column: column) == true { return true }
        return extraSelections.contains { $0.contains(row: row, column: column) }
    }

    /// Whether a row has any selected cells.
    func isRowSelected(_ row: Int) -> Bool {
        if selection?.containsRow(row) == true { return true }
        return extraSelections.contains { $0.containsRow(row) }
    }

    /// Whether a column has any selected cells.
    func isColumnSelected(_ column: Int) -> Bool {
        if selection?.containsColumn(column) == true { return true }
        return extraSelections.contains { $0.containsColumn(column) }
    }

    /// The anchor row of the current selection.
    var selectedRow: Int? { selection?.anchorRow }

    /// The anchor column of the current selection.
    var selectedColumn: Int? { selection?.anchorColumn }

    /// Selects A1 when the document contains at least one data cell.
    func selectFirstCell() {
        commitEditIfNeeded()
        if document.rowCount > 0, document.columnCount > 0 {
            selection = .single(row: 0, column: 0)
        } else {
            selection = nil
        }
        extraSelections.removeAll()
    }

    /// Select a single cell, clearing any range and extra selections.
    func selectCell(row: Int, column: Int) {
        commitEditIfNeeded()
        selection = .single(row: row, column: column)
        extraSelections.removeAll()
    }

    /// Replaces the selection with a range, committing any edit first.
    func select(_ range: CellRange) {
        commitEditIfNeeded()
        selection = range
        extraSelections.removeAll()
    }

    /// Toggle a cell in or out of the selection (Cmd+click). Adding keeps the current
    /// ranges and makes the cell active; removing splits whichever ranges hold it.
    func toggleCellSelection(row: Int, column: Int) {
        commitEditIfNeeded()
        if isCellSelected(row: row, column: column) {
            var remaining = allSelectedRanges.flatMap { $0.subtracting(row: row, column: column) }
            selection = remaining.popLast()
            extraSelections = remaining
        } else {
            if let selection {
                extraSelections.append(selection)
            }
            selection = .single(row: row, column: column)
        }
    }

    /// Extend the current selection range to include the given cell.
    func extendSelection(toRow row: Int, toColumn column: Int) {
        commitEditIfNeeded()
        extraSelections.removeAll()
        if var sel = selection {
            sel.extentRow = row
            sel.extentColumn = column
            selection = sel
        } else {
            selection = .single(row: row, column: column)
        }
    }

    /// Select all data cells.
    func selectAll() {
        guard document.rowCount > 0, document.columnCount > 0 else { return }
        select(.spanning(rows: 0...(document.rowCount - 1), columns: 0...(document.columnCount - 1)))
    }

    /// Clicking a column letter selects the column; Shift extends the selection to it.
    func selectColumn(_ column: Int, extending: Bool) {
        let lastRow = document.rowCount - 1
        if extending, let sel = selection {
            select(CellRange(anchorRow: sel.anchorRow, anchorColumn: sel.anchorColumn,
                             extentRow: lastRow, extentColumn: column))
        } else {
            select(CellRange(anchorRow: -1, anchorColumn: column, extentRow: lastRow, extentColumn: column))
        }
    }

    /// Clicking a row number selects the row; Shift extends the selection to it.
    func selectRow(_ row: Int, extending: Bool) {
        let lastColumn = document.columnCount - 1
        if extending, let sel = selection {
            select(CellRange(anchorRow: sel.anchorRow, anchorColumn: 0, extentRow: row, extentColumn: lastColumn))
        } else {
            select(CellRange(anchorRow: row, anchorColumn: 0, extentRow: row, extentColumn: lastColumn))
        }
    }

    /// Handles a click on a cell (row -1 is the header). A second click on the lone
    /// selected cell starts editing it.
    func clickCell(row: Int, column: Int, modifiers: NSEvent.ModifierFlags) {
        if modifiers.contains(.command) {
            toggleCellSelection(row: row, column: column)
        } else if modifiers.contains(.shift), selection != nil {
            extendSelection(toRow: row, toColumn: column)
        } else {
            let wasSoleSelection = selection == .single(row: row, column: column) && extraSelections.isEmpty
            let wasEditing = isEditing
            selectCell(row: row, column: column)
            if wasSoleSelection && !wasEditing {
                beginEditing()
            }
        }
    }

    /// Clamps the selection to the document after rows or columns disappear (e.g. undo).
    func validateSelection() {
        let rows = document.rowCount
        let columns = document.columnCount
        extraSelections = extraSelections.compactMap { $0.clamped(rowCount: rows, columnCount: columns) }
        // The active selection moves to the nearest cell rather than disappearing.
        selection = selection.flatMap {
            $0.clamped(rowCount: rows, columnCount: columns) ?? $0.pinned(rowCount: rows, columnCount: columns)
        }
        if selection == nil, !extraSelections.isEmpty {
            selection = extraSelections.removeLast()
        }
    }

    /// Selects a cell by address, with row 0 identifying the header.
    func selectCell(atAddress address: String) -> CellPosition? {
        let normalized = address.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let letters = normalized.prefix { $0.isASCII && $0.isLetter }
        let digits = normalized.dropFirst(letters.count)

        guard !letters.isEmpty,
              !digits.isEmpty,
              digits.allSatisfy({ $0.isASCII && $0.isNumber }),
              let rowNumber = Int(digits),
              rowNumber >= 0 else { return nil }

        var columnNumber = 0
        for scalar in letters.unicodeScalars {
            let value = Int(scalar.value) - Int(UnicodeScalar("A").value) + 1
            let (multiplied, multiplicationOverflow) = columnNumber.multipliedReportingOverflow(by: 26)
            let (next, additionOverflow) = multiplied.addingReportingOverflow(value)
            guard !multiplicationOverflow, !additionOverflow else { return nil }
            columnNumber = next
        }

        let position = CellPosition(row: rowNumber - 1, column: columnNumber - 1)
        guard position.row < document.rowCount,
              position.column < document.columnCount else { return nil }

        selectCell(row: position.row, column: position.column)
        return position
    }

    /// Display label for the currently selected cell, e.g. "A1", "B0", or "A0:C3".
    var selectedCellAddress: String? {
        guard let sel = selection else { return nil }
        let anchorLetter = CSVDocument.columnLetter(for: sel.anchorColumn)
        let anchorAddr = "\(anchorLetter)\(sel.anchorRow + 1)"

        if sel.isSingleCell { return anchorAddr }

        let extentLetter = CSVDocument.columnLetter(for: sel.extentColumn)
        let extentAddr = "\(extentLetter)\(sel.extentRow + 1)"
        return "\(anchorAddr):\(extentAddr)"
    }

    /// The current text value of the anchor cell (read-only).
    var selectedCellValue: String {
        guard let sel = selection else { return "" }
        return document.value(row: sel.anchorRow, column: sel.anchorColumn)
    }

    // MARK: - Clipboard

    /// The selected values as a grid. Disjoint ranges combine when they share the same
    /// columns (stacked by row) or the same rows (joined by column), as in other
    /// spreadsheets; any other combination can't be represented and returns nil.
    func selectedGrid() -> [[String]]? {
        let ranges = allSelectedRanges.compactMap {
            $0.clamped(rowCount: document.rowCount, columnCount: document.columnCount)
        }
        guard let first = ranges.first else { return nil }

        func values(_ range: CellRange) -> [[String]] {
            (range.minRow...range.maxRow).map { row in
                (range.minColumn...range.maxColumn).map { document.value(row: row, column: $0) }
            }
        }

        if ranges.count == 1 { return values(first) }

        if ranges.allSatisfy({ $0.minColumn == first.minColumn && $0.maxColumn == first.maxColumn }) {
            let ordered = ranges.sorted { $0.minRow < $1.minRow }
            guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.maxRow < $1.minRow }) else { return nil }
            return ordered.flatMap(values)
        }
        if ranges.allSatisfy({ $0.minRow == first.minRow && $0.maxRow == first.maxRow }) {
            let ordered = ranges.sorted { $0.minColumn < $1.minColumn }
            guard zip(ordered, ordered.dropFirst()).allSatisfy({ $0.maxColumn < $1.minColumn }) else { return nil }
            let parts = ordered.map(values)
            return (0..<parts[0].count).map { row in parts.flatMap { $0[row] } }
        }
        return nil
    }

    /// Copies the selection to the system pasteboard. Other apps get the plain value of a
    /// single cell, or tab/newline-separated values for a range; Panktira also writes the
    /// exact values so they paste back unchanged. Returns false if nothing was copied.
    @discardableResult
    func copySelection() -> Bool {
        guard let grid = selectedGrid() else {
            if selection != nil { Self.presentMultipleSelectionAlert() }
            return false
        }

        let text: String
        if grid.count == 1, grid[0].count == 1 {
            text = grid[0][0]
        } else {
            text = grid
                .map { $0.map { CSVDocument.escapeField($0, delimiter: "\t") }.joined(separator: "\t") }
                .joined(separator: "\n")
        }

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        if let data = try? JSONEncoder().encode(grid) {
            pasteboard.setData(data, forType: .panktiraCells)
        }
        return true
    }

    /// Copies the selection, then empties the copied cells as one undoable change.
    func cutSelection() {
        commitEditIfNeeded()
        guard copySelection() else { return }
        document.clearCells(in: allSelectedRanges)
    }

    /// Pastes from the system pasteboard into the grid, starting at the selection's anchor
    /// cell and growing rows/columns as needed. Panktira's own copies paste their exact
    /// values; other text is split as tab- or comma-separated values.
    func pasteFromPasteboard() {
        commitEditIfNeeded()
        guard let sel = selection else { return }
        let pasteboard = NSPasteboard.general

        let values: [[String]]
        if let data = pasteboard.data(forType: .panktiraCells),
           let grid = try? JSONDecoder().decode([[String]].self, from: data) {
            values = grid
        } else if let text = pasteboard.string(forType: .string), !text.isEmpty {
            values = CSVDocument.parseCSV(text, delimiter: CSVDocument.clipboardDelimiter(for: text))
        } else {
            return
        }
        guard !values.isEmpty else { return }

        document.pasteGrid(startRow: sel.anchorRow, startColumn: sel.anchorColumn, values: values)

        let endRow = sel.anchorRow + values.count - 1
        let endColumn = sel.anchorColumn + max(1, values.map(\.count).max() ?? 1) - 1
        selection = CellRange(anchorRow: sel.anchorRow, anchorColumn: sel.anchorColumn, extentRow: endRow, extentColumn: endColumn)
        extraSelections.removeAll()
    }

    private static func presentMultipleSelectionAlert() {
        let alert = NSAlert()
        alert.messageText = "This command can’t be used on multiple selections."
        alert.informativeText = "Select ranges that share the same rows or the same columns, or a single range, and try again."
        alert.runModal()
    }

    // MARK: - Editing

    /// The cell being edited. Fixed when editing begins, so the edit is written to the
    /// cell it started in even if the selection or grid changes before it's committed.
    private(set) var editingCell: CellPosition?
    var editText: String = ""

    var isEditing: Bool { editingCell != nil }

    func beginEditing() {
        guard let sel = selection else { return }
        editText = selectedCellValue
        editingCell = CellPosition(row: sel.anchorRow, column: sel.anchorColumn)
    }

    func commitEdit() {
        guard let cell = editingCell else { return }
        editingCell = nil
        if cell.row == -1 {
            document.updateHeader(column: cell.column, value: editText)
        } else {
            document.updateCell(row: cell.row, column: cell.column, value: editText)
        }
    }

    func cancelEdit() {
        editingCell = nil
        editText = ""
    }

    /// Flush any in-flight cell edit into the document model.
    /// Safe to call even when not editing (no-op).
    func commitEditIfNeeded() {
        guard isEditing else { return }
        commitEdit()
    }

    // MARK: - Undo / Redo

    /// Undo while editing discards the unfinished edit instead of an earlier change.
    func undo() {
        if isEditing {
            cancelEdit()
            return
        }
        document.undo()
        validateSelection()
    }

    func redo() {
        cancelEdit()
        document.redo()
        validateSelection()
    }

    var canUndo: Bool { isEditing || document.canUndo }
    var canRedo: Bool { document.canRedo }

    // MARK: - Sorting

    func cycleSort(for column: Int) {
        commitEditIfNeeded()
        document.cycleSort(for: column)
    }

    // MARK: - Arrow Key Navigation

    var navigationRequest: CellNavigationRequest?

    enum SelectionEdge {
        case firstColumn, lastColumn, firstRow, lastRow
    }

    func jumpSelection(to edge: SelectionEdge, extending: Bool = false) {
        guard !isEditing, let selection, document.columnCount > 0 else { return }
        var row = extending ? selection.extentRow : selection.anchorRow
        var column = extending ? selection.extentColumn : selection.anchorColumn

        switch edge {
        case .firstColumn:
            column = 0
        case .lastColumn:
            column = document.columnCount - 1
        case .firstRow:
            row = -1
        case .lastRow:
            guard document.rowCount > 0 else { return }
            row = document.rowCount - 1
        }

        if extending {
            extendSelection(toRow: row, toColumn: column)
        } else {
            selectCell(row: row, column: column)
        }
        navigationRequest = CellNavigationRequest(position: CellPosition(row: row, column: column))
    }

    /// Reveals the active cell (or the extent when extending) on both axes, so a cell
    /// that was scrolled off-screen sideways comes back into view after an arrow key.
    func revealSelection(extending: Bool = false) {
        guard let selection else { return }
        let row = extending ? selection.extentRow : selection.anchorRow
        let column = extending ? selection.extentColumn : selection.anchorColumn
        // The header is pinned, so only its horizontal position can need scrolling.
        navigationRequest = CellNavigationRequest(
            position: CellPosition(row: row, column: column),
            axes: row == -1 ? .horizontal : [.horizontal, .vertical]
        )
    }

    func moveSelectionUp() {
        guard let sel = selection else { return }
        extraSelections.removeAll()
        let row = sel.anchorRow
        if row == -1 { return }
        let col = sel.anchorColumn
        let newRow = row == 0 ? -1 : row - 1
        selection = .single(row: newRow, column: col)
    }

    func moveSelectionDown() {
        extraSelections.removeAll()
        guard let sel = selection else {
            selection = .single(row: 0, column: 0)
            return
        }
        let row = sel.anchorRow
        let col = sel.anchorColumn
        if row == -1 {
            selection = .single(row: 0, column: col)
        } else if row < document.rowCount - 1 {
            selection = .single(row: row + 1, column: col)
        }
    }

    func moveSelectionLeft() {
        guard let sel = selection else { return }
        extraSelections.removeAll()
        if sel.anchorColumn > 0 {
            selection = .single(row: sel.anchorRow, column: sel.anchorColumn - 1)
        }
    }

    func moveSelectionRight() {
        guard let sel = selection else { return }
        extraSelections.removeAll()
        if sel.anchorColumn < document.columnCount - 1 {
            selection = .single(row: sel.anchorRow, column: sel.anchorColumn + 1)
        }
    }

    // MARK: - Shift+Arrow Extend Selection

    func extendSelectionUp() {
        guard var sel = selection else { return }
        if sel.extentRow == -1 { return }
        sel.extentRow = sel.extentRow == 0 ? -1 : sel.extentRow - 1
        selection = sel
    }

    func extendSelectionDown() {
        guard var sel = selection else { return }
        if sel.extentRow == -1 {
            sel.extentRow = 0
        } else if sel.extentRow < document.rowCount - 1 {
            sel.extentRow += 1
        }
        selection = sel
    }

    func extendSelectionLeft() {
        guard var sel = selection else { return }
        if sel.extentColumn > 0 {
            sel.extentColumn -= 1
        }
        selection = sel
    }

    func extendSelectionRight() {
        guard var sel = selection else { return }
        if sel.extentColumn < document.columnCount - 1 {
            sel.extentColumn += 1
        }
        selection = sel
    }

    // MARK: - Find & Replace

    var showFindPanel = false
    var searchText = ""
    var replaceText = ""
    var searchOptions = SearchOptions()
    private(set) var searchResults: [CSVDocument.CellAddress] = []
    var currentSearchIndex = 0

    /// Stored rather than computed: the grid reads these for every visible cell on
    /// every render, so they are rebuilt only when the results change.
    private(set) var highlightedCells: Set<CellPosition> = []
    private(set) var highlightedRows: Set<Int> = []

    /// The document revision the current results describe.
    @ObservationIgnored private var searchedRevision: Int?

    var focusedSearchCell: CellPosition? {
        guard !searchResults.isEmpty,
              currentSearchIndex >= 0,
              currentSearchIndex < searchResults.count else { return nil }
        let addr = searchResults[currentSearchIndex]
        return CellPosition(row: addr.row, column: addr.column)
    }

    private var searchMatcher: SearchMatcher? {
        SearchMatcher(query: searchText, options: searchOptions)
    }

    private func setSearchResults(_ results: [CSVDocument.CellAddress]) {
        searchResults = results
        highlightedCells = Set(results.map { CellPosition(row: $0.row, column: $0.column) })
        highlightedRows = Set(results.map(\.row))
        if currentSearchIndex >= results.count {
            currentSearchIndex = 0
        }
    }

    private func clearSearchResults() {
        setSearchResults([])
        currentSearchIndex = 0
        searchedRevision = nil
    }

    func showFind() {
        showFindPanel = true
    }

    func dismissFind() {
        showFindPanel = false
        searchText = ""
        replaceText = ""
        clearSearchResults()
    }

    func toggleFind() {
        if showFindPanel {
            dismissFind()
        } else {
            showFindPanel = true
        }
    }

    /// Re-runs the search. Only scrolls when the focused match moves, so re-running the
    /// same search doesn't pull the viewport back after the user has scrolled away.
    func performSearch() {
        let previousCell = focusedSearchCell
        setSearchResults(searchMatcher.map { document.findCells(using: $0) } ?? [])
        searchedRevision = document.revision
        if let cell = focusedSearchCell, cell != previousCell {
            navigationRequest = CellNavigationRequest(position: cell)
        }
    }

    /// Brings results up to date after the document changes. A single-cell edit updates
    /// just that cell's entry; anything else re-runs the search. Never scrolls.
    func refreshSearchIfNeeded() {
        guard showFindPanel, let matcher = searchMatcher else {
            if !searchResults.isEmpty { clearSearchResults() }
            return
        }
        let revision = document.revision
        guard searchedRevision != revision else { return }
        defer { searchedRevision = revision }

        if let searched = searchedRevision, revision == searched + 1, let cell = document.lastChangedCell {
            var results = searchResults
            let index = results.partitioningIndex { ($0.row, $0.column) >= (cell.row, cell.column) }
            let isListed = index < results.count && results[index] == cell
            let matches = matcher.matches(document.value(row: cell.row, column: cell.column))
            guard isListed != matches else { return }
            if matches {
                results.insert(cell, at: index)
                if index <= currentSearchIndex, results.count > 1 { currentSearchIndex += 1 }
            } else {
                results.remove(at: index)
                if index < currentSearchIndex { currentSearchIndex -= 1 }
            }
            setSearchResults(results)
        } else {
            setSearchResults(document.findCells(using: matcher))
        }
    }

    func findNext() {
        guard !searchResults.isEmpty else { return }
        if currentSearchIndex + 1 < searchResults.count {
            currentSearchIndex += 1
        } else if searchOptions.wrapAround {
            currentSearchIndex = 0
        }
        selectFocusedCell()
    }

    func findPrevious() {
        guard !searchResults.isEmpty else { return }
        if currentSearchIndex - 1 >= 0 {
            currentSearchIndex -= 1
        } else if searchOptions.wrapAround {
            currentSearchIndex = searchResults.count - 1
        }
        selectFocusedCell()
    }

    private func selectFocusedCell() {
        guard let cell = focusedSearchCell else { return }
        selectCell(row: cell.row, column: cell.column)
        navigationRequest = CellNavigationRequest(position: cell)
    }

    // MARK: - Replace Actions

    func replaceCurrent() {
        commitEditIfNeeded()
        guard let matcher = searchMatcher,
              currentSearchIndex >= 0,
              currentSearchIndex < searchResults.count else { return }

        let replacedIndex = currentSearchIndex
        let address = searchResults[replacedIndex]
        guard document.replaceCell(at: address, using: matcher, replacement: replaceText) else { return }
        setSearchResults(document.findCells(using: matcher))
        searchedRevision = document.revision
        guard !searchResults.isEmpty else {
            currentSearchIndex = 0
            return
        }
        // The replaced match usually drops out, leaving the next match at the same
        // index. If the replacement still matches, step past it instead.
        var nextIndex = min(replacedIndex, searchResults.count)
        if nextIndex < searchResults.count, searchResults[nextIndex] == address {
            nextIndex += 1
        }
        if nextIndex >= searchResults.count {
            nextIndex = searchOptions.wrapAround ? 0 : searchResults.count - 1
        }
        currentSearchIndex = nextIndex
        selectFocusedCell()
    }

    func replaceAll() {
        commitEditIfNeeded()
        guard let matcher = searchMatcher else { return }
        if document.replaceAll(using: matcher, replacement: replaceText) > 0 {
            performSearch()
        }
    }

    // MARK: - Row Operations

    func insertRowAbove() {
        commitEditIfNeeded()
        let index = max(0, selectedRow ?? 0)
        document.insertRowAbove(index)
    }

    func insertRowBelow() {
        commitEditIfNeeded()
        let index = selectedRow ?? (document.rowCount - 1)
        document.insertRowBelow(max(-1, index))
    }

    /// Deletes every row touched by the selection, including disjoint ranges. Selecting
    /// the header deletes it, and the next remaining record becomes the header.
    func deleteSelectedRows() {
        commitEditIfNeeded()
        let ranges = allSelectedRanges
        guard let sel = selection else { return }
        var indexes = IndexSet()
        for range in ranges where range.maxRow >= 0 {
            indexes.insert(integersIn: max(0, range.minRow)...range.maxRow)
        }
        let includesHeader = ranges.contains { $0.minRow == -1 }
        document.deleteRows(indexes, includingHeader: includesHeader)

        let column = min(sel.anchorColumn, document.columnCount - 1)
        if includesHeader {
            selection = .single(row: -1, column: column)
        } else {
            selection = .single(row: min(indexes.first ?? 0, document.rowCount - 1), column: column)
        }
        extraSelections.removeAll()
    }

    // MARK: - Column Operations

    func insertColumnBefore() {
        commitEditIfNeeded()
        document.insertColumnBefore(selectedColumn ?? 0)
    }

    func insertColumnAfter() {
        commitEditIfNeeded()
        document.insertColumnAfter(selectedColumn ?? (document.columnCount - 1))
    }

    /// Deletes every column touched by the selection, including disjoint ranges.
    func deleteSelectedColumns() {
        commitEditIfNeeded()
        guard let sel = selection else { return }
        var indexes = IndexSet()
        for range in allSelectedRanges {
            indexes.insert(integersIn: range.minColumn...range.maxColumn)
        }
        document.deleteColumns(indexes)
        let newColumn = min(indexes.first ?? 0, document.columnCount - 1)
        selection = .single(row: min(sel.anchorRow, document.rowCount - 1), column: newColumn)
        extraSelections.removeAll()
    }

    // MARK: - Move Operations

    func moveRowUp() {
        commitEditIfNeeded()
        guard let sel = selection, sel.anchorRow >= 0 else { return }
        let row = sel.anchorRow
        document.moveRowUp(row)
        if row > 0 { selectCell(row: row - 1, column: sel.anchorColumn) }
    }

    func moveRowDown() {
        commitEditIfNeeded()
        guard let sel = selection, sel.anchorRow >= 0 else { return }
        let row = sel.anchorRow
        document.moveRowDown(row)
        if row < document.rowCount - 1 { selectCell(row: row + 1, column: sel.anchorColumn) }
    }

    func moveColumnLeft() {
        commitEditIfNeeded()
        guard let sel = selection else { return }
        let col = sel.anchorColumn
        document.moveColumnLeft(col)
        if col > 0 { selectCell(row: sel.anchorRow, column: col - 1) }
    }

    func moveColumnRight() {
        commitEditIfNeeded()
        guard let sel = selection else { return }
        let col = sel.anchorColumn
        document.moveColumnRight(col)
        if col < document.columnCount - 1 { selectCell(row: sel.anchorRow, column: col + 1) }
    }

    // MARK: - Tab Display Name

    var tabDisplayName: String {
        if let url = document.fileURL {
            return url.deletingPathExtension().lastPathComponent
        }
        return "Untitled"
    }

    // MARK: - Init

    init() {
        selectFirstCell()
    }
}

// MARK: - AppState

/// Top-level app state managing a collection of tabs.
@Observable
final class AppState {
    private(set) var isTextInputFocused = false

    /// Focus is sampled on every window update and key press; only write when it
    /// changes so the Commands menu isn't invalidated on every event.
    func updateTextInputFocus(_ focused: Bool) {
        if isTextInputFocused != focused { isTextInputFocused = focused }
    }

    static func isTextInputResponder(_ responder: NSResponder?) -> Bool {
        responder is NSTextView || responder is NSTextField
    }

    static var textInputHasFocus: Bool {
        isTextInputResponder((NSApp.keyWindow ?? NSApp.currentEvent?.window)?.firstResponder)
    }

    var canNavigateCells: Bool {
        !isTextInputFocused && !Self.textInputHasFocus
            && !activeTab.isEditing && activeTab.selection != nil
            && activeTab.document.columnCount > 0
    }

    func navigateCells(to edge: TabState.SelectionEdge, extending: Bool = false) {
        // A field can gain focus immediately before menu validation catches up.
        // Preserve the native text command even in that narrow timing window.
        if let editor = (NSApp.keyWindow ?? NSApp.currentEvent?.window)?.firstResponder as? NSTextView {
            let command: String
            switch edge {
            case .firstColumn: command = "moveToBeginningOfLine"
            case .lastColumn: command = "moveToEndOfLine"
            case .firstRow: command = "moveToBeginningOfDocument"
            case .lastRow: command = "moveToEndOfDocument"
            }
            let selector = NSSelectorFromString(command + (extending ? "AndModifySelection:" : ":"))
            editor.doCommand(by: selector)
            return
        }
        guard canNavigateCells else { return }
        activeTab.jumpSelection(to: edge, extending: extending)
    }

    // MARK: - Text-Aware Commands

    /// The field editor of the focused text field or cell editor, if any.
    private static var focusedTextView: NSTextView? {
        NSApp.keyWindow?.firstResponder as? NSTextView
    }

    /// Undo goes to the focused text field (cell editor, address bar, Find) first,
    /// and to the spreadsheet only when no text is being edited.
    func undo() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
        } else {
            activeTab.undo()
        }
    }

    func redo() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
        } else {
            activeTab.redo()
        }
    }

    var canUndo: Bool { isTextInputFocused || activeTab.canUndo }
    var canRedo: Bool { isTextInputFocused || activeTab.canRedo }

    func cut() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
        } else {
            activeTab.cutSelection()
        }
    }

    func copy() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
        } else {
            activeTab.copySelection()
        }
    }

    func paste() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
        } else {
            activeTab.pasteFromPasteboard()
        }
    }

    func selectAll() {
        if Self.focusedTextView != nil {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
        } else {
            activeTab.selectAll()
        }
    }

    // MARK: - Tabs

    var tabs: [TabState] = []
    var activeTabIndex: Int = 0

    /// The currently active tab. Always valid as long as tabs is non-empty.
    var activeTab: TabState {
        guard activeTabIndex >= 0, activeTabIndex < tabs.count else {
            return tabs[0]
        }
        return tabs[activeTabIndex]
    }

    init() {
        tabs = [makeTab()]
        activeTabIndex = 0
    }

    // MARK: - Tab Management

    /// Creates a tab whose Save As won't leave a file open in two tabs.
    private func makeTab() -> TabState {
        let tab = TabState()
        tab.document.shouldSaveAs = { [weak self, weak tab] url in
            self?.confirmSaveAs(to: url, from: tab) ?? true
        }
        return tab
    }

    /// Saving over a file that another tab shows would leave two tabs editing it, so
    /// the other tab is closed, with confirmation, before the save goes ahead.
    private func confirmSaveAs(to url: URL, from tab: TabState?) -> Bool {
        let key = url.standardizedFileURL
        guard let other = tabs.first(where: { $0 !== tab && $0.document.fileURL?.standardizedFileURL == key })
        else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(url.lastPathComponent)” is open in another tab."
        alert.informativeText = other.document.isModified || other.isEditing
            ? "Replacing it closes that tab, and its unsaved changes will be lost."
            : "Replacing it closes that tab."
        alert.addButton(withTitle: "Replace")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        other.cancelEdit()
        removeTab(other)
        return true
    }

    /// Create a new tab with a blank document and switch to it.
    func newTab() {
        activeTab.commitEditIfNeeded()
        tabs.append(makeTab())
        activeTabIndex = tabs.count - 1
    }

    /// Close the tab at the given index. If it's the last tab, create a fresh one.
    func closeTab(at index: Int) {
        guard index >= 0, index < tabs.count else { return }

        let tab = tabs[index]
        tab.commitEditIfNeeded()

        if tab.document.isModified {
            switch Self.askToSaveChanges(named: tab.tabDisplayName) {
            case .save:
                guard tab.document.save() else { return }
            case .discard:
                break
            case .cancel:
                return
            }
        }

        removeTab(tab)
    }

    /// Removes a tab without asking, keeping the active tab where it was. Tabs are found
    /// by identity because a save can close another tab and shift indexes.
    private func removeTab(_ tab: TabState) {
        guard let index = tabs.firstIndex(where: { $0 === tab }) else { return }
        tabs.remove(at: index)

        if tabs.isEmpty {
            // Always keep at least one tab
            tabs.append(makeTab())
            activeTabIndex = 0
        } else if activeTabIndex >= tabs.count {
            activeTabIndex = tabs.count - 1
        } else if activeTabIndex > index {
            activeTabIndex -= 1
        }
        // If activeTabIndex == index and index is still valid, we stay on same index
        // (which is now the next tab). This is standard tab-close behavior.
    }

    /// Close the currently active tab.
    func closeActiveTab() {
        closeTab(at: activeTabIndex)
    }

    /// Switch to the previous tab (wraps around).
    func selectPreviousTab() {
        guard tabs.count > 1 else { return }
        let newIndex = activeTabIndex > 0 ? activeTabIndex - 1 : tabs.count - 1
        switchToTab(at: newIndex)
    }

    /// Switch to the next tab (wraps around).
    func selectNextTab() {
        guard tabs.count > 1 else { return }
        let newIndex = activeTabIndex < tabs.count - 1 ? activeTabIndex + 1 : 0
        switchToTab(at: newIndex)
    }

    /// Switch to a specific tab index.
    func switchToTab(at index: Int) {
        guard index >= 0, index < tabs.count, index != activeTabIndex else { return }
        activeTab.commitEditIfNeeded()
        activeTabIndex = index
    }

    // MARK: - Unsaved Changes Confirmation

    enum SaveChoice {
        case save, discard, cancel
    }

    static func askToSaveChanges(named name: String) -> SaveChoice {
        let alert = NSAlert()
        alert.messageText = "Do you want to save changes to \"\(name)\"?"
        alert.informativeText = "Your changes will be lost if you don't save them."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Don't Save")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn: return .save
        case .alertSecondButtonReturn: return .discard
        default: return .cancel
        }
    }

    func confirmDiscardingChanges(on tab: TabState, action: @escaping () -> Void) {
        tab.commitEditIfNeeded()

        guard tab.document.isModified else {
            action()
            return
        }

        switch Self.askToSaveChanges(named: tab.tabDisplayName) {
        case .save:
            if tab.document.save() {
                action()
            }
        case .discard:
            action()
        case .cancel:
            break
        }
    }

    /// Offers to save every modified tab, showing each one as it asks. Returns false if
    /// the user cancels or a save fails. Used for both window close and quit.
    func confirmClosingAllTabs() -> Bool {
        for tab in tabs {
            // Saving one tab can close another (Save As over its file), so skip tabs
            // that are already gone.
            guard let index = tabs.firstIndex(where: { $0 === tab }) else { continue }
            tab.commitEditIfNeeded()
            guard tab.document.isModified else { continue }
            activeTabIndex = index
            switch Self.askToSaveChanges(named: tab.tabDisplayName) {
            case .save:
                guard tab.document.save() else { return false }
            case .discard:
                continue
            case .cancel:
                return false
            }
        }
        return true
    }

    /// Replaces every tab with one blank tab, after the user has chosen to close them all.
    func discardAllTabs() {
        tabs = [makeTab()]
        activeTabIndex = 0
    }

    // MARK: - Safe Document Operations (operate on active tab)

    func safeNewDocument() {
        let tab = activeTab
        confirmDiscardingChanges(on: tab) {
            tab.replaceDocument(with: ParsedCSV(headerRow: ["A", "B", "C"],
                                                rows: Array(repeating: ["", "", ""], count: 3)),
                                from: nil)
        }
    }

    func safeOpenFile() {
        let tab = activeTab
        confirmDiscardingChanges(on: tab) { [self] in
            guard let url = CSVDocument.chooseFileToOpen() else { return }
            load(url, replacing: tab, ifUnchangedSince: tab.document.revision)
        }
    }

    func safeLoadFile(at url: URL) {
        let tab = activeTab
        confirmDiscardingChanges(on: tab) { [self] in
            load(url, replacing: tab, ifUnchangedSince: tab.document.revision)
        }
    }

    /// Opens a file from outside the app (Finder, "Open With", drag and drop, or a cold
    /// launch). A file that's already open is brought forward. Otherwise it loads into
    /// the active tab if that tab is still blank and untouched — after committing any
    /// unfinished edit, which makes it touched — or into a new tab.
    func openExternalFile(at url: URL) {
        let tab = activeTab
        tab.commitEditIfNeeded()
        load(url, replacing: tab.isPristine ? tab : nil, ifUnchangedSince: tab.document.revision)
    }

    /// Files being read for opening, so a second request for the same file while the
    /// first is in flight doesn't produce a second tab.
    @ObservationIgnored private var pendingOpens: Set<URL> = []

    /// Whether opened files are added to File > Open Recent. Tests turn this off: they
    /// run inside the app, and the recent list is shared with real use.
    @ObservationIgnored var addsToRecentDocuments = true

    /// Whether any file is still being read for opening.
    var isOpeningFiles: Bool { !pendingOpens.isEmpty }

    /// The tab other than `excluded` that already shows `url`, if any.
    private func tabIndex(showing url: URL, excluding excluded: TabState?) -> Int? {
        tabs.firstIndex { $0 !== excluded && $0.document.fileURL?.standardizedFileURL == url }
    }

    /// Reads and parses `url` off the main thread, then shows it. It replaces `tab` only
    /// if that tab is still open, not being edited, and unchanged since `revision`;
    /// otherwise the file opens in a new tab so nothing typed meanwhile is lost — unless
    /// that tab already shows the file, in which case its edits win and the read is dropped.
    ///
    /// A file never opens in two tabs, where separate edits would overwrite each other
    /// on save: a tab already showing it is brought forward instead, both before reading
    /// and again after, since another open may have finished in the meantime. `tab`
    /// itself may show the file, which reloads it.
    private func load(_ url: URL, replacing tab: TabState?, ifUnchangedSince revision: Int) {
        let key = url.standardizedFileURL
        if let index = tabIndex(showing: key, excluding: tab) {
            switchToTab(at: index)
            return
        }
        guard pendingOpens.insert(key).inserted else { return }

        Task {
            defer { pendingOpens.remove(key) }
            let table: ParsedCSV
            do {
                table = try await CSVDocument.read(from: url)
            } catch {
                FileErrorAlert.present(error, verb: "open", url: url)
                return
            }

            if let index = tabIndex(showing: key, excluding: tab) {
                switchToTab(at: index)
                return
            }
            if let tab, let index = tabs.firstIndex(where: { $0 === tab }),
               !tab.isEditing, tab.document.revision == revision {
                tab.replaceDocument(with: table, from: url)
                activeTabIndex = index
            } else if let index = tabIndex(showing: key, excluding: nil) {
                // The target tab was reloading its own file and changed meanwhile. It
                // still shows the file, so keep its edits and drop the reloaded copy
                // rather than opening the file in a second tab.
                switchToTab(at: index)
            } else {
                activeTab.commitEditIfNeeded()
                let newTab = makeTab()
                newTab.replaceDocument(with: table, from: url)
                tabs.append(newTab)
                activeTabIndex = tabs.count - 1
            }
            if addsToRecentDocuments {
                NSDocumentController.shared.noteNewRecentDocumentURL(url)
            }
        }
    }
}
