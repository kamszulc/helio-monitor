import HelioLanguage
import HelioProtocol
import SwiftUI

extension EnvironmentValues {
    /// Of `WorkoutCompany.partner`. Nil when the user gave none.
    @Entry var partnerName: String?
}

extension WorkoutCompany {
    /// The name as the user typed it: Polish would need another form of it after "z".
    func title(partner: String?) -> String { self == .partner ? partner ?? title : title }

    /// Inside a sentence.
    func phrase(partner: String?) -> String {
        switch self {
        case .partner:
            partner.map { localized(.Workout.companyPhraseNamed(name: $0)) } ?? localized(.Workout.companyPhrasePartner)
        case .alone: localized(.Workout.companyPhraseAlone)
        }
    }

    var symbol: String {
        switch self {
        case .partner: "person.2.fill"
        case .alone: "person.fill"
        }
    }
}

/// Who the workout was with: one tap marks it, the same one again takes the mark back.
struct CompanyRow: View {
    let company: WorkoutCompany?
    let choose: (WorkoutCompany?) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.partnerName) private var partner

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: DS.Spacing.m) {
                name.fixedSize()
                Spacer(minLength: 0)
                HStack(spacing: DS.Spacing.s) { buttons }.fixedSize()
            }
            VStack(alignment: .leading, spacing: DS.Spacing.s) {
                name
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: DS.Spacing.s) { buttons }
                } else {
                    HStack(spacing: DS.Spacing.s) { buttons }
                }
            }
        }
        .padding(.vertical, DS.Spacing.s)
        .sensoryFeedback(.selection, trigger: company)
    }

    private var name: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(localized(.Workout.company)).font(DS.Typography.body).foregroundStyle(DS.Palette.text)
            if company == nil { Text(localized(.Workout.companyUnmarked)).footnote() }
        }
        .accessibilityElement(children: .combine)
    }

    private var buttons: some View {
        ForEach(WorkoutCompany.allCases, id: \.self) { choice in
            let isChosen = company == choice
            Button {
                choose(isChosen ? nil : choice)
            } label: {
                HStack(spacing: DS.Spacing.s) {
                    Image(systemName: choice.symbol).accessibilityHidden(true)
                    Text(choice.title(partner: partner))
                }
                .font(DS.Typography.cardTitle)
                .foregroundStyle(isChosen ? DS.Palette.background : DS.Palette.text)
                .padding(.horizontal, DS.Spacing.m)
                .padding(.vertical, DS.Spacing.s)
                .frame(minHeight: DS.Size.touch)
                .background(isChosen ? DS.Palette.text : DS.Palette.surfaceRaised, in: .capsule)
                .contentShape(.capsule)
            }
            .buttonStyle(PressableStyle())
            .animation(DS.Motion.change, value: isChosen)
            .accessibilityAddTraits(isChosen ? .isSelected : [])
            .accessibilityHint(isChosen ? localized(.Workout.companyClearHint) : localized(.Workout.companyMarkHint))
        }
    }
}

/// The same choice in the menu of a row.
struct CompanyMenuItems: View {
    let company: WorkoutCompany?
    let choose: (WorkoutCompany?) -> Void
    @Environment(\.partnerName) private var partner

    var body: some View {
        ForEach(WorkoutCompany.allCases, id: \.self) { choice in
            Toggle(
                choice.title(partner: partner), systemImage: choice.symbol,
                isOn: Binding(get: { company == choice }, set: { choose($0 ? choice : nil) }))
        }
    }
}
