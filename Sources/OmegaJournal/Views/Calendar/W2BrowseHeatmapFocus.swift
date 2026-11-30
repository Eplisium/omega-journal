import SwiftUI
import Observation

// MARK: - Heatmap hover / selection state

/// Hover and selection for `HeatmapView`, kept out of the grid's own state:
/// only the views that READ it (highlight overlay, detail strip) re-render
/// when the pointer moves. Before, `@State hoveredDate` on the heatmap
/// re-ran its body and every one of ~180 cells on each mouse move.
@MainActor
@Observable
final class W2BrowseHeatmapFocus {
    var hovered: Date?
    var selected: Date?
    /// Perf seam: how often the heatmap grid's `body` ran. Not observed, so
    /// bumping it from `body` never schedules another render. Tests inject a
    /// focus and assert hover changes leave it unchanged.
    @ObservationIgnored var gridBodyEvaluations = 0

    init(hovered: Date? = nil, selected: Date? = nil) {
        self.hovered = hovered
        self.selected = selected
    }

    /// The day the detail strip describes: hover wins, then the selection.
    var shown: Date? { hovered ?? selected }

    struct Item: Equatable {
        let date: Date
        let isHover: Bool
    }

    /// Cells drawn enlarged above the grid: the selection, then the hover
    /// (once — hovering the selected day shows it at hover size).
    var highlighted: [Item] {
        var items: [Item] = []
        if let selected, selected != hovered { items.append(Item(date: selected, isHover: false)) }
        if let hovered { items.append(Item(date: hovered, isHover: true)) }
        return items
    }

    /// Pointer entered/left a cell. Leaving only clears the hover when it
    /// still belongs to that cell (enter-next can arrive before exit-previous).
    func hover(_ date: Date, inside: Bool) {
        if inside {
            if hovered != date { hovered = date }
        } else if hovered == date {
            hovered = nil
        }
    }
}

/// Grid coordinates of each day cell (week column, weekday row).
enum W2BrowseHeatmapLayout {
    struct Slot: Equatable {
        let week: Int
        let day: Int
    }

    static func slots(_ weeks: [[Date?]]) -> [Date: Slot] {
        var out: [Date: Slot] = [:]
        for (w, days) in weeks.enumerated() {
            for (d, date) in days.enumerated() {
                if let date { out[date] = Slot(week: w, day: d) }
            }
        }
        return out
    }
}

/// Reads an observable in ITS OWN body, so changes re-render only this
/// wrapper's content — not the parent that built it.
struct W2BrowseFocusReader<Content: View>: View {
    let focus: W2BrowseHeatmapFocus
    @ViewBuilder let content: (W2BrowseHeatmapFocus) -> Content

    var body: some View { content(focus) }
}
