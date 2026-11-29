import SwiftUI

enum TrayArrangement: String, CaseIterable {
    case packed = "Packed rows"
    case filmstrip = "Latest + filmstrip"
}

struct PackedTrayRow {
    var columns: [[Int]]
    var height: CGFloat

    // Fill a row left-to-right, then tuck shorter captures under its shortest column.
    static func make(_ sizes: [CGSize], width: CGFloat = 242, gap: CGFloat = 6) -> [Self] {
        var rows: [Self] = []
        var i = 0
        while i < sizes.count {
            var columns = [[i]]
            var heights = [sizes[i].height]
            var widths = [sizes[i].width]
            var used = sizes[i].width
            i += 1
            while i < sizes.count {
                let size = sizes[i]
                if used + gap + size.width <= width {
                    columns.append([i])
                    widths.append(size.width)
                    heights.append(size.height)
                    used += gap + size.width
                } else if let slot = heights.indices.min(by: { heights[$0] < heights[$1] }),
                          heights[slot] + gap + size.height <= heights.max()!,
                          used + max(0, size.width - widths[slot]) <= width {
                    columns[slot].append(i)
                    used += max(0, size.width - widths[slot])
                    widths[slot] = max(widths[slot], size.width)
                    heights[slot] += gap + size.height
                } else { break }
                i += 1
            }
            rows.append(Self(columns: columns, height: heights.max()!))
        }
        return rows
    }
}

struct TrayScrollOffset: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// Grow to the content, with a user-adjustable cap that always fits the display.
enum TraySizing {
    static func height(content: CGFloat, available: CGFloat, fraction: Double) -> CGFloat {
        let safeFraction = fraction.isFinite ? min(1, max(0.25, fraction)) : 0.8
        return max(0, min(content, max(0, available) * safeFraction))
    }
}
