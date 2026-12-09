# Panktira

A lightweight, native macOS CSV editor built with SwiftUI.

## Features

- **Spreadsheet-style editing** — click to select, double-click or press Return to edit cells inline
- **Tabs** — open multiple CSV files in a single window (Cmd+T for new tab)
- **Find & Replace** — search across all cells with options for match mode (contains, whole word, entire cell, starts with, ends with), case sensitivity, and wrap-around
- **Row & column operations** — insert, delete, move, and reorder rows and columns via the Table menu
- **Copy, cut & paste** — cells and ranges, including disjoint selections that share rows or columns
- **Undo / Redo** — snapshot-based undo history (last 100 changes)
- **Zoom** — scale the spreadsheet from 50% to 200% (Cmd+/Cmd-)
- **Resizable columns** — drag column borders to resize; double-click to auto-fit
- **Drag & drop** — drop a `.csv` file onto the window to open it
- **Recent documents** — File > Open Recent menu integration
- **RFC 4180 CSV parsing** — handles quoted fields, embedded commas, embedded newlines, and escaped quotes

## Requirements

- macOS 26.1+
- Xcode 26+

## Building

Open `Panktira.xcodeproj` in Xcode and build (Cmd+B).

## Testing

Unit tests use Swift Testing and live in `PanktiraTests`. Run them with Cmd+U, or:

```sh
xcodebuild test -project Panktira.xcodeproj -scheme Panktira
```
