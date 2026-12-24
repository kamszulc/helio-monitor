import HelioLanguage
import HelioProtocol
import SwiftUI

extension WorkoutKind {
    /// Always next to the symbol and the name, never alone.
    var tint: ColorToken {
        switch self {
        case .bjj: DS.Palette.kindBJJ
        case .gym: DS.Palette.kindGym
        case .home: DS.Palette.kindHome
        case .running: DS.Palette.kindRunning
        case .cycling: DS.Palette.kindCycling
        case .other: DS.Palette.kindOther
        }
    }

    var symbol: String {
        switch self {
        case .bjj: "figure.martial.arts"
        case .gym: "dumbbell.fill"
        case .home: "house.fill"
        case .running: "figure.run"
        case .cycling: "figure.outdoor.cycle"
        case .other: "figure.mixed.cardio"
        }
    }
}

/// How a kind that may not be known looks and is called.
extension WorkoutKind? {
    var title: String { self?.title ?? localized(.Workout.kindNone) }
    /// A place called like the kind says nothing new.
    func title(at place: String?) -> String {
        guard let place, place != title else { return title }
        return "\(title) · \(place)"
    }
    var symbol: String { self?.symbol ?? "questionmark" }
    /// Lies under the symbol.
    var fill: ColorToken { self?.tint ?? DS.Palette.surfaceRaised }
    var ink: ColorToken { self == nil ? DS.Palette.text : DS.Palette.background }
}

/// The symbol of a kind on its colour, at the start of a row that also has the name.
struct KindEmblem: View {
    let kind: WorkoutKind?
    @ScaledMetric(relativeTo: .callout) private var scale = 1.0

    var body: some View {
        let size = min(DS.Size.kindEmblem * scale, DS.Size.kindEmblemMax)
        Image(systemName: kind.symbol)
            .font(DS.Typography.kindSymbol(size * DS.Size.kindSymbolShare))
            .foregroundStyle(kind.ink)
            .frame(width: size, height: size)
            .background(kind.fill, in: .circle)
            .accessibilityHidden(true)
    }
}

/// Symbol and name of a kind on its colour.
struct KindLabel: View {
    let kind: WorkoutKind?
    /// Name of the place, after the kind: "Siłownia · Hala Próbna".
    var place: String?
    /// Opens a menu.
    var isMenu = false

    var body: some View {
        HStack(spacing: DS.Spacing.s) {
            Image(systemName: kind.symbol).accessibilityHidden(true)
            Text(kind.title(at: place)).multilineTextAlignment(.leading)
            if isMenu {
                Image(systemName: "chevron.up.chevron.down").font(DS.Typography.chevron).accessibilityHidden(true)
            }
        }
        .font(DS.Typography.cardTitle)
        .foregroundStyle(kind.ink)
        .padding(.horizontal, DS.Spacing.m)
        .padding(.vertical, DS.Spacing.s)
        .background(kind.fill, in: .capsule)
    }
}

/// The kinds as choices of a menu.
struct KindPicker: View {
    let kind: WorkoutKind?
    let choose: (WorkoutKind?) -> Void

    var body: some View {
        Picker(localized(.Workout.kindPicker), selection: Binding(get: { kind }, set: { choose($0) })) {
            ForEach([WorkoutKind?.none] + WorkoutKind.allCases, id: \.self) { kind in
                Label(kind.title, systemImage: kind.symbol).tag(kind)
            }
        }
    }
}

/// The label of a workout that changes with a tap.
struct KindMenu: View {
    let kind: WorkoutKind?
    var place: String?
    let choose: (WorkoutKind?) -> Void

    var body: some View {
        Menu {
            KindPicker(kind: kind, choose: choose).pickerStyle(.inline)
        } label: {
            KindLabel(kind: kind, place: place, isMenu: true)
                .frame(minHeight: DS.Size.touch)
                .contentShape(.rect)
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel(localized(.Workout.kindPicker))
        .accessibilityValue(kind.title(at: place))
        .animation(DS.Motion.change, value: kind)
    }
}

/// A row with the kind and where it is known from.
struct KindRow: View {
    let kind: WorkoutKind?
    var place: String?
    var detail: String?
    let choose: (WorkoutKind?) -> Void

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.m) {
                name.fixedSize()
                Spacer(minLength: 0)
                KindMenu(kind: kind, place: place, choose: choose).fixedSize()
            }
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                name
                KindMenu(kind: kind, place: place, choose: choose)
            }
        }
        .padding(.vertical, DS.Spacing.s)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(localized(.Workout.kind)).font(DS.Typography.body).foregroundStyle(DS.Palette.text)
            if let detail { Text(detail).footnote() }
        }
        .accessibilityElement(children: .combine)
    }
}
