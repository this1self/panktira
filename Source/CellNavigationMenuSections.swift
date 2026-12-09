import SwiftUI

/// All Command-arrow equivalents live here. Text controls retain their native
/// cursor/selection equivalents while any field editor has focus.
struct CellNavigationMenuSections: View {
    @Bindable var appState: AppState

    var body: some View {
        // Register the more specific equivalents first: AppKit can match an
        // unshifted arrow equivalent before its Command-Shift counterpart.
        Section("Cell Selection") {
            Button("Select to Last Column") {
                appState.navigateCells(to: .lastColumn, extending: true)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.rightArrow, modifiers: [.command, .shift]) : nil)

            Button("Select to First Column") {
                appState.navigateCells(to: .firstColumn, extending: true)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.leftArrow, modifiers: [.command, .shift]) : nil)

            Button("Select to Last Row") {
                appState.navigateCells(to: .lastRow, extending: true)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.downArrow, modifiers: [.command, .shift]) : nil)
            .disabled(appState.activeTab.document.rowCount == 0)

            Button("Select to First Row") {
                appState.navigateCells(to: .firstRow, extending: true)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.upArrow, modifiers: [.command, .shift]) : nil)
        }
        .disabled(!appState.canNavigateCells)

        // Each Section draws its own separator in a menu, so no Divider between them.
        Section("Cell Navigation") {
            Button("Jump to Last Column") {
                appState.navigateCells(to: .lastColumn)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.rightArrow, modifiers: .command) : nil)

            Button("Jump to First Column") {
                appState.navigateCells(to: .firstColumn)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.leftArrow, modifiers: .command) : nil)

            Button("Jump to Last Row") {
                appState.navigateCells(to: .lastRow)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.downArrow, modifiers: .command) : nil)
            .disabled(appState.activeTab.document.rowCount == 0)

            Button("Jump to First Row") {
                appState.navigateCells(to: .firstRow)
            }
            .keyboardShortcut(appState.canNavigateCells
                ? KeyboardShortcut(.upArrow, modifiers: .command) : nil)
        }
        .disabled(!appState.canNavigateCells)

    }
}
