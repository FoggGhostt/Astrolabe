import Foundation

enum TelegramDateRange {
    private static let months = [
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря"
    ]

    static func resolve(_ request: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        let text = request.lowercased()
        let today = calendar.startOfDay(for: now)
        let date: Date
        if let components = requestedDate(in: text, today: today, calendar: calendar) {
            guard let value = calendar.date(from: components),
                  calendar.component(.day, from: value) == components.day,
                  calendar.component(.month, from: value) == components.month else { return nil }
            date = value
        } else if text.range(of: #"\b(?:позавчера|вчера|вчерашн\w*)\b"#, options: .regularExpression) != nil {
            let offset = text.contains("позавчера") ? -2 : -1
            guard let value = calendar.date(byAdding: .day, value: offset, to: today) else { return nil }
            date = value
        } else if text.range(of: #"\b(?:сегодня|сегодняшн\w*)\b"#, options: .regularExpression) != nil {
            date = today
        } else {
            return nil
        }
        guard let day = calendar.dateInterval(of: .day, for: date) else { return nil }
        if text.range(of: #"\b(?:за\s+утро|утром)\b"#,
                      options: .regularExpression) != nil,
           let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) {
            return DateInterval(start: day.start, end: noon)
        }
        return day
    }

    private static func requestedDate(in text: String, today: Date, calendar: Calendar) -> DateComponents? {
        let names = months.joined(separator: "|")
        let pattern = #"(?<![\d.])(\d{1,2})(?:\s+(\#(names))\b|\s+числ[ао]\b|[./](\d{1,2})\b)(?:[\s./]+(\d{4})\b)?"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else {
            return nil
        }
        func field(_ index: Int) -> String? {
            Range(match.range(at: index), in: text).map { String(text[$0]) }
        }
        let current = calendar.dateComponents([.year, .month, .day], from: today)
        guard let number = field(1).flatMap(Int.init), let year = current.year, let month = current.month else {
            return nil
        }
        let namedMonth = field(2).flatMap { months.firstIndex(of: $0) }.map { $0 + 1 }
        let selectedMonth = namedMonth ?? field(3).flatMap(Int.init)
        var result = DateComponents(year: field(4).flatMap(Int.init) ?? year, month: selectedMonth ?? month, day: number)
        if field(4) == nil {
            if let selectedMonth, selectedMonth > month {
                result.year = year - 1
            } else if selectedMonth == nil, number > (current.day ?? 0),
                      let previous = calendar.date(byAdding: .month, value: -1, to: today) {
                result.month = calendar.component(.month, from: previous)
                result.year = calendar.component(.year, from: previous)
            }
        }
        return result
    }
}
