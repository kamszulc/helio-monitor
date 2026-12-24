import SwiftUI

/// A text field that grows with its text but has no line breaks: the return key ends typing.
struct SingleLineField: View {
    let title: String
    @Binding var text: String
    let prompt: String
    let isTyping: FocusState<Bool>.Binding

    init(_ title: String, text: Binding<String>, prompt: String, isTyping: FocusState<Bool>.Binding) {
        self.title = title
        _text = text
        self.prompt = prompt
        self.isTyping = isTyping
    }

    var body: some View {
        TextField(title, text: $text, prompt: Text(prompt).foregroundStyle(DS.Palette.textSecondary), axis: .vertical)
            .foregroundStyle(DS.Palette.text)
            .focused(isTyping)
            .submitLabel(.done)
            // A field that grows with the text would take the return key as a new line.
            .onChange(of: text) { _, new in
                guard new.contains(where: \.isNewline) else { return }
                text = new.split(whereSeparator: \.isNewline).joined(separator: " ")
                isTyping.wrappedValue = false
            }
            .accessibilityLabel(title)
    }
}

/// Chooses a time of day, in minutes since midnight.
struct TimeOfDayPicker: View {
    /// A zone without daylight saving time, so that every time of day exists.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    let title: String
    @Binding var minute: Int

    init(_ title: String, minute: Binding<Int>) {
        self.title = title
        _minute = minute
    }

    var body: some View {
        DatePicker(selection: date, displayedComponents: .hourAndMinute) {
            Text(title).foregroundStyle(DS.Palette.text)
        }
        .environment(\.locale, Wording.locale)
        .environment(\.timeZone, Self.calendar.timeZone)
        .environment(\.calendar, Self.calendar)
    }

    private var date: Binding<Date> {
        Binding {
            Date(timeIntervalSinceReferenceDate: Double(minute * 60))
        } set: { date in
            let parts = Self.calendar.dateComponents([.hour, .minute], from: date)
            minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        }
    }
}
