//
//  ContentView.swift
//  Panktira
//

import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @Bindable var appState: AppState

    var body: some View {
        VStack(spacing: 0) {
            // Tab bar
            tabBar
                .background(.regularMaterial)

            Divider()

            // Toolbar
            ToolbarView(tabState: appState.activeTab)
                .background(.regularMaterial)

            Divider()

            // Active tab content
            // A tab's grid is rebuilt when it becomes active or its document is replaced.
            // Everything it shows (scroll position, widths, auto-fit, selection, find)
            // lives in TabState, so switching back restores it.
            TabContentView(appState: appState, tabState: appState.activeTab)
                .id(TabContentID(tab: appState.activeTab.id, generation: appState.activeTab.contentGeneration))
        }
        .background(Color(nsColor: .controlBackgroundColor))
        .background(WindowCloseInterceptor(appState: appState))
        .background(KeyboardEventHandler(appState: appState))
        .navigationTitle(appState.activeTab.document.displayName)
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            handleDrop(providers)
        }
    }

    // MARK: - Tab Bar

    private var tabBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(Array(appState.tabs.enumerated()), id: \.element.id) { index, tab in
                    TabBarItem(
                        tab: tab,
                        isActive: index == appState.activeTabIndex,
                        onSelect: {
                            appState.switchToTab(at: index)
                        },
                        onClose: {
                            appState.closeTab(at: index)
                        }
                    )
                }

                // New tab button
                Button(action: { appState.newTab() }) {
                    Image(systemName: "plus")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("New Tab")
                .padding(.leading, 4)

                Spacer()
            }
            .padding(.horizontal, 4)
        }
        .frame(height: Self.barHeight)
    }

    /// Shared height of the tab bar and the toolbar beneath it.
    static let barHeight: CGFloat = 33

    // MARK: - Drop

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            if let url {
                DispatchQueue.main.async {
                    appState.openExternalFile(at: url)
                }
            }
        }
        return true
    }
}

/// Identity for the active tab's content view.
private struct TabContentID: Hashable {
    let tab: UUID
    let generation: Int
}

// MARK: - Tab Bar Item

private struct TabBarItem: View {
    @Bindable var tab: TabState
    let isActive: Bool
    let onSelect: () -> Void
    let onClose: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 4) {
            // Modified indicator
            if tab.document.isModified {
                Circle()
                    .fill(Color.secondary)
                    .frame(width: 6, height: 6)
            }

            Text(tab.tabDisplayName)
                .font(.system(size: 11))
                .lineLimit(1)
                .foregroundStyle(isActive ? .primary : .secondary)

            // Close button (visible on hover or when active)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovering || isActive ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(isActive ? Color(nsColor: .controlBackgroundColor) : Color.clear)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 5)
                .strokeBorder(isActive ? Color.gray.opacity(0.2) : Color.clear, lineWidth: 0.5)
        )
        .contentShape(Rectangle())
        .onTapGesture { onSelect() }
        .onHover { hovering in isHovering = hovering }
    }
}

// MARK: - Toolbar

/// Action buttons for the active tab, shown below the tab bar.
private struct ToolbarView: View {
    @Bindable var tabState: TabState

    var body: some View {
        HStack(spacing: 4) {
            ToolbarToggleButton(
                systemImage: "arrow.left.and.right.text.vertical",
                isOn: tabState.isAutoFitAllActive,
                help: tabState.isAutoFitAllActive
                    ? "Restore Column Widths — return every column to the width it had before fitting"
                    : "Fit All Columns — resize every column so its contents are visible without clipping"
            ) {
                tabState.commitEditIfNeeded()
                tabState.toggleAutoFitAllColumns()
            }

            Spacer()
        }
        .padding(.horizontal, 8)
        .frame(height: ContentView.barHeight)
    }
}

/// An icon button that shows a highlighted background while its toggle state is on,
/// and a light border while it is off.
private struct ToolbarToggleButton: View {
    let systemImage: String
    let isOn: Bool
    let help: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13))
                .foregroundStyle(isOn ? Color.accentColor : .secondary)
                .frame(width: 29, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 4)
                        .fill(isOn ? Color.accentColor.opacity(0.15) : (isHovering ? Color.gray.opacity(0.15) : Color.clear))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4)
                        .strokeBorder(isOn ? Color.clear : Color.gray.opacity(0.3), lineWidth: 0.5)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .overlay(ToolTipView(text: help))
    }
}

/// Shows an AppKit tooltip after the usual hover delay. Used instead of `.help` because
/// SwiftUI's tooltip can be reset by the hover-driven re-render of the button.
private struct ToolTipView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSView {
        let view = PassthroughView()
        view.toolTip = text
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.toolTip = text
    }

    /// Lets clicks reach the button underneath while still registering the tooltip area.
    private final class PassthroughView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// MARK: - Tab Content View

/// The content for a single tab — toolbar, formula bar, find panel, spreadsheet, status bar.
private struct TabContentView: View {
    @Bindable var appState: AppState
    @Bindable var tabState: TabState
    @State private var addressText = ""
    @State private var addressBeforeEditing = ""
    @State private var isEditingAddress = false

    var body: some View {
        VStack(spacing: 0) {
            // Formula bar
            formulaBar
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.regularMaterial)

            Divider()

            // Find & Replace toolbar
            if tabState.showFindPanel {
                FindReplaceContentView(tabState: tabState)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Spreadsheet
            SpreadsheetView(tabState: tabState)

            Divider()

            // Status bar
            statusBar
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(.regularMaterial)
        }
        .animation(.easeInOut(duration: 0.2), value: tabState.showFindPanel)
        .onChange(of: tabState.document.revision) { _, _ in
            // Keeps highlights and Find Next pointing at current cells after edits,
            // sorting, deletions, undo, and document replacement.
            tabState.refreshSearchIfNeeded()
        }
    }

    // MARK: - Formula Bar

    @FocusState private var formulaBarFocused: Bool
    @FocusState private var addressFieldFocused: Bool

    private func navigateToEnteredAddress() {
        if let position = tabState.selectCell(atAddress: addressText) {
            addressText = tabState.selectedCellAddress ?? ""
            addressBeforeEditing = addressText
            tabState.navigationRequest = CellNavigationRequest(position: position)
        } else {
            addressText = addressBeforeEditing
        }
        addressFieldFocused = false
        isEditingAddress = false
    }

    private var formulaBar: some View {
        HStack(spacing: 8) {
            if isEditingAddress {
                TextField("Cell", text: $addressText)
                    .textFieldStyle(.plain)
                    .font(.system(size: tabState.scaledBodyFontSize, weight: .medium, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .frame(width: 64)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.background, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.accentColor, lineWidth: 1)
                    )
                    .focused($addressFieldFocused)
                    .onSubmit { navigateToEnteredAddress() }
                    .onExitCommand {
                        addressText = addressBeforeEditing
                        addressFieldFocused = false
                        isEditingAddress = false
                    }
            } else {
                Text(addressText.isEmpty ? "—" : addressText)
                    .font(.system(size: tabState.scaledBodyFontSize, weight: .medium, design: .monospaced))
                    .foregroundStyle(addressText.isEmpty ? .tertiary : .primary)
                    .lineLimit(1)
                    .frame(width: 64)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.background, in: RoundedRectangle(cornerRadius: 4))
                    .overlay(
                        RoundedRectangle(cornerRadius: 4)
                            .strokeBorder(Color.gray.opacity(0.25), lineWidth: 0.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tabState.commitEditIfNeeded()
                        isEditingAddress = true
                        DispatchQueue.main.async {
                            addressFieldFocused = true
                        }
                    }
            }

            Divider()
                .frame(height: 18)

            if tabState.isEditing {
                TextField("", text: $tabState.editText)
                    .textFieldStyle(.plain)
                    .font(.system(size: tabState.scaledBodyFontSize))
                    .focused($formulaBarFocused)
                    .onSubmit {
                        tabState.commitEdit()
                    }
                    .onExitCommand {
                        tabState.cancelEdit()
                    }
            } else if tabState.selection != nil {
                Text(tabState.selectedCellValue)
                    .font(.system(size: tabState.scaledBodyFontSize))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        tabState.beginEditing()
                    }
            } else {
                Text("No cell selected")
                    .font(.system(size: tabState.scaledBodyFontSize))
                    .foregroundStyle(.tertiary)
            }

            Spacer()
        }
        .onAppear {
            addressText = tabState.selectedCellAddress ?? ""
            addressBeforeEditing = addressText
        }
        .onChange(of: tabState.selectedCellAddress) { _, address in
            // A selection change always wins over an unfinished address edit.
            addressFieldFocused = false
            isEditingAddress = false
            addressText = address ?? ""
            addressBeforeEditing = addressText
        }
        .onChange(of: addressFieldFocused) { _, focused in
            if focused {
                addressBeforeEditing = tabState.selectedCellAddress ?? ""
                addressText = addressBeforeEditing
            } else {
                isEditingAddress = false
            }
        }
        .onChange(of: tabState.isEditing) { _, editing in
            if editing {
                formulaBarFocused = true
            }
        }
    }

    // MARK: - Status Bar

    private var statusBar: some View {
        HStack {
            Image(systemName: "tablecells")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("\(tabState.document.rowCount) rows × \(tabState.document.columnCount) columns")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer()

            Button {
                tabState.zoomOut()
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(!tabState.canZoomOut)
            .help("Zoom Out (⌘-)")

            Text(tabState.zoomPercentageText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(minWidth: 40, alignment: .center)

            Button {
                tabState.zoomIn()
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .font(.caption)
            }
            .buttonStyle(.borderless)
            .disabled(!tabState.canZoomIn)
            .help("Zoom In (⌘+)")
        }
    }
}

// MARK: - Window Close Interceptor

private struct WindowCloseInterceptor: NSViewRepresentable {
    let appState: AppState

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            context.coordinator.install(on: window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(appState: appState)
    }

    final class Coordinator: NSObject, NSWindowDelegate {
        let appState: AppState
        private weak var originalDelegate: NSWindowDelegate?

        init(appState: AppState) {
            self.appState = appState
        }

        func install(on window: NSWindow) {
            originalDelegate = window.delegate
            window.delegate = self
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            appState.confirmClosingAllTabs()
        }

        func windowWillClose(_ notification: Notification) {
            // The user has already chosen what to do with every tab. Clearing them now
            // keeps quit, which follows closing the only window, from asking again.
            appState.discardAllTabs()
            originalDelegate?.windowWillClose?(notification)
        }
    }
}

// MARK: - Keyboard Event Handler

private struct KeyboardEventHandler: NSViewRepresentable {
    let appState: AppState

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.start(appState: appState)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject {
        private var monitor: Any?
        private weak var appState: AppState?

        @objc private func updateTextFocus(_ notification: Notification) {
            let window = NSApp.keyWindow
                ?? (notification.object as? NSWindow)
                ?? (notification.object as? NSView)?.window
            if notification.name == NSText.didEndEditingNotification
                || notification.name == NSControl.textDidEndEditingNotification {
                // End-editing notifications can precede the responder handoff.
                Task { @MainActor [weak self, weak window] in
                    let currentWindow = NSApp.keyWindow ?? window
                    self?.appState?.updateTextInputFocus(AppState.isTextInputResponder(currentWindow?.firstResponder))
                }
            } else {
                appState?.updateTextInputFocus(AppState.isTextInputResponder(window?.firstResponder))
            }
        }

        func start(appState: AppState) {
            self.appState = appState
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateTextFocus(_:)),
                name: NSWindow.didUpdateNotification, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateTextFocus(_:)),
                name: NSText.didBeginEditingNotification, object: nil
            )
            NotificationCenter.default.addObserver(
                self, selector: #selector(updateTextFocus(_:)),
                name: NSText.didEndEditingNotification, object: nil
            )
            for name in [NSControl.textDidBeginEditingNotification,
                         NSControl.textDidEndEditingNotification,
                         NSTextView.didChangeSelectionNotification] {
                NotificationCenter.default.addObserver(
                    self, selector: #selector(updateTextFocus(_:)), name: name, object: nil
                )
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                let tabState = appState.activeTab
                appState.updateTextInputFocus(AppState.isTextInputResponder(event.window?.firstResponder))

                if let responder = event.window?.firstResponder,
                   responder is NSTextView || responder is NSTextField {
                    if event.keyCode == 53 && tabState.isEditing {
                        tabState.cancelEdit()
                        event.window?.makeFirstResponder(event.window?.contentView)
                        return nil
                    }
                    return event
                }

                let modifiers = event.modifierFlags
                let shiftHeld = modifiers.contains(.shift)
                let commandModifiers: NSEvent.ModifierFlags = [.command, .control, .option]

                // Let other modified arrows reach SwiftUI's menu key equivalents.
                // This includes the Control-Option shortcuts for moving rows and columns.
                if !modifiers.intersection(commandModifiers).isEmpty {
                    return event
                }

                switch event.keyCode {
                case 126: // Up arrow
                    guard !tabState.isEditing else { return event }
                    if shiftHeld {
                        tabState.extendSelectionUp()
                        tabState.revealSelection(extending: true)
                    } else {
                        tabState.moveSelectionUp()
                        tabState.revealSelection()
                    }
                    return nil
                case 125: // Down arrow
                    guard !tabState.isEditing else { return event }
                    if shiftHeld {
                        tabState.extendSelectionDown()
                        tabState.revealSelection(extending: true)
                    } else {
                        tabState.moveSelectionDown()
                        tabState.revealSelection()
                    }
                    return nil
                case 123: // Left arrow
                    guard !tabState.isEditing else { return event }
                    if shiftHeld {
                        tabState.extendSelectionLeft()
                        tabState.revealSelection(extending: true)
                    } else {
                        tabState.moveSelectionLeft()
                        tabState.revealSelection()
                    }
                    return nil
                case 124: // Right arrow
                    guard !tabState.isEditing else { return event }
                    if shiftHeld {
                        tabState.extendSelectionRight()
                        tabState.revealSelection(extending: true)
                    } else {
                        tabState.moveSelectionRight()
                        tabState.revealSelection()
                    }
                    return nil
                case 36: // Return
                    if tabState.isEditing {
                        tabState.commitEdit()
                    } else {
                        tabState.beginEditing()
                    }
                    return nil
                case 53: // Escape
                    if tabState.isEditing {
                        tabState.cancelEdit()
                        return nil
                    }
                    // Collapse multi-cell selection to anchor
                    if let sel = tabState.selection, !sel.isSingleCell {
                        tabState.extraSelections.removeAll()
                        tabState.selection = .single(row: sel.anchorRow, column: sel.anchorColumn)
                        return nil
                    }
                    // Clear extra selections if any
                    if !tabState.extraSelections.isEmpty {
                        tabState.extraSelections.removeAll()
                        return nil
                    }
                    return event
                default:
                    return event
                }
            }
        }

        func stop() {
            NotificationCenter.default.removeObserver(self)
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }
    }
}

#Preview {
    ContentView(appState: AppState())
}
