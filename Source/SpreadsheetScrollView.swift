import SwiftUI
import AppKit

/// Prefix positions are shared by navigation, sizing, and the resize guide.
struct SpreadsheetColumnLayout: Equatable {
    let widths: [CGFloat]
    let origins: [CGFloat]
    let totalWidth: CGFloat

    init(widths: [CGFloat], count: Int, zoom: CGFloat) {
        var scaled: [CGFloat] = []
        var positions: [CGFloat] = []
        var x: CGFloat = 0
        for column in 0..<count {
            let width = (column < widths.count ? widths[column] : TabState.defaultColumnWidth) * zoom
            scaled.append(width)
            positions.append(x)
            x += width
        }
        self.widths = scaled
        origins = positions
        totalWidth = x
    }

    /// Columns intersecting `rect`, plus a small overscan on each side.
    func visibleColumns(in rect: CGRect, overscan: Int = 2) -> Range<Int> {
        guard !origins.isEmpty else { return 0..<0 }
        let first = column(at: rect.minX)
        let last = column(at: rect.maxX)
        return max(0, first - overscan)..<min(origins.count, last + 1 + overscan)
    }

    /// Binary search for the column containing `x`, clamped to the valid range.
    private func column(at x: CGFloat) -> Int {
        var low = 0
        var high = origins.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if origins[mid] <= x { low = mid } else { high = mid - 1 }
        }
        return low
    }
}

/// The rows and columns the grid draws. Only the cell and row-number content read it,
/// so scrolling re-renders those panes without re-evaluating SpreadsheetView's body.
@MainActor
@Observable
final class SpreadsheetVisibleRange {
    var rows: Range<Int> = 0..<0
    var columns: Range<Int> = 0..<0

    func update(rows: Range<Int>, columns: Range<Int>) {
        if self.rows != rows { self.rows = rows }
        if self.columns != columns { self.columns = columns }
    }
}

final class SpreadsheetColumnLayoutCache {
    private var widths: [CGFloat] = []
    private var count = -1
    private var zoom: CGFloat = 0
    private var value = SpreadsheetColumnLayout(widths: [], count: 0, zoom: 1)

    func layout(widths: [CGFloat], count: Int, zoom: CGFloat) -> SpreadsheetColumnLayout {
        if self.widths != widths || self.count != count || self.zoom != zoom {
            self.widths = widths
            self.count = count
            self.zoom = zoom
            value = SpreadsheetColumnLayout(widths: widths, count: count, zoom: zoom)
        }
        return value
    }
}

@MainActor
protocol SpreadsheetScrollSurface: AnyObject {
    var viewportRect: CGRect { get }
    func scroll(to point: CGPoint)
}

/// Owns pending navigation until native layout is ready. Restoration always runs
/// before the newest explicit request, and never runs again after it.
@MainActor
final class SpreadsheetViewport {
    weak var surface: (any SpreadsheetScrollSurface)?
    var visibleRect: CGRect = .zero
    var columns = SpreadsheetColumnLayout(widths: [], count: 0, zoom: 1)
    var rowHeight: CGFloat = 30
    var rowCount = 0
    var restoreOffset: CGPoint = .zero
    private var restored = false
    private var pendingRequest: CellNavigationRequest?

    func request(_ request: CellNavigationRequest) {
        pendingRequest = request
        applyPending()
    }

    /// A request that is out of range may target rows or columns that the next
    /// `configure` will add, so it stays pending until `dropInvalid` is set.
    func applyPending(dropInvalid: Bool = false) {
        guard let surface, surface.viewportRect.width > 0, surface.viewportRect.height > 0 else { return }
        if !restored {
            restored = true
            surface.scroll(to: restoreOffset)
        }
        guard let request = pendingRequest else { return }
        let cell = request.position
        guard columns.origins.indices.contains(cell.column),
              cell.row >= -1, cell.row < rowCount else {
            if dropInvalid { pendingRequest = nil }
            return
        }
        pendingRequest = nil
        let rect = surface.viewportRect
        let frame = CGRect(
            x: columns.origins[cell.column], y: CGFloat(max(0, cell.row)) * rowHeight,
            width: columns.widths[cell.column], height: rowHeight
        )
        let target = CellScrollLayout.targetOffset(
            cellFrame: frame, visibleRect: rect, pinnedHeaderHeight: 0,
            bottomClearance: request.bottomClearance, isHeader: cell.row == -1, axes: request.axes
        )
        if abs(target.x - rect.minX) > 0.5 || abs(target.y - rect.minY) > 0.5 {
            surface.scroll(to: target)
        }
    }
}

/// Scroll chrome is synchronized in AppKit's bounds notification, before display.
/// No horizontal offset is published into the SwiftUI grid.
struct SpreadsheetScrollView<Cells: View, Header: View, Gutter: View, Corner: View>: NSViewRepresentable {
    let cells: Cells
    let header: Header
    let gutter: Gutter
    let corner: Corner
    let columns: SpreadsheetColumnLayout
    let rowCount: Int
    let rowHeight: CGFloat
    let gutterWidth: CGFloat
    let guideX: CGFloat?
    let savedOffset: CGPoint
    let viewport: SpreadsheetViewport
    let visibleRange: SpreadsheetVisibleRange

    func makeCoordinator() -> Coordinator { Coordinator(range: visibleRange) }

    func makeNSView(context: Context) -> SpreadsheetNativeScrollView<Cells, Header, Gutter, Corner> {
        let view = SpreadsheetNativeScrollView(cells: cells, header: header, gutter: gutter, corner: corner)
        viewport.restoreOffset = savedOffset
        viewport.surface = view
        view.onLayoutReady = { [weak viewport] in viewport?.applyPending() }
        let coordinator = context.coordinator
        view.onBoundsChange = { [weak viewport, weak coordinator] rect, isLayingOut in
            viewport?.visibleRect = rect
            coordinator?.update(rect: rect, deferred: isLayingOut)
        }
        configure(view, coordinator: coordinator)
        return view
    }

    func updateNSView(_ view: SpreadsheetNativeScrollView<Cells, Header, Gutter, Corner>, context: Context) {
        view.cellsHost.rootView = cells
        view.headerHost.rootView = header
        view.gutterHost.rootView = gutter
        view.cornerHost.rootView = corner
        configure(view, coordinator: context.coordinator)
    }

    private func configure(_ view: SpreadsheetNativeScrollView<Cells, Header, Gutter, Corner>, coordinator: Coordinator) {
        // Bounds changes triggered from here happen inside a SwiftUI update, where
        // the visible range must not be published synchronously.
        coordinator.isInViewUpdate = true
        defer { coordinator.isInViewUpdate = false }
        viewport.columns = columns
        viewport.rowCount = rowCount
        viewport.rowHeight = rowHeight
        coordinator.columns = columns
        coordinator.rowCount = rowCount
        coordinator.rowHeight = rowHeight
        view.configure(
            documentSize: CGSize(width: columns.totalWidth + 20, height: CGFloat(rowCount) * rowHeight + 20),
            headerHeight: 2 * rowHeight, gutterWidth: gutterWidth, guideX: guideX
        )
        // Row and column counts may have changed without the viewport moving.
        coordinator.update(rect: view.viewportRect, deferred: true)
        // Geometry is current now, so a request that still doesn't fit is invalid.
        viewport.applyPending(dropInvalid: true)
    }

    static func dismantleNSView(_ view: SpreadsheetNativeScrollView<Cells, Header, Gutter, Corner>, coordinator: Coordinator) {
        coordinator.task?.cancel()
        view.stop()
    }

    @MainActor
    final class Coordinator {
        let range: SpreadsheetVisibleRange
        var columns = SpreadsheetColumnLayout(widths: [], count: 0, zoom: 1)
        var rowCount = 0
        var rowHeight: CGFloat = 30
        var isInViewUpdate = false
        var task: Task<Void, Never>?

        init(range: SpreadsheetVisibleRange) { self.range = range }

        func update(rect: CGRect, deferred: Bool) {
            guard rect.width > 0, rect.height > 0 else { return }
            let rows = CellScrollLayout.visibleRows(in: rect, rowCount: rowCount, cellHeight: rowHeight)
            let visibleColumns = columns.visibleColumns(in: rect)
            task?.cancel()
            task = nil
            if deferred || isInViewUpdate {
                // Do not publish SwiftUI state from inside an AppKit layout or SwiftUI update.
                let range = range
                task = Task { @MainActor in
                    guard !Task.isCancelled else { return }
                    range.update(rows: rows, columns: visibleColumns)
                }
            } else {
                // Scrolling and navigation publish immediately, so the new rows render
                // in the same frame the viewport moves.
                range.update(rows: rows, columns: visibleColumns)
            }
        }
    }
}

private final class SpreadsheetFrozenClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect { proposedBounds }
}

private final class SpreadsheetGuideView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        bounds.fill()
    }
}

/// A single scrolling surface with separate clipped header and row-number panes.
final class SpreadsheetNativeScrollView<Cells: View, Header: View, Gutter: View, Corner: View>: NSView, SpreadsheetScrollSurface {
    let scrollView = NSScrollView()
    let headerClip: NSClipView = SpreadsheetFrozenClipView()
    let gutterClip: NSClipView = SpreadsheetFrozenClipView()
    let cellsHost: NSHostingView<Cells>
    let headerHost: NSHostingView<Header>
    let gutterHost: NSHostingView<Gutter>
    let cornerHost: NSHostingView<Corner>
    private let guide = SpreadsheetGuideView()
    private var documentSize: CGSize = .zero
    private var headerHeight: CGFloat = 0
    private var gutterWidth: CGFloat = 0
    private var guideX: CGFloat?
    private var isLayingOut = false
    /// Called with the visible rect and whether the change happened during `layout()`.
    var onBoundsChange: ((CGRect, Bool) -> Void)?
    var onLayoutReady: (() -> Void)?

    override var isFlipped: Bool { true }
    var viewportRect: CGRect { scrollView.contentView.bounds }

    init(cells: Cells, header: Header, gutter: Gutter, corner: Corner) {
        cellsHost = NSHostingView(rootView: cells)
        headerHost = NSHostingView(rootView: header)
        gutterHost = NSHostingView(rootView: gutter)
        cornerHost = NSHostingView(rootView: corner)
        super.init(frame: .zero)
        for host in [cellsHost as NSView, headerHost, gutterHost, cornerHost] {
            host.translatesAutoresizingMaskIntoConstraints = true
        }
        cellsHost.sizingOptions = []
        headerHost.sizingOptions = []
        gutterHost.sizingOptions = []
        cornerHost.sizingOptions = []
        scrollView.borderType = .noBorder
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.usesPredominantAxisScrolling = false
        scrollView.backgroundColor = .controlBackgroundColor
        scrollView.documentView = cellsHost
        headerClip.drawsBackground = true
        headerClip.backgroundColor = .controlBackgroundColor
        headerClip.documentView = headerHost
        gutterClip.drawsBackground = true
        gutterClip.backgroundColor = .controlBackgroundColor
        gutterClip.documentView = gutterHost
        addSubview(scrollView)
        addSubview(headerClip)
        addSubview(gutterClip)
        addSubview(cornerHost)
        addSubview(guide)
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(boundsChanged(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
    }

    required init?(coder: NSCoder) { nil }

    func configure(documentSize: CGSize, headerHeight: CGFloat, gutterWidth: CGFloat, guideX: CGFloat?) {
        let geometryChanged = documentSize != self.documentSize
            || headerHeight != self.headerHeight
            || gutterWidth != self.gutterWidth
        let guideChanged = guideX != self.guideX
        self.documentSize = documentSize
        self.headerHeight = headerHeight
        self.gutterWidth = gutterWidth
        self.guideX = guideX
        if geometryChanged {
            cellsHost.frame = CGRect(origin: .zero, size: documentSize)
            headerHost.frame = CGRect(x: 0, y: 0, width: documentSize.width, height: headerHeight)
            gutterHost.frame = CGRect(x: 0, y: 0, width: gutterWidth, height: documentSize.height)
            // Most SwiftUI updates (selection, edits) leave geometry alone and skip relayout.
            needsLayout = true
        } else if guideChanged {
            synchronizeChrome()
        }
    }

    override func layout() {
        isLayingOut = true
        defer { isLayingOut = false }
        super.layout()
        scrollView.frame = CGRect(
            x: gutterWidth, y: headerHeight,
            width: max(0, bounds.width - gutterWidth), height: max(0, bounds.height - headerHeight)
        )
        scrollView.tile()
        let clip = scrollView.contentView.frame
        headerClip.frame = CGRect(x: gutterWidth + clip.minX, y: 0, width: clip.width, height: headerHeight)
        gutterClip.frame = CGRect(x: 0, y: headerHeight + clip.minY, width: gutterWidth, height: clip.height)
        cornerHost.frame = CGRect(x: 0, y: 0, width: gutterWidth, height: headerHeight)
        synchronizeChrome()
        onLayoutReady?()
    }

    @objc private func boundsChanged(_ notification: Notification) { synchronizeChrome() }

    private func synchronizeChrome() {
        let rect = viewportRect
        // Set signed bounds directly, including rubber-band offsets, in the same
        // notification as the data clip. There is no SwiftUI state round trip.
        headerClip.setBoundsOrigin(CGPoint(x: rect.minX, y: 0))
        gutterClip.setBoundsOrigin(CGPoint(x: 0, y: rect.minY))
        if let guideX {
            let x = headerClip.frame.minX + guideX - rect.minX
            guide.isHidden = x < headerClip.frame.minX || x > headerClip.frame.maxX
            guide.frame = CGRect(x: x, y: 0, width: 1.5, height: headerHeight + gutterClip.frame.height)
        } else {
            guide.isHidden = true
        }
        onBoundsChange?(rect, isLayingOut)
    }

    func scroll(to point: CGPoint) {
        let rect = viewportRect
        let target = CGPoint(
            x: min(max(0, point.x), max(0, documentSize.width - rect.width)),
            y: min(max(0, point.y), max(0, documentSize.height - rect.height))
        )
        scrollView.contentView.scroll(to: target)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        synchronizeChrome()
    }

    func stop() {
        NotificationCenter.default.removeObserver(self)
        onBoundsChange = nil
        onLayoutReady = nil
    }
}
