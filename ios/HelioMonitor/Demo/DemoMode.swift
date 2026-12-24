import HelioDemo
import HelioLanguage
import HelioSync
import SwiftUI

/// Runs `content` on sample data, under a bar that says so on every screen.
struct DemoMode<Content: View>: View {
    @State var scenario: DemoScenario
    let close: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var data: AppData?
    @State private var strap: StrapModel?
    @State private var hasFailed = false

    var body: some View {
        VStack(spacing: 0) {
            DemoBar(scenario: $scenario, close: close)
            // Until the new data is there, nothing of the previous scenario may stay under the new name.
            if let data, let strap, data.demo?.scenario == scenario {
                content()
                    .environment(\.appData, data)
                    .environment(strap)
                    .id(scenario)
            } else if hasFailed {
                ScrollView {
                    EmptyState(
                        title: localized(.Demo.failedTitle),
                        message: localized(.Demo.failedMessage), symbol: "exclamationmark.triangle",
                        actionTitle: localized(.Demo.close), action: close
                    )
                    .padding(DS.Spacing.screen)
                }
            } else {
                ProgressView(localized(.Demo.preparing))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(DS.Palette.background)
        .task(id: scenario) {
            hasFailed = false
            do {
                let loaded = try await AppData.demo(DemoData(scenario, now: DemoLaunch.now()))
                let model = await StrapModel.demo(loaded)
                if Task.isCancelled { return }
                strap = model
                data = loaded
            } catch {
                if !Task.isCancelled { hasFailed = true }
            }
        }
    }
}

extension StrapModel {
    static func demo(_ data: AppData) async -> StrapModel? {
        guard let demo = data.demo else { return nil }
        let lastSync = try? await data.database.lastCompleteSync()
        let model = StrapModel(
            source: DemoStrap(data, demo: demo), database: data.database, reading: lastSync.map(demo.reading),
            alarms: lastSync.map { .init(list: demo.alarms, date: $0) }, now: { data.now })
        await model.refresh()
        return model
    }
}

private struct DemoBar: View {
    @Binding var scenario: DemoScenario
    let close: () -> Void

    var body: some View {
        Menu {
            Picker(localized(.Demo.scenario), selection: $scenario) {
                ForEach(DemoScenario.allCases) { Text($0.title).tag($0) }
            }
            Divider()
            Button(localized(.Demo.end), systemImage: "xmark", action: close)
        } label: {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Spacing.s) { texts }
                VStack(spacing: DS.Spacing.xs) { texts }
            }
            .padding(.vertical, DS.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: DS.Size.touch)
            .padding(.horizontal, DS.Spacing.screen)
            .contentShape(.rect)
        }
        // It stays on every screen; larger, it would take a third of it.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .background(DS.Palette.surface, ignoresSafeAreaEdges: .top)
        .accessibilityLabel(localized(.Demo.barSpoken(scenario: scenario.title)))
        .accessibilityHint(localized(.Demo.barHint))
        .accessibilityIdentifier("demo-bar")
    }

    @ViewBuilder private var texts: some View {
        Label(localized(.Demo.title), systemImage: "theatermasks")
            .font(DS.Typography.label)
            .foregroundStyle(DS.Palette.text)
        HStack(spacing: DS.Spacing.xs) {
            Text(scenario.title)
            Image(systemName: "chevron.up.chevron.down").font(DS.Typography.chevron)
        }
        .font(DS.Typography.label)
        .foregroundStyle(DS.Palette.textSecondary)
    }
}
