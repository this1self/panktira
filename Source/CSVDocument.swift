//
//  CSVDocument.swift
//  Panktira
//

import SwiftUI
import UniformTypeIdentifiers

/// How to compare the search query against cell values.
enum MatchMode: String, CaseIterable, Identifiable {
    case contains = "Contains"
    case wholeWord = "Whole Word"
    case entireCell = "Entire Cell"
    case startsWith = "Starts With"
    case endsWith = "Ends With"

    var id: String { rawValue }
}

/// Options that control find behavior.
struct SearchOptions {
    var matchMode: MatchMode = .contains
    var caseSensitive: Bool = false
    var wrapAround: Bool = true
}

/// Matches and replaces a query in cell values. Built once per search so the
/// whole-word regex isn't recompiled for every cell.
struct SearchMatcher {
    let query: String
    let mode: MatchMode
    private let compareOptions: String.CompareOptions
    private let wordRegex: NSRegularExpression?
    /// The query's bytes (lowercased when matching ignores case), when it's pure ASCII.
    private let asciiQuery: [UInt8]?
    private let ignoresCase: Bool

    init?(query: String, options: SearchOptions) {
        guard !query.isEmpty else { return nil }
        self.query = query
        mode = options.matchMode
        ignoresCase = !options.caseSensitive
        compareOptions = options.caseSensitive ? [] : .caseInsensitive
        let bytes = Array(query.utf8)
        asciiQuery = bytes.allSatisfy { $0 < 0x80 }
            ? bytes.map { options.caseSensitive ? $0 : Self.lowercased($0) }
            : nil
        if options.matchMode == .wholeWord {
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: query))\\b"
            wordRegex = try? NSRegularExpression(
                pattern: pattern,
                options: options.caseSensitive ? [] : .caseInsensitive
            )
        } else {
            wordRegex = nil
        }
    }

    func matches(_ value: String) -> Bool {
        // The query is never empty, so empty cells (common in sparse sheets) never match.
        guard !value.isEmpty else { return false }
        if let asciiQuery, let result = asciiMatch(value, query: asciiQuery) {
            return result
        }
        switch mode {
        case .contains:
            return value.range(of: query, options: compareOptions) != nil
        case .wholeWord:
            guard let wordRegex else { return false }
            return wordRegex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
        case .entireCell:
            return value.compare(query, options: compareOptions) == .orderedSame
        case .startsWith:
            return value.range(of: query, options: compareOptions.union(.anchored)) != nil
        case .endsWith:
            return value.range(of: query, options: compareOptions.union([.anchored, .backwards])) != nil
        }
    }

    // MARK: ASCII Fast Path

    private static func lowercased(_ byte: UInt8) -> UInt8 {
        byte >= 65 && byte <= 90 ? byte | 0x20 : byte
    }

    /// Word characters as ICU's `\b` sees them, for ASCII.
    private static func isWordByte(_ byte: UInt8) -> Bool {
        (byte >= 48 && byte <= 57) || (byte >= 65 && byte <= 90) || (byte >= 97 && byte <= 122) || byte == 95
    }

    /// Matches by comparing bytes, which is many times faster than Foundation's search
    /// and gives identical results when both strings are ASCII. Returns nil (use the
    /// general path) for non-ASCII or non-contiguous values.
    private func asciiMatch(_ value: String, query: [UInt8]) -> Bool? {
        value.utf8.withContiguousStorageIfAvailable { bytes -> Bool? in
            for byte in bytes where byte >= 0x80 { return nil }

            func matches(at start: Int) -> Bool {
                for offset in 0..<query.count {
                    let byte = bytes[start + offset]
                    if (ignoresCase ? Self.lowercased(byte) : byte) != query[offset] { return false }
                }
                return true
            }

            let last = bytes.count - query.count
            guard last >= 0 else { return false }
            switch mode {
            case .entireCell:
                return last == 0 && matches(at: 0)
            case .startsWith:
                return matches(at: 0)
            case .endsWith:
                return matches(at: last)
            case .contains:
                return (0...last).contains { matches(at: $0) }
            case .wholeWord:
                // `\b` holds where word-ness changes between neighbors; the string's
                // edges count as non-word.
                func isWord(_ index: Int) -> Bool {
                    index >= 0 && index < bytes.count && Self.isWordByte(bytes[index])
                }
                return (0...last).contains { start in
                    let end = start + query.count
                    return isWord(start - 1) != isWord(start)
                        && isWord(end - 1) != isWord(end)
                        && matches(at: start)
                }
            }
        } ?? nil
    }

    /// The value with the match replaced, or nil if the value doesn't match.
    func replacing(in value: String, with replacement: String) -> String? {
        guard !value.isEmpty else { return nil }
        switch mode {
        case .contains:
            guard matches(value) else { return nil }
            return value.replacingOccurrences(of: query, with: replacement, options: compareOptions)
        case .wholeWord:
            guard let wordRegex else { return nil }
            let range = NSRange(value.startIndex..., in: value)
            guard wordRegex.firstMatch(in: value, range: range) != nil else { return nil }
            return wordRegex.stringByReplacingMatches(
                in: value, range: range,
                withTemplate: NSRegularExpression.escapedTemplate(for: replacement)
            )
        case .entireCell:
            return matches(value) ? replacement : nil
        case .startsWith, .endsWith:
            // Replace the range that actually matched; with case-insensitive matching its
            // length can differ from the query's.
            let anchor: String.CompareOptions = mode == .startsWith ? .anchored : [.anchored, .backwards]
            guard let range = value.range(of: query, options: compareOptions.union(anchor)) else { return nil }
            var result = value
            result.replaceSubrange(range, with: replacement)
            return result
        }
    }
}

/// Represents the full state of a CSV spreadsheet for undo/redo snapshots.
struct CSVState: Equatable {
    var rows: [[String]]
    var headerRow: [String]
    var columnIDs: [Int]
    var sortState: ColumnSortState?
    var unsortedOrder: [Int]?
}

/// The current sort state for a spreadsheet column.
struct ColumnSortState: Equatable {
    enum Order: Equatable {
        case ascending
        case descending
    }

    /// Stable column identity, so the sort follows the column when columns move.
    let columnID: Int
    let order: Order
}

/// A parsed CSV table, produced off the main actor and applied on it.
nonisolated struct ParsedCSV: Sendable, Equatable {
    var headerRow: [String]
    var rows: [[String]]
}

/// Presents file errors with the system's description and recovery suggestion.
enum FileErrorAlert {
    static func present(_ error: Error, verb: String, url: URL?) {
        let name = url?.lastPathComponent ?? "the document"
        let nsError = error as NSError
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t \(verb) “\(name)”."
        alert.informativeText = [nsError.localizedDescription, nsError.localizedRecoverySuggestion]
            .compactMap { $0 }
            .joined(separator: "\n\n")
        alert.runModal()
    }
}

/// Observable document model that manages CSV data, undo/redo, and file I/O.
@Observable
final class CSVDocument {
    // MARK: - Data

    /// The header row (column names). Not counted as a data row.
    var headerRow: [String] = ["A", "B", "C"]

    /// Data rows (excluding the header).
    var rows: [[String]] = [
        ["", "", ""],
        ["", "", ""],
        ["", "", ""]
    ]

    /// Stable identities for the columns, parallel to `headerRow`. Column widths and
    /// sort state are keyed by these, so they follow columns through moves and undo.
    private(set) var columnIDs: [Int] = [0, 1, 2]
    @ObservationIgnored private var nextColumnID = 3

    /// Increases on every change to the document's contents, including undo and loads.
    private(set) var revision = 0

    /// The cell changed by the latest revision, when it changed exactly one cell.
    /// Lets search results update incrementally after an ordinary edit.
    @ObservationIgnored private(set) var lastChangedCell: CellAddress?

    // MARK: - File State

    var fileURL: URL?
    var isModified: Bool = false

    // MARK: - Undo / Redo Stacks

    /// Each snapshot shares unchanged rows with the live document, but still costs
    /// one pointer per row, so history is bounded.
    static let undoLimit = 100

    @ObservationIgnored private var undoStack: [CSVState] = []
    @ObservationIgnored private var redoStack: [CSVState] = []
    @ObservationIgnored private var isRestoringState = false
    private(set) var canUndo = false
    private(set) var canRedo = false

    /// While a column sort is applied, the original position of each current row.
    /// Rows carry their rank through edits, so restoring the order keeps edits.
    private var unsortedOrder: [Int]?
    private(set) var sortState: ColumnSortState?

    // MARK: - Column Count

    var columnCount: Int {
        headerRow.count
    }

    var rowCount: Int {
        rows.count
    }

    // MARK: - Snapshot Helpers

    private var currentState: CSVState {
        CSVState(
            rows: rows,
            headerRow: headerRow,
            columnIDs: columnIDs,
            sortState: sortState,
            unsortedOrder: unsortedOrder
        )
    }

    /// Push the current state onto the undo stack before mutating.
    private func pushUndo() {
        guard !isRestoringState else { return }
        undoStack.append(currentState)
        if undoStack.count > Self.undoLimit {
            undoStack.removeFirst(undoStack.count - Self.undoLimit)
        }
        redoStack.removeAll()
        updateHistoryFlags()
        isModified = true
        lastChangedCell = nil
        revision += 1
    }

    private func restore(_ state: CSVState) {
        isRestoringState = true
        headerRow = state.headerRow
        rows = state.rows
        columnIDs = state.columnIDs
        sortState = state.sortState
        unsortedOrder = state.unsortedOrder
        isModified = true
        isRestoringState = false
        lastChangedCell = nil
        revision += 1
    }

    private func updateHistoryFlags() {
        if canUndo != !undoStack.isEmpty { canUndo = !undoStack.isEmpty }
        if canRedo != !redoStack.isEmpty { canRedo = !redoStack.isEmpty }
    }

    private func clearHistory() {
        undoStack.removeAll()
        redoStack.removeAll()
        updateHistoryFlags()
    }

    // MARK: - Undo / Redo

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(currentState)
        restore(previous)
        updateHistoryFlags()
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(currentState)
        restore(next)
        updateHistoryFlags()
    }

    // MARK: - Cell Editing

    func updateCell(row: Int, column: Int, value: String) {
        guard row >= 0, row < rows.count, column >= 0, column < columnCount else { return }
        guard cellValue(row: row, column: column) != value else { return }
        pushUndo()
        // Pad the row if it's shorter than the column count (ragged CSV)
        while rows[row].count <= column {
            rows[row].append("")
        }
        rows[row][column] = value
        lastChangedCell = CellAddress(row: row, column: column)
    }

    func updateHeader(column: Int, value: String) {
        guard column >= 0, column < columnCount else { return }
        let oldValue = headerRow[column]
        guard oldValue != value else { return }
        pushUndo()
        headerRow[column] = value
        lastChangedCell = CellAddress(row: -1, column: column)
    }

    func cellValue(row: Int, column: Int) -> String {
        guard row >= 0, row < rows.count, column >= 0, column < rows[row].count else { return "" }
        return rows[row][column]
    }

    func headerValue(column: Int) -> String {
        guard column >= 0, column < headerRow.count else { return "" }
        return headerRow[column]
    }

    /// The value at a grid position, where row -1 is the header.
    func value(row: Int, column: Int) -> String {
        row == -1 ? headerValue(column: column) : cellValue(row: row, column: column)
    }

    /// Empties every cell in the ranges (row -1 is the header) as one undoable change.
    /// Works on ranges rather than cell lists so clearing a whole sheet stays cheap.
    func clearCells(in ranges: [CellRange]) {
        let clamped = ranges.compactMap { $0.clamped(rowCount: rowCount, columnCount: columnCount) }
        let hasContent = clamped.contains { range in
            (range.minRow...range.maxRow).contains { row in
                (range.minColumn...range.maxColumn).contains { !value(row: row, column: $0).isEmpty }
            }
        }
        guard hasContent else { return }
        pushUndo()
        for range in clamped {
            for row in range.minRow...range.maxRow {
                if row == -1 {
                    for column in range.minColumn...range.maxColumn { headerRow[column] = "" }
                    continue
                }
                let upper = min(range.maxColumn, rows[row].count - 1)
                guard range.minColumn <= upper else { continue }
                for column in range.minColumn...upper where !rows[row][column].isEmpty {
                    rows[row][column] = ""
                }
            }
        }
    }

    // MARK: - Clipboard

    /// Detects the delimiter used by pasted tabular text. Tabs win when both forms are
    /// present because spreadsheet apps conventionally place tab-separated data on the pasteboard.
    /// Delimiters inside quoted fields are ignored.
    nonisolated static func clipboardDelimiter(for text: String) -> Unicode.Scalar {
        let quote = UInt8(ascii: "\"")
        var commaCount = 0
        var tabCount = 0
        var insideQuotes = false
        // Delimiters and quotes are ASCII, so scanning UTF-8 bytes is exact.
        for byte in text.utf8 {
            if byte == quote {
                // An escaped quote ("") toggles twice, leaving the state unchanged.
                insideQuotes.toggle()
            } else if !insideQuotes {
                if byte == UInt8(ascii: "\t") {
                    tabCount += 1
                } else if byte == UInt8(ascii: ",") {
                    commaCount += 1
                }
            }
        }

        if tabCount > 0 { return "\t" }
        if commaCount > 0 { return "," }
        return "\t"
    }

    /// Writes a rectangular grid of values starting at (startRow, startColumn), growing rows
    /// and columns as needed to fit. `startRow == -1` targets the header row. Single undo entry.
    func pasteGrid(startRow: Int, startColumn: Int, values: [[String]]) {
        guard !values.isEmpty, startColumn >= 0, startRow >= -1 else { return }
        pushUndo()
        isRestoringState = true
        defer { isRestoringState = false }

        let endRow = startRow + values.count - 1
        let maxWidth = values.map(\.count).max() ?? 0
        let endColumn = startColumn + maxWidth - 1

        while columnCount <= endColumn {
            headerRow.append(nextColumnLetter())
            columnIDs.append(makeColumnID())
            for i in 0..<rows.count {
                rows[i].append("")
            }
        }

        if endRow >= rows.count {
            // New rows have no position in the unsorted order, so the current order
            // becomes the baseline.
            invalidateSort()
            while rows.count <= endRow {
                rows.append(Array(repeating: "", count: columnCount))
            }
        }

        for (offset, fields) in values.enumerated() {
            let targetRow = startRow + offset
            for (colOffset, value) in fields.enumerated() {
                let column = startColumn + colOffset
                if targetRow == -1 {
                    headerRow[column] = value
                } else {
                    while rows[targetRow].count <= column {
                        rows[targetRow].append("")
                    }
                    rows[targetRow][column] = value
                }
            }
        }
    }

    // MARK: - Sorting

    func sortOrder(for column: Int) -> ColumnSortState.Order? {
        guard let sortState, columnIDs.indices.contains(column),
              columnIDs[column] == sortState.columnID else { return nil }
        return sortState.order
    }

    /// Cycles a column through ascending, descending, and its original order.
    func cycleSort(for column: Int) {
        guard column >= 0, column < columnCount else { return }
        let id = columnIDs[column]
        pushUndo()

        switch sortState {
        case let state? where state.columnID == id && state.order == .ascending:
            applySort(column: column, order: .descending)
        case let state? where state.columnID == id && state.order == .descending:
            restoreUnsortedOrder()
        default:
            if unsortedOrder == nil {
                unsortedOrder = Array(rows.indices)
            }
            applySort(column: column, order: .ascending)
        }
    }

    /// Sorts the current rows (so edits are kept), breaking ties by original position.
    private func applySort(column: Int, order: ColumnSortState.Order) {
        guard let ranks = unsortedOrder else { return }
        let keys = rows.map { value(at: column, in: $0) }
        let permutation = rows.indices.sorted { lhs, rhs in
            let comparison = keys[lhs].localizedStandardCompare(keys[rhs])
            if comparison == .orderedSame {
                return ranks[lhs] < ranks[rhs]
            }
            return comparison == (order == .ascending ? .orderedAscending : .orderedDescending)
        }
        rows = permutation.map { rows[$0] }
        unsortedOrder = permutation.map { ranks[$0] }
        sortState = ColumnSortState(columnID: columnIDs[column], order: order)
    }

    private func restoreUnsortedOrder() {
        if let ranks = unsortedOrder {
            let permutation = rows.indices.sorted { ranks[$0] < ranks[$1] }
            rows = permutation.map { rows[$0] }
        }
        invalidateSort()
    }

    /// Keeps the current row order as the new baseline and clears the sort indicator.
    private func invalidateSort() {
        unsortedOrder = nil
        sortState = nil
    }

    private func value(at column: Int, in row: [String]) -> String {
        guard column < row.count else { return "" }
        return row[column]
    }

    // MARK: - Row Operations

    func insertRowAbove(_ index: Int) {
        pushUndo()
        invalidateSort()
        let newRow = Array(repeating: "", count: columnCount)
        let safeIndex = max(0, min(index, rows.count))
        rows.insert(newRow, at: safeIndex)
    }

    func insertRowBelow(_ index: Int) {
        pushUndo()
        invalidateSort()
        let newRow = Array(repeating: "", count: columnCount)
        let safeIndex = max(0, min(index + 1, rows.count))
        rows.insert(newRow, at: safeIndex)
    }

    func moveRowUp(_ index: Int) {
        guard index > 0, index < rows.count else { return }
        pushUndo()
        invalidateSort()
        rows.swapAt(index, index - 1)
    }

    func moveRowDown(_ index: Int) {
        guard index >= 0, index < rows.count - 1 else { return }
        pushUndo()
        invalidateSort()
        rows.swapAt(index, index + 1)
    }

    /// Deletes data rows, and optionally the header, as one undoable operation. Without
    /// the header, the next remaining record becomes the header. The document always
    /// keeps at least one data row so it remains editable.
    func deleteRows(_ indexes: IndexSet, includingHeader: Bool = false) {
        let valid = indexes.filteredIndexSet { $0 >= 0 && $0 < rows.count }
        guard includingHeader || !valid.isEmpty else { return }
        pushUndo()

        if let ranks = unsortedOrder {
            unsortedOrder = ranks.enumerated().filter { !valid.contains($0.offset) }.map(\.element)
        }
        rows.remove(atOffsets: valid)

        if includingHeader {
            invalidateSort()
            if rows.isEmpty {
                headerRow = Array(repeating: "", count: columnCount)
            } else {
                headerRow = rows.removeFirst()
                syncColumnIDs()
                normalizeRows()
            }
        }

        if rows.isEmpty {
            invalidateSort()
            rows = [Array(repeating: "", count: columnCount)]
        }
    }

    // MARK: - Column Operations

    /// Ensure every data row has exactly `columnCount` elements (pad or trim).
    private func normalizeRows() {
        let cols = columnCount
        for i in 0..<rows.count where rows[i].count != cols {
            if rows[i].count < cols {
                rows[i].append(contentsOf: repeatElement("", count: cols - rows[i].count))
            } else {
                rows[i].removeLast(rows[i].count - cols)
            }
        }
    }

    func insertColumnBefore(_ index: Int) {
        insertColumn(at: index)
    }

    func insertColumnAfter(_ index: Int) {
        insertColumn(at: index + 1)
    }

    private func insertColumn(at index: Int) {
        pushUndo()
        normalizeRows()
        let safeIndex = max(0, min(index, columnCount))
        let letter = nextColumnLetter()
        headerRow.insert(letter, at: safeIndex)
        columnIDs.insert(makeColumnID(), at: safeIndex)
        for i in 0..<rows.count {
            rows[i].insert("", at: safeIndex)
        }
    }

    func moveColumnLeft(_ index: Int) {
        guard index > 0, index < columnCount else { return }
        swapColumns(index, index - 1)
    }

    func moveColumnRight(_ index: Int) {
        guard index >= 0, index < columnCount - 1 else { return }
        swapColumns(index, index + 1)
    }

    private func swapColumns(_ a: Int, _ b: Int) {
        pushUndo()
        normalizeRows()
        headerRow.swapAt(a, b)
        columnIDs.swapAt(a, b)
        for i in 0..<rows.count {
            rows[i].swapAt(a, b)
        }
    }

    /// Deletes columns as one undoable operation. If every column is deleted, replaces
    /// them with one blank column so the spreadsheet remains editable.
    func deleteColumns(_ indexes: IndexSet) {
        let valid = indexes.filteredIndexSet { $0 >= 0 && $0 < columnCount }
        guard !valid.isEmpty else { return }

        pushUndo()
        normalizeRows()
        if let sortState, valid.contains(where: { columnIDs[$0] == sortState.columnID }) {
            // The sort column is gone, so there is nothing left to cycle back from.
            invalidateSort()
        }
        if valid.count == columnCount {
            headerRow = [CSVDocument.columnLetter(for: 0)]
            columnIDs = [makeColumnID()]
            for index in rows.indices {
                rows[index] = [""]
            }
        } else {
            headerRow.remove(atOffsets: valid)
            columnIDs.remove(atOffsets: valid)
            for index in rows.indices {
                rows[index].remove(atOffsets: valid)
            }
        }
    }

    // MARK: - Column Identity

    private func makeColumnID() -> Int {
        defer { nextColumnID += 1 }
        return nextColumnID
    }

    private func syncColumnIDs() {
        if columnIDs.count > columnCount {
            columnIDs.removeLast(columnIDs.count - columnCount)
        }
        while columnIDs.count < columnCount {
            columnIDs.append(makeColumnID())
        }
    }

    private func resetColumnIDs() {
        columnIDs = []
        syncColumnIDs()
    }

    // MARK: - Column Letter Helpers

    /// Generate a spreadsheet-style column letter (A, B, ..., Z, AA, AB, ...).
    static func columnLetter(for index: Int) -> String {
        var result = ""
        var n = index
        repeat {
            result = String(UnicodeScalar(65 + (n % 26))!) + result
            n = n / 26 - 1
        } while n >= 0
        return result
    }

    private func nextColumnLetter() -> String {
        CSVDocument.columnLetter(for: columnCount)
    }

    // MARK: - Loading

    /// Replaces the document's contents with a parsed table and clears history.
    func load(_ table: ParsedCSV, from url: URL?) {
        clearHistory()
        invalidateSort()
        headerRow = table.headerRow
        rows = table.rows
        resetColumnIDs()
        fileURL = url
        isModified = false
        lastChangedCell = nil
        revision += 1
    }

    func loadFromCSV(_ text: String) {
        load(CSVDocument.makeTable(from: CSVDocument.parseCSV(text)), from: fileURL)
    }

    /// Reads, decodes, and parses a file on a background thread.
    @concurrent
    nonisolated static func read(from url: URL) async throws -> ParsedCSV {
        let data = try Data(contentsOf: url)
        return makeTable(from: parseCSV(decodeText(data)))
    }

    /// Decodes UTF-8 (with or without a BOM) and UTF-16 with a BOM, falling back to
    /// Windows-1252 and then Latin-1, which accepts any byte sequence.
    nonisolated static func decodeText(_ data: Data) -> String {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            if let text = String(data: data, encoding: .utf16) { return text }
        }
        let body = data.starts(with: [0xEF, 0xBB, 0xBF]) ? data.dropFirst(3) : data[...]
        if let text = String(data: body, encoding: .utf8) { return text }
        if let text = String(data: data, encoding: .windowsCP1252) { return text }
        return String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
    }

    /// Splits parsed records into a header and data rows padded to the widest record.
    nonisolated static func makeTable(from records: [[String]]) -> ParsedCSV {
        guard let first = records.first else {
            return ParsedCSV(headerRow: ["A", "B", "C"], rows: [["", "", ""]])
        }
        let width = max(1, records.map(\.count).max() ?? 1)

        func padded(_ record: [String]) -> [String] {
            record.count < width ? record + repeatElement("", count: width - record.count) : record
        }

        let rows = records.count > 1
            ? records.dropFirst().map(padded)
            : [Array(repeating: "", count: width)]
        return ParsedCSV(headerRow: padded(first), rows: rows)
    }

    // MARK: - CSV Parsing

    /// RFC 4180-aware parser handling quoted fields, embedded delimiters,
    /// embedded newlines, and escaped quotes. Defaults to comma-delimited CSV;
    /// pass `delimiter: "\t"` to parse the tab-separated clipboard format.
    ///
    /// Scans UTF-8 bytes: every structural character is ASCII, so this is exact,
    /// treats CR+LF as two code points, and avoids materializing a scalar array.
    nonisolated static func parseCSV(_ text: String, delimiter: Unicode.Scalar = ",") -> [[String]] {
        precondition(delimiter.isASCII, "CSV delimiters must be ASCII")
        let quote = UInt8(ascii: "\"")
        let separator = UInt8(delimiter.value)
        let cr = UInt8(ascii: "\r")
        let lf = UInt8(ascii: "\n")

        var text = text
        return text.withUTF8 { bytes in
            var records: [[String]] = []
            var record: [String] = []
            var field: [UInt8] = []
            field.reserveCapacity(64)
            var insideQuotes = false
            // Tracked separately from the field contents, so a final record holding a
            // single empty or quoted-empty field ("") is still emitted.
            var recordStarted = false
            var i = 0

            func endField() {
                record.append(String(decoding: field, as: UTF8.self))
                field.removeAll(keepingCapacity: true)
            }

            while i < bytes.count {
                let byte = bytes[i]
                if insideQuotes {
                    if byte == quote {
                        if i + 1 < bytes.count, bytes[i + 1] == quote {
                            field.append(quote)
                            i += 1
                        } else {
                            insideQuotes = false
                        }
                    } else {
                        field.append(byte)
                    }
                } else if byte == quote {
                    insideQuotes = true
                    recordStarted = true
                } else if byte == separator {
                    endField()
                    recordStarted = true
                } else if byte == cr || byte == lf {
                    endField()
                    records.append(record)
                    record = []
                    recordStarted = false
                    if byte == cr, i + 1 < bytes.count, bytes[i + 1] == lf {
                        i += 1
                    }
                } else {
                    field.append(byte)
                    recordStarted = true
                }
                i += 1
            }

            if recordStarted || insideQuotes {
                endField()
                records.append(record)
            }
            return records
        }
    }

    // MARK: - CSV Serialization

    func toCSV() -> String {
        var output = ""
        CSVDocument.appendRecord(headerRow, to: &output)
        for row in rows {
            output.append("\n")
            CSVDocument.appendRecord(row, to: &output)
        }
        return output
    }

    private static func appendRecord(_ fields: [String], to output: inout String) {
        // A lone empty field would serialize as an empty line, which reads back as a
        // trailing newline rather than a record. Quoting it keeps the record.
        if fields.count == 1, fields[0].isEmpty {
            output.append("\"\"")
            return
        }
        for (index, field) in fields.enumerated() {
            if index > 0 { output.append(",") }
            output.append(escapeField(field, delimiter: ","))
        }
    }

    /// Quotes a field for serialization if it contains the delimiter, a quote, or a newline —
    /// used both for CSV file output and for the tab-delimited clipboard format.
    static func escapeField(_ field: String, delimiter: Character) -> String {
        // Scans bytes: every character that needs quoting is ASCII.
        let separator = delimiter.asciiValue ?? UInt8(ascii: ",")
        if field.utf8.contains(where: { $0 == separator || $0 == 0x22 || $0 == 0x0A || $0 == 0x0D }) {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    // MARK: - File I/O

    func newDocument() {
        load(ParsedCSV(headerRow: ["A", "B", "C"], rows: Array(repeating: ["", "", ""], count: 3)), from: nil)
    }

    /// Asks for a CSV file to open. Loading is up to the caller.
    static func chooseFileToOpen() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// Saves to the current file, or asks for one. Reports failures to the user.
    @discardableResult
    func save() -> Bool {
        if let url = fileURL {
            return writeToFile(url)
        } else {
            return saveAs()
        }
    }

    /// Asked before saving to a new location; returning false cancels the save. The app
    /// uses it so a file is never open in two tabs whose saves would overwrite each other.
    @ObservationIgnored var shouldSaveAs: ((URL) -> Bool)?

    @discardableResult
    func saveAs() -> Bool {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.nameFieldStringValue = fileURL?.lastPathComponent ?? "Untitled.csv"
        let response = panel.runModal()
        guard response == .OK, let url = panel.url else { return false }
        guard shouldSaveAs?(url) ?? true else { return false }
        return writeToFile(url)
    }

    @discardableResult
    private func writeToFile(_ url: URL) -> Bool {
        do {
            try Data(toCSV().utf8).write(to: url, options: .atomic)
            fileURL = url
            isModified = false
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
            return true
        } catch {
            FileErrorAlert.present(error, verb: "save", url: url)
            return false
        }
    }

    // MARK: - Search

    struct CellAddress: Equatable {
        let row: Int    // -1 = header row
        let column: Int
    }

    /// Find all cells matching the query with the given options.
    func findCells(matching query: String, options: SearchOptions = SearchOptions()) -> [CellAddress] {
        guard let matcher = SearchMatcher(query: query, options: options) else { return [] }
        return findCells(using: matcher)
    }

    func findCells(using matcher: SearchMatcher) -> [CellAddress] {
        var results: [CellAddress] = []
        for (col, value) in headerRow.enumerated() where matcher.matches(value) {
            results.append(CellAddress(row: -1, column: col))
        }
        for (row, fields) in rows.enumerated() {
            for (col, value) in fields.enumerated() where matcher.matches(value) {
                results.append(CellAddress(row: row, column: col))
            }
        }
        return results
    }

    // MARK: - Replace

    /// Replace the value at a specific cell address. Returns true if a replacement was made.
    func replaceCell(at address: CellAddress, using matcher: SearchMatcher, replacement: String) -> Bool {
        let currentValue = value(row: address.row, column: address.column)
        guard let newValue = matcher.replacing(in: currentValue, with: replacement),
              newValue != currentValue else { return false }

        if address.row == -1 {
            updateHeader(column: address.column, value: newValue)
        } else {
            updateCell(row: address.row, column: address.column, value: newValue)
        }
        return true
    }

    /// Replace all occurrences across the entire document as one undoable change.
    /// Returns the number of cells changed.
    func replaceAll(using matcher: SearchMatcher, replacement: String) -> Int {
        var changes: [(CellAddress, String)] = []
        for address in findCells(using: matcher) {
            let currentValue = value(row: address.row, column: address.column)
            if let newValue = matcher.replacing(in: currentValue, with: replacement), newValue != currentValue {
                changes.append((address, newValue))
            }
        }
        guard !changes.isEmpty else { return 0 }

        pushUndo()
        for (address, newValue) in changes {
            if address.row == -1 {
                headerRow[address.column] = newValue
            } else {
                rows[address.row][address.column] = newValue
            }
        }
        return changes.count
    }

    // MARK: - Window Title

    var displayName: String {
        if let url = fileURL {
            return url.lastPathComponent + (isModified ? " — Edited" : "")
        }
        return "Untitled" + (isModified ? " — Edited" : "")
    }
}
