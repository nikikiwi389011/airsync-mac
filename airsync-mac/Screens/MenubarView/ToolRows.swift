//
//  ToolRows.swift
//  airsync-mac
//
//  Round buttons in one row, or in two equally long ones if there are many. Which ones there are depends on the connection.
//

import SwiftUI

struct ToolRows: Layout {
    var spacing: CGFloat = 16
    var rowSpacing: CGFloat = 10
    var longestRow = 5

    private func rows(_ count: Int) -> [Range<Int>] {
        guard count > longestRow else { return [0..<count] }
        let first = (count + 1) / 2
        return [0..<first, first..<count]
    }

    private func size(_ row: Range<Int>, _ subviews: Subviews) -> CGSize {
        let sizes = subviews[row].map { $0.sizeThatFits(.unspecified) }
        return CGSize(width: sizes.map(\.width).reduce(0, +) + spacing * CGFloat(max(row.count - 1, 0)), height: sizes.map(\.height).max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = rows(subviews.count).map { size($0, subviews) }
        return CGSize(
            width: sizes.map(\.width).max() ?? 0, height: sizes.map(\.height).reduce(0, +) + rowSpacing * CGFloat(max(sizes.count - 1, 0))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(subviews.count) {
            let size = size(row, subviews)
            var x = bounds.midX - size.width / 2
            for subview in subviews[row] {
                subview.place(at: CGPoint(x: x, y: y + size.height / 2), anchor: .leading, proposal: .unspecified)
                x += subview.sizeThatFits(.unspecified).width + spacing
            }
            y += size.height + rowSpacing
        }
    }
}
