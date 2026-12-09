//
//  PanktiraTests.swift
//  PanktiraTests
//

import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import Panktira

// MARK: - Helpers

private func makeDocument(_ csv: String) -> CSVDocument {
    let document = CSVDocument()
    document.loadFromCSV(csv)
    return document
}

private func makeTab(_ csv: String) -> TabState {
    let tab = TabState()
    tab.replaceDocument(with: CSVDocument.makeTable(from: CSVDocument.parseCSV(csv)), from: nil)
    return tab
}

// MARK: - Parsing and Serialization

@Suite struct CSVParsingTests {
    @Test func keepsTrailingEmptyRecordThroughSaveAndReopen() {
        let document = makeDocument("h\nx")
        document.insertRowBelow(0)
        #expect(document.rows == [["x"], [""]])

        let reopened = makeDocument(document.toCSV())
        #expect(reopened.headerRow == ["h"])
        #expect(reopened.rows == [["x"], [""]])
    }

    @Test func parsesStandaloneQuotedEmptyField() {
        #expect(CSVDocument.parseCSV("\"\"") == [[""]])
        #expect(CSVDocument.parseCSV("a\n\"\"") == [["a"], [""]])
    }

    @Test func trailingNewlineDoesNotAddRecord() {
        #expect(CSVDocument.parseCSV("a,b\nc,d\n") == [["a", "b"], ["c", "d"]])
        #expect(CSVDocument.parseCSV("a,b\r\nc,d\r\n") == [["a", "b"], ["c", "d"]])
    }

    @Test func handlesQuotesDelimitersAndNewlinesInFields() {
        let parsed = CSVDocument.parseCSV("\"a,b\",\"say \"\"hi\"\"\",\"line1\nline2\"")
        #expect(parsed == [["a,b", "say \"hi\"", "line1\nline2"]])
    }

    @Test func keepsNonASCIIText() {
        #expect(CSVDocument.parseCSV("café,日本,🙂") == [["café", "日本", "🙂"]])
    }

    @Test func roundTripsAwkwardValues() {
        let document = makeDocument("a,b\n1,2")
        document.updateCell(row: 0, column: 0, value: "x,\"y\"\nz")
        let reopened = makeDocument(document.toCSV())
        #expect(reopened.rows == document.rows)
    }

    @Test func decodesByteOrderMarksAndLegacyEncodings() {
        #expect(CSVDocument.decodeText(Data([0xEF, 0xBB, 0xBF]) + Data("a,b".utf8)) == "a,b")
        #expect(CSVDocument.decodeText("a,é".data(using: .utf16)!) == "a,é")
        #expect(CSVDocument.decodeText(Data([0x63, 0x61, 0x66, 0xE9])) == "café")
    }

    @Test func detectsClipboardDelimiter() {
        #expect(CSVDocument.clipboardDelimiter(for: "a\tb") == "\t")
        #expect(CSVDocument.clipboardDelimiter(for: "a,b") == ",")
        #expect(CSVDocument.clipboardDelimiter(for: "\"a,b\"") == "\t")
    }
}

// MARK: - Sorting

@Suite struct SortingTests {
    @Test func editsSurviveChangingSortOrder() {
        let document = makeDocument("n\nb\na\nc")
        document.cycleSort(for: 0)
        #expect(document.rows == [["a"], ["b"], ["c"]])

        document.updateCell(row: 0, column: 0, value: "z")
        document.cycleSort(for: 0)
        #expect(document.rows == [["z"], ["c"], ["b"]])

        // Back to the original order, with the edit still in place.
        document.cycleSort(for: 0)
        #expect(document.sortState == nil)
        #expect(document.rows == [["b"], ["z"], ["c"]])
    }

    @Test func deletingRowsWhileSortedKeepsOriginalOrder() {
        let document = makeDocument("n\nc\na\nb")
        document.cycleSort(for: 0)
        document.deleteRows(IndexSet(integer: 0)) // removes "a"
        document.cycleSort(for: 0)
        document.cycleSort(for: 0)
        #expect(document.rows == [["c"], ["b"]])
    }

    @Test func insertingRowKeepsCurrentOrder() {
        let document = makeDocument("n\nb\na")
        document.cycleSort(for: 0)
        document.insertRowBelow(1)
        #expect(document.sortState == nil)
        #expect(document.rows == [["a"], ["b"], [""]])
    }

    @Test func sortFollowsMovedColumn() {
        let document = makeDocument("x,y\n2,b\n1,a")
        document.cycleSort(for: 0)
        document.moveColumnRight(0)
        #expect(document.sortOrder(for: 1) == .ascending)
        #expect(document.sortOrder(for: 0) == nil)
    }
}

// MARK: - Undo

@Suite struct UndoTests {
    @Test func columnWidthsFollowColumnsThroughUndo() {
        let tab = makeTab("a,b,c\n1,2,3")
        tab.setWidth(300, forColumn: 1)
        tab.selectCell(row: 0, column: 0)
        tab.deleteSelectedColumns()
        #expect(tab.columnWidths == [300, TabState.defaultColumnWidth])

        tab.undo()
        #expect(tab.columnWidths == [TabState.defaultColumnWidth, 300, TabState.defaultColumnWidth])
    }

    @Test func undoClampsSelectionToRemainingRows() {
        let tab = makeTab("h\n1")
        tab.selectCell(row: 0, column: 0)
        tab.insertRowBelow()
        tab.selectCell(row: 1, column: 0)
        tab.undo()
        #expect(tab.selection == .single(row: 0, column: 0))
    }

    @Test func undoWhileEditingDiscardsOnlyTheEdit() {
        let tab = makeTab("h\nold")
        tab.selectCell(row: 0, column: 0)
        tab.beginEditing()
        tab.editText = "new"
        tab.undo()
        #expect(!tab.isEditing)
        #expect(tab.document.rows == [["old"]])
    }

    @Test func historyIsBounded() {
        let document = makeDocument("h\n0")
        for value in 1...(CSVDocument.undoLimit + 20) {
            document.updateCell(row: 0, column: 0, value: "\(value)")
        }
        var undos = 0
        while document.canUndo {
            document.undo()
            undos += 1
        }
        #expect(undos == CSVDocument.undoLimit)
    }
}

// MARK: - Editing

@Suite struct EditingTests {
    @Test func structuralCommandCommitsEditToOriginalCell() {
        let tab = makeTab("h\nfirst")
        tab.selectCell(row: 0, column: 0)
        tab.beginEditing()
        tab.editText = "edited"
        tab.insertRowAbove()
        #expect(!tab.isEditing)
        #expect(tab.document.rows == [[""], ["edited"]])
    }

    @Test func selectionChangeCommitsEditToOriginalCell() {
        let tab = makeTab("a,b\n1,2")
        tab.selectCell(row: 0, column: 0)
        tab.beginEditing()
        tab.editText = "x"
        tab.selectColumn(1, extending: false)
        #expect(tab.document.cellValue(row: 0, column: 0) == "x")
        #expect(tab.document.cellValue(row: 0, column: 1) == "2")
    }

    @Test func editingTabIsNotPristine() {
        let tab = TabState()
        tab.beginEditing()
        tab.editText = "typed"
        #expect(!tab.isPristine)
        tab.commitEditIfNeeded()
        #expect(tab.document.isModified)
    }
}

// MARK: - Selection and Clipboard

@Suite struct SelectionTests {
    @Test func commandClickingSelectedCellDeselectsIt() {
        let tab = makeTab("a,b\n1,2\n3,4")
        tab.selectCell(row: 0, column: 0)
        tab.toggleCellSelection(row: 1, column: 1)
        tab.toggleCellSelection(row: 1, column: 1)
        #expect(!tab.isCellSelected(row: 1, column: 1))
        #expect(tab.isCellSelected(row: 0, column: 0))
    }

    @Test func commandClickOnWholeSheetStaysBounded() {
        let tab = makeTab("a,b,c\n" + Array(repeating: "1,2,3", count: 1000).joined(separator: "\n"))
        tab.selectAll()
        tab.toggleCellSelection(row: 500, column: 1)
        #expect(tab.allSelectedRanges.count <= 4)
        #expect(!tab.isCellSelected(row: 500, column: 1))
        #expect(tab.isCellSelected(row: 500, column: 0))
        #expect(tab.isCellSelected(row: 999, column: 2))
    }

    @Test func disjointRangesInSameColumnsCopyStacked() {
        let tab = makeTab("a,b\n1,2\n3,4\n5,6")
        tab.extraSelections = [.spanning(rows: 0...0, columns: 0...1)]
        tab.selection = .spanning(rows: 2...2, columns: 0...1)
        #expect(tab.selectedGrid() == [["1", "2"], ["5", "6"]])
    }

    @Test func incompatibleDisjointRangesCannotBeCopied() {
        let tab = makeTab("a,b\n1,2\n3,4")
        tab.extraSelections = [.single(row: 0, column: 0)]
        tab.selection = .spanning(rows: 1...1, columns: 0...1)
        #expect(tab.selectedGrid() == nil)
    }

    @Test func deletingRowsCoversDisjointSelections() {
        let tab = makeTab("h\n0\n1\n2\n3")
        tab.extraSelections = [.single(row: 0, column: 0)]
        tab.selection = .single(row: 2, column: 0)
        tab.deleteSelectedRows()
        #expect(tab.document.rows == [["1"], ["3"]])
    }

    @Test func clearCellsIsOneUndoStep() {
        let document = makeDocument("a,b\n1,2\n3,4")
        document.clearCells(in: [.spanning(rows: 0...1, columns: 0...1)])
        #expect(document.rows == [["", ""], ["", ""]])
        document.undo()
        #expect(document.rows == [["1", "2"], ["3", "4"]])
    }
}

// MARK: - Find and Replace

@Suite struct SearchTests {
    @Test func resultsRefreshAfterEdits() {
        let tab = makeTab("h\nfoo\nbar")
        tab.showFind()
        tab.searchText = "foo"
        tab.performSearch()
        #expect(tab.searchResults.count == 1)

        tab.document.updateCell(row: 1, column: 0, value: "food")
        tab.refreshSearchIfNeeded()
        #expect(tab.searchResults == [.init(row: 0, column: 0), .init(row: 1, column: 0)])
        #expect(tab.highlightedRows == [0, 1])

        tab.document.deleteRows(IndexSet(integer: 0))
        tab.refreshSearchIfNeeded()
        #expect(tab.searchResults == [.init(row: 0, column: 0)])
    }

    @Test func replacingLastMatchWithoutWrapStaysAtEnd() {
        let tab = makeTab("h\na\nb\na\na")
        tab.showFind()
        tab.searchOptions.wrapAround = false
        tab.searchOptions.matchMode = .entireCell
        tab.searchText = "a"
        tab.replaceText = "x"
        tab.performSearch()
        tab.currentSearchIndex = 2
        tab.replaceCurrent()
        #expect(tab.searchResults.count == 2)
        #expect(tab.currentSearchIndex == 1)
    }

    @Test func replacementThatStillMatchesMovesOn() {
        let tab = makeTab("h\na\na")
        tab.showFind()
        tab.searchText = "a"
        tab.replaceText = "aa"
        tab.performSearch()
        tab.replaceCurrent()
        #expect(tab.focusedSearchCell == CellPosition(row: 1, column: 0))
    }

    /// The ASCII fast path must agree with Foundation and the regex on every input.
    @Test(arguments: [true, false])
    func asciiFastPathMatchesFoundation(caseSensitive: Bool) throws {
        let alphabet = Array("aAbB_ -.1")
        var generator = SystemRandomNumberGenerator()
        func random(_ maxLength: Int) -> String {
            String((0..<Int.random(in: 1...maxLength, using: &generator)).map { _ in alphabet.randomElement(using: &generator)! })
        }
        let compare: String.CompareOptions = caseSensitive ? [] : .caseInsensitive
        for _ in 0..<300 {
            let query = random(3)
            let values = (0..<20).map { _ in random(8) }
            let pattern = "\\b\(NSRegularExpression.escapedPattern(for: query))\\b"
            let regex = try NSRegularExpression(pattern: pattern, options: caseSensitive ? [] : .caseInsensitive)
            for mode in MatchMode.allCases {
                let matcher = try #require(SearchMatcher(query: query, options: SearchOptions(matchMode: mode, caseSensitive: caseSensitive)))
                for value in values {
                    let expected: Bool
                    switch mode {
                    case .contains: expected = value.range(of: query, options: compare) != nil
                    case .entireCell: expected = value.compare(query, options: compare) == .orderedSame
                    case .startsWith: expected = value.range(of: query, options: compare.union(.anchored)) != nil
                    case .endsWith: expected = value.range(of: query, options: compare.union([.anchored, .backwards])) != nil
                    case .wholeWord: expected = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil
                    }
                    #expect(matcher.matches(value) == expected, "\(mode) \(query.debugDescription) in \(value.debugDescription)")
                }
            }
        }
    }

    @Test func caseInsensitiveAnchoredReplacement() throws {
        let matcher = try #require(SearchMatcher(query: "AB", options: SearchOptions(matchMode: .startsWith)))
        #expect(matcher.replacing(in: "abc", with: "X") == "Xc")
        let suffix = try #require(SearchMatcher(query: "BC", options: SearchOptions(matchMode: .endsWith)))
        #expect(suffix.replacing(in: "abc", with: "X") == "aX")
        let word = try #require(SearchMatcher(query: "cat", options: SearchOptions(matchMode: .wholeWord)))
        #expect(word.matches("the Cat sat"))
        #expect(!word.matches("concatenate"))
    }
}

// MARK: - Opening Files

@Suite final class OpeningTests {
    private var createdFiles: [URL] = []

    deinit {
        for url in createdFiles {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func temporaryCSV(_ contents: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("open-\(UUID().uuidString).csv")
        try contents.write(to: url, atomically: true, encoding: .utf8)
        createdFiles.append(url)
        return url
    }

    /// An app state that leaves the user's File > Open Recent list alone.
    private func makeAppState() -> AppState {
        let appState = AppState()
        appState.addsToRecentDocuments = false
        return appState
    }

    /// Waits for background loads to land on the main actor.
    private func waitUntil(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test func concurrentOpensOfSameFileShareOneTab() async throws {
        let url = try temporaryCSV("h\n1")
        let recentBefore = NSDocumentController.shared.recentDocumentURLs
        defer { #expect(NSDocumentController.shared.recentDocumentURLs == recentBefore) }
        let appState = makeAppState()
        appState.activeTab.document.updateCell(row: 0, column: 0, value: "keep") // not pristine

        appState.openExternalFile(at: url)
        appState.openExternalFile(at: url)
        try await waitUntil { appState.tabs.count > 1 }
        try await Task.sleep(for: .milliseconds(100))

        let showing = appState.tabs.filter { $0.document.fileURL?.standardizedFileURL == url.standardizedFileURL }
        #expect(appState.tabs.count == 2)
        #expect(showing.count == 1)
    }

    @Test func editsDuringReloadOfSameFileAreKeptInOneTab() async throws {
        let url = try temporaryCSV("h\nfrom disk")
        let appState = makeAppState()
        appState.openExternalFile(at: url)
        try await waitUntil { !appState.isOpeningFiles }
        let tab = appState.activeTab
        #expect(tab.document.fileURL != nil)

        // Reopen the file shown in the active tab, then edit before the reload lands.
        appState.safeLoadFile(at: url)
        #expect(appState.isOpeningFiles)
        tab.document.updateCell(row: 0, column: 0, value: "edited meanwhile")
        try await waitUntil { !appState.isOpeningFiles }

        #expect(appState.tabs.count == 1)
        #expect(appState.activeTab === tab)
        #expect(tab.document.cellValue(row: 0, column: 0) == "edited meanwhile")
    }

    @Test func everyTabChecksSaveAsDestination() async throws {
        let url = try temporaryCSV("h\n1")
        let appState = makeAppState()
        appState.newTab()
        appState.openExternalFile(at: url)
        try await waitUntil { appState.tabs.contains { $0.document.fileURL != nil } }
        appState.discardAllTabs()
        appState.newTab()

        #expect(appState.tabs.allSatisfy { $0.document.shouldSaveAs != nil })
        // No other tab shows this file, so the save proceeds without asking.
        let elsewhere = FileManager.default.temporaryDirectory.appendingPathComponent("other.csv")
        #expect(appState.activeTab.document.shouldSaveAs?(elsewhere) == true)
    }

    @Test func openingFileShownInAnotherTabSwitchesToIt() async throws {
        let url = try temporaryCSV("h\n1")
        let appState = makeAppState()
        appState.openExternalFile(at: url)
        try await waitUntil { appState.activeTab.document.fileURL != nil }

        appState.newTab()
        appState.safeLoadFile(at: url)
        #expect(appState.tabs.count == 2)
        #expect(appState.activeTabIndex == 0)
    }
}

// MARK: - Column Layout

@Suite struct ColumnLayoutTests {
    @Test func visibleColumnsIncludeOverscan() {
        let layout = SpreadsheetColumnLayout(widths: Array(repeating: 100, count: 50), count: 50, zoom: 1)
        let columns = layout.visibleColumns(in: CGRect(x: 1000, y: 0, width: 300, height: 100))
        #expect(columns == 8..<16)
    }

    @Test func autoFitMeasuresLongestValue() {
        let document = makeDocument("h\n" + (Array(repeating: "short", count: 2000) + ["a considerably longer value"]).joined(separator: "\n"))
        let fitted = TabState.autoFitWidth(for: 0, in: document)
        let short = makeDocument("h\nshort")
        #expect(fitted > TabState.autoFitWidth(for: 0, in: short))
    }
}
