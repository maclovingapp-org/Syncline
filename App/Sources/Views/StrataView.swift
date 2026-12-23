import SwiftUI
import SynclineCore

/// The task as two columns of rock layers, one layer per top-level folder, left and right, joined across a
/// seam. A layer's thickness follows how many files that side holds. Where the two sides differ, the layers
/// don't line up and the changes show as coloured stretches inside the layer, in the same colours as the
/// preview list: sandstone copy, ochre replace, slate delete, pale slate move, ironstone conflict.
struct StrataView: View {
    let model: StrataModel?
    let leftTitle: String
    let rightTitle: String
    var placeholder = "Preview to see how the two folders compare."
    /// Small windows: a shorter stack and a one-line legend.
    var compact = false

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            HStack {
                columnTitle("Left", leftTitle)
                Spacer(minLength: Space.xl)
                columnTitle("Right", rightTitle).multilineTextAlignment(.trailing)
            }
            if let model, !model.layers.isEmpty {
                StrataCanvas(model: model, maxHeight: compact ? 76 : 168)
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel(model.isPreview ? "Strata of the preview" : "Strata after the last run")
                    .accessibilityChildren {
                        ForEach(model.layers) { layer in Text(layer.accessibilityDescription) }
                    }
                legend(isPreview: model.isPreview)
            } else {
                ZStack {
                    EmptyStrata(compact: compact)
                    Text(placeholder).font(TypeScale.small).foregroundStyle(Palette.ink2)
                        .padding(.horizontal, Space.m).padding(.vertical, Space.xs)
                        .background(Palette.ground, in: RoundedRectangle(cornerRadius: Radius.small))
                }
            }
        }
    }

    private func columnTitle(_ side: String, _ name: String) -> some View {
        VStack(alignment: side == "Left" ? .leading : .trailing, spacing: 0) {
            Text(side).font(TypeScale.caption).foregroundStyle(Palette.ink3)
            Text(name).font(TypeScale.label).foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }

    private func legend(isPreview: Bool) -> some View {
        HStack(spacing: Space.m) {
            if isPreview {
                ForEach([PlanOperation.copy, .replace, .delete, .move, .conflict], id: \.self) { operation in
                    swatch(Band.of(operation), operation.title)
                }
            }
            swatch(Band.same, "In step")
            Spacer()
            if !compact {
                Text("Thickness: number of files").font(TypeScale.caption).foregroundStyle(Palette.ink3)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func swatch(_ band: Band, _ title: String) -> some View {
        HStack(spacing: Space.xs) {
            RoundedRectangle(cornerRadius: 1).fill(band.fill)
                .overlay(RoundedRectangle(cornerRadius: 1).strokeBorder(band.edge))
                .frame(width: 14, height: 8)
            Text(title).font(TypeScale.caption).foregroundStyle(Palette.ink2)
        }
    }
}

/// The empty state: faint strata with nothing measured yet.
struct EmptyStrata: View {
    var compact = false

    var body: some View {
        GeometryReader { proxy in
            let seam: CGFloat = 28
            let column = (proxy.size.width - seam) / 2
            VStack(spacing: 3) {
                ForEach(0..<5, id: \.self) { index in
                    HStack(spacing: seam) {
                        Rectangle().fill(Band.same.fill.opacity(0.55)).frame(width: column)
                        Rectangle().fill(Band.same.fill.opacity(0.55)).frame(width: column)
                    }
                    .frame(height: [22, 12, 30, 16, 20][index])
                }
            }
        }
        .frame(height: compact ? 60 : 112)
        .clipped()
        .accessibilityHidden(true)
    }
}

struct StrataCanvas: View {
    let model: StrataModel
    var maxHeight: CGFloat = 168

    private let seam: CGFloat = 36
    private let gap: CGFloat = 3
    private let labelFont = TypeScale.nsFont(11, .medium)

    var body: some View {
        Canvas { context, size in
            draw(&context, size: size)
        }
        .frame(height: height)
    }

    /// As tall as the layers need, up to `maxHeight`.
    private var height: CGFloat {
        let left = model.layers.map { thickness($0.leftFiles) }.reduce(0, +)
        let right = model.layers.map { thickness($0.rightFiles) }.reduce(0, +)
        let natural = max(left, right) + gap * CGFloat(max(0, model.layers.count - 1))
        return min(maxHeight, max(24, natural))
    }

    private func thickness(_ files: Int) -> CGFloat {
        files == 0 ? 0 : 5 + 7 * log2(CGFloat(files) + 1)
    }

    private func draw(_ context: inout GraphicsContext, size: CGSize) {
        let layers = model.layers
        let column = (size.width - seam) / 2
        let rawLeft = layers.map { thickness($0.leftFiles) }
        let rawRight = layers.map { thickness($0.rightFiles) }
        let tallest = max(rawLeft.reduce(0, +), rawRight.reduce(0, +)) + gap * CGFloat(layers.count - 1)
        let scale = tallest > 0 ? size.height / tallest : 1

        var yLeft: CGFloat = 0
        var yRight: CGFloat = 0
        for (index, layer) in layers.enumerated() {
            let hl = rawLeft[index] * scale
            let hr = rawRight[index] * scale
            let leftRect = CGRect(x: 0, y: yLeft, width: column, height: max(hl, 1))
            let rightRect = CGRect(x: column + seam, y: yRight, width: column, height: max(hr, 1))

            // The fold across the seam joining the two sides of the layer.
            var fold = Path()
            fold.move(to: CGPoint(x: column, y: yLeft))
            fold.addCurve(to: CGPoint(x: column + seam, y: yRight),
                          control1: CGPoint(x: column + seam * 0.5, y: yLeft), control2: CGPoint(x: column + seam * 0.5, y: yRight))
            fold.addLine(to: CGPoint(x: column + seam, y: yRight + max(hr, 1)))
            fold.addCurve(to: CGPoint(x: column, y: yLeft + max(hl, 1)),
                          control1: CGPoint(x: column + seam * 0.5, y: yRight + max(hr, 1)),
                          control2: CGPoint(x: column + seam * 0.5, y: yLeft + max(hl, 1)))
            fold.closeSubpath()
            context.fill(fold, with: .color(Band.same.fill.opacity(layer.isInStep ? 0.9 : 0.45)))

            if hl > 0 { drawLayer(&context, rect: leftRect, files: layer.leftFiles, changes: layer.leftChanges, alignTrailing: true) }
            else { drawMissing(&context, at: CGPoint(x: 0, y: yLeft), width: column) }
            if hr > 0 { drawLayer(&context, rect: rightRect, files: layer.rightFiles, changes: layer.rightChanges, alignTrailing: false) }
            else { drawMissing(&context, at: CGPoint(x: column + seam, y: yRight), width: column) }

            // Names and counts.
            if hl >= 13 {
                label(&context, layer.name, in: leftRect, color: textColor(leftRect, changes: layer.leftChanges, files: layer.leftFiles, leading: true), leading: true)
            }
            if hr >= 13 {
                label(&context, "\(layer.rightFiles.formatted())", in: rightRect, color: textColor(rightRect, changes: layer.rightChanges, files: layer.rightFiles, leading: false), leading: false)
            }

            yLeft += hl + gap
            yRight += hr + gap
        }
    }

    /// A layer: in-step rock, with the changes as stretches of colour from the seam outwards.
    private func drawLayer(_ context: inout GraphicsContext, rect: CGRect, files: Int, changes: [PlanOperation: Int], alignTrailing: Bool) {
        context.fill(Path(rect), with: .color(Band.same.fill))
        let order: [PlanOperation] = [.conflict, .delete, .replace, .move, .copy]
        let total = max(files, changes.values.reduce(0, +), 1)
        var offset: CGFloat = 0
        for operation in order {
            guard let count = changes[operation], count > 0 else { continue }
            let width = max(8, rect.width * CGFloat(count) / CGFloat(total))
            let w = min(width, rect.width - offset)
            guard w > 0 else { break }
            let x = alignTrailing ? rect.maxX - offset - w : rect.minX + offset
            let band = Band.of(operation)
            let segment = CGRect(x: x, y: rect.minY, width: w, height: rect.height)
            context.fill(Path(segment), with: .color(band.fill))
            offset += w
        }
        context.stroke(Path(rect.insetBy(dx: 0.5, dy: 0.5)), with: .color(Band.same.edge.opacity(0.5)), lineWidth: 1)
    }

    private func drawMissing(_ context: inout GraphicsContext, at point: CGPoint, width: CGFloat) {
        var path = Path()
        path.move(to: point)
        path.addLine(to: CGPoint(x: point.x + width, y: point.y))
        context.stroke(path, with: .color(Band.same.edge), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }

    private func textColor(_ rect: CGRect, changes: [PlanOperation: Int], files: Int, leading: Bool) -> Color {
        // The label sits at the outer edge; changes grow from the seam. If they reach the label, use that band's text colour.
        let order: [PlanOperation] = [.conflict, .delete, .replace, .move, .copy]
        let total = max(files, changes.values.reduce(0, +), 1)
        var covered: CGFloat = 0
        var last: PlanOperation?
        for operation in order {
            guard let count = changes[operation], count > 0 else { continue }
            covered += max(8, rect.width * CGFloat(count) / CGFloat(total))
            last = operation
        }
        if covered >= rect.width - 90, let last { return Band.of(last).text }
        return Band.same.text
    }

    private func label(_ context: inout GraphicsContext, _ text: String, in rect: CGRect, color: Color, leading: Bool) {
        let resolved = context.resolve(Text(text).font(TypeScale.captionMedium).foregroundStyle(color))
        let size = resolved.measure(in: CGSize(width: rect.width - 16, height: rect.height))
        let x = leading ? rect.minX + 8 : rect.maxX - 8 - size.width
        context.draw(resolved, in: CGRect(x: x, y: rect.midY - size.height / 2, width: size.width, height: size.height))
    }
}
