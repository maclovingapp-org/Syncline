import SwiftUI
import SynclineCore

// Syncline's own controls. They keep native roles (button, toggle, adjustable) for VoiceOver and the
// keyboard, and show state by shape and words as well as colour.

// MARK: Buttons

struct SynclineButtonStyle: ButtonStyle {
    enum Kind { case primary, secondary, quiet, destructive }
    var kind: Kind = .secondary
    var compact = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.isFocused) private var isFocused

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(compact ? TypeScale.label : TypeScale.bodyMedium)
            .lineLimit(1)
            .padding(.horizontal, compact ? Space.s + Space.xxs : Space.m + Space.xxs)
            .frame(minHeight: compact ? 24 : Space.controlHeight)
            .foregroundStyle(foreground)
            .background(background(pressed: configuration.isPressed), in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(border, lineWidth: kind == .secondary ? 1 : 0))
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(RoundedRectangle(cornerRadius: Radius.control))
    }

    private var foreground: Color {
        switch kind {
        case .primary: Palette.onPrimary
        case .destructive: Palette.onDanger
        case .secondary, .quiet: Palette.ink
        }
    }

    private var border: Color { kind == .secondary ? Palette.edge : .clear }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .primary: pressed ? Palette.primary.opacity(0.82) : Palette.primary
        case .destructive: pressed ? Palette.danger.opacity(0.82) : Palette.danger
        case .secondary: pressed ? Palette.selectedRow : Palette.panel
        case .quiet: pressed ? Palette.selectedRow : .clear
        }
    }
}

extension ButtonStyle where Self == SynclineButtonStyle {
    static var primary: SynclineButtonStyle { SynclineButtonStyle(kind: .primary) }
    static var secondary: SynclineButtonStyle { SynclineButtonStyle(kind: .secondary) }
    static var quiet: SynclineButtonStyle { SynclineButtonStyle(kind: .quiet) }
    static var destructive: SynclineButtonStyle { SynclineButtonStyle(kind: .destructive) }
    static var compactSecondary: SynclineButtonStyle { SynclineButtonStyle(kind: .secondary, compact: true) }
    static var compactQuiet: SynclineButtonStyle { SynclineButtonStyle(kind: .quiet, compact: true) }
}

/// A square button holding one glyph. Always has an accessibility label.
struct GlyphButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(Palette.ink)
            .frame(width: Space.controlHeight, height: Space.controlHeight)
            .background(configuration.isPressed ? Palette.selectedRow : .clear, in: RoundedRectangle(cornerRadius: Radius.control))
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1 : 0.4)
    }
}

// MARK: Switch

struct SynclineSwitchStyle: ToggleStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                configuration.label
                    .font(TypeScale.body)
                    .foregroundStyle(Palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                track(configuration.isOn)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 4 }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(isEnabled ? 1 : 0.45)
        .accessibilityRepresentation {
            Toggle(isOn: configuration.$isOn) { configuration.label }
        }
    }

    private func track(_ isOn: Bool) -> some View {
        ZStack(alignment: isOn ? .trailing : .leading) {
            Capsule().fill(isOn ? Palette.primary : Palette.panel)
            Capsule().strokeBorder(isOn ? Palette.primary : Palette.switchOff, lineWidth: 1.5)
            Circle()
                .fill(isOn ? Palette.onPrimary : Palette.switchOff)
                .frame(width: 12, height: 12)
                .padding(.horizontal, 4)
        }
        .frame(width: 34, height: 20)
        .animation(Motion.standard(reduceMotion), value: isOn)
    }
}

extension ToggleStyle where Self == SynclineSwitchStyle {
    static var syncline: SynclineSwitchStyle { SynclineSwitchStyle() }
}

// MARK: Segmented

/// Two to four side-by-side choices. The selected one is a filled slate block.
struct Segmented<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value
    var label: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                let selected = option.0 == selection
                Button { selection = option.0 } label: {
                    Text(option.1)
                        .font(TypeScale.label)
                        .lineLimit(1)
                        .foregroundStyle(selected ? Palette.onPrimary : Palette.ink)
                        .padding(.horizontal, Space.m)
                        .frame(maxWidth: .infinity, minHeight: Space.controlHeight - 2)
                        .background(selected ? Palette.primary : .clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                if index < options.count - 1 && !selected && options[index + 1].0 != selection {
                    Rectangle().fill(Palette.hairline).frame(width: 1, height: 14)
                }
            }
        }
        .padding(1)
        .background(Palette.panel)
        .clipShape(RoundedRectangle(cornerRadius: Radius.control))
        .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.edge))
        .animation(Motion.standard(reduceMotion), value: selection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }
}

// MARK: Fields

struct FieldBackground: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(TypeScale.body)
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, Space.s)
            .frame(minHeight: Space.controlHeight)
            .background(Palette.field, in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(focused ? Palette.focus : Palette.edge,
                                                                                  lineWidth: focused ? 2 : 1))
            .focused($focused)
    }
}

extension View {
    func synclineField() -> some View { modifier(FieldBackground()) }
}

/// A number with − and + buttons and a unit.
struct NumberStepper: View {
    let label: String
    @Binding var value: Int
    var range: ClosedRange<Int>
    var step = 1
    var unit: String

    var body: some View {
        HStack(spacing: Space.xs) {
            Button { value = max(range.lowerBound, value - step) } label: { Glyph(.minus, size: 12) }
                .buttonStyle(GlyphButtonStyle())
                .disabled(value <= range.lowerBound)
                .accessibilityLabel("Decrease \(label)")
            Text("\(value) \(unit)")
                .font(TypeScale.number)
                .foregroundStyle(Palette.ink)
                .frame(minWidth: 70)
                .padding(.vertical, Space.xs)
                .background(Palette.field, in: RoundedRectangle(cornerRadius: Radius.control))
                .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(Palette.edge))
            Button { value = min(range.upperBound, value + step) } label: { Glyph(.plus, size: 12) }
                .buttonStyle(GlyphButtonStyle())
                .disabled(value >= range.upperBound)
                .accessibilityLabel("Increase \(label)")
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue("\(value) \(unit)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
        }
    }
}

// MARK: Chips, dots, progress

/// A filter chip with the band colour of its change type, its name and a count.
struct BandChip: View {
    let title: String
    let count: Int
    let band: Band?
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: Space.s - 2) {
                if let band {
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(band.fill)
                        .overlay(RoundedRectangle(cornerRadius: 1.5).strokeBorder(band.edge))
                        .frame(width: 10, height: 10)
                }
                Text(title).font(TypeScale.label)
                Text("\(count)").font(TypeScale.label.monospacedDigit()).foregroundStyle(isOn ? Palette.onPrimary : Palette.ink2)
            }
            .foregroundStyle(isOn ? Palette.onPrimary : Palette.ink)
            .padding(.horizontal, Space.s + 2)
            .frame(height: 24)
            .background(isOn ? Palette.primary : Palette.panel, in: RoundedRectangle(cornerRadius: Radius.control))
            .overlay(RoundedRectangle(cornerRadius: Radius.control).strokeBorder(isOn ? Palette.primary : Palette.hairline))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// A status: a shape and a word, never colour alone.
struct StatusLabel: View {
    enum Tone { case ok, warning, problem, neutral, busy }
    let text: String
    let tone: Tone
    var lines = 1

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s - 2) {
            shape.frame(width: 8, height: 8)
            Text(text).font(TypeScale.small).foregroundStyle(Palette.ink2).lineLimit(lines)
                .fixedSize(horizontal: false, vertical: lines > 1)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var shape: some View {
        switch tone {
        case .ok: Circle().fill(Palette.ok)
        case .warning: Rectangle().fill(Palette.warning).rotationEffect(.degrees(45)).scaleEffect(0.8)
        case .problem: Rectangle().fill(Palette.problem)
        case .neutral: Circle().strokeBorder(Palette.edge, lineWidth: 1.5)
        case .busy: Circle().trim(from: 0, to: 0.7).stroke(Palette.focus, lineWidth: 2)
        }
    }
}

/// A measured progress bar drawn as a thin stratum filling up.
struct StrataProgress: View {
    let fraction: Double?

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Rectangle().fill(Band.same.fill)
                if let fraction {
                    Rectangle().fill(Palette.primary).frame(width: max(2, proxy.size.width * min(1, fraction)))
                }
            }
        }
        .frame(height: 4)
        .clipShape(RoundedRectangle(cornerRadius: 1))
        .accessibilityElement()
        .accessibilityLabel("Progress")
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "Working")
    }
}

/// A section heading inside forms and panels.
struct SectionHeading: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xxs) {
            Text(title).font(TypeScale.heading).foregroundStyle(Palette.ink)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail).font(TypeScale.small).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A menu whose button looks like Syncline's secondary button. The menu itself is the system's.
struct SynclineMenu<Content: View>: View {
    let title: String
    var compact = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        Menu {
            content()
        } label: {
            HStack(spacing: Space.xs) {
                Text(title).font(compact ? TypeScale.label : TypeScale.bodyMedium).lineLimit(1)
                Glyph(.chevronDown, size: 10)
            }
            .foregroundStyle(Palette.ink)
        }
        .menuStyle(.button)
        .buttonStyle(SynclineButtonStyle(kind: .secondary, compact: compact))
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// A card shown over the dimmed window for decisions (the mass-change guard, deleting a task).
struct DecisionCard<Actions: View>: View {
    let title: String
    let message: String
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(title).font(TypeScale.title).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            Text(message).font(TypeScale.body).foregroundStyle(Palette.ink2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Space.s) {
                Spacer()
                actions()
            }
        }
        .padding(Space.xl)
        .frame(width: 440)
        .background(Palette.panel, in: RoundedRectangle(cornerRadius: Radius.panel))
        .overlay(RoundedRectangle(cornerRadius: Radius.panel).strokeBorder(Palette.edge))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 6)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }
}

/// Plain text with a label above it, for read-only facts.
struct Fact: View {
    let label: String
    let value: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label).font(TypeScale.caption).foregroundStyle(Palette.ink3)
            Text(value).font(TypeScale.small).foregroundStyle(Palette.ink).lineLimit(1).truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
    }
}
