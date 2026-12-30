import Foundation

enum TelegramDateRange {
    private static let months = [
        "января", "февраля", "марта", "апреля", "мая", "июня",
        "июля", "августа", "сентября", "октября", "ноября", "декабря"
    ]

    private enum PeriodError: LocalizedError {
        case invalid
        var errorDescription: String? {
            "Проверьте даты и время. Например, «с 27 декабря 10:00 до 28 декабря 14:30»."
        }
    }

    private struct Bound {
        var day: DateComponents?
        var time: DateComponents?
    }

    static func resolve(_ request: String, now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        try? parse(request, now: now, calendar: calendar)
    }

    static func hasPeriod(_ request: String) -> Bool {
        do {
            return try parse(request) != nil
        } catch {
            // Invalid periods also need the history path so the user sees the validation error.
            return true
        }
    }

    // Distinguish an unrestricted request from a malformed period before fetching history.
    static func parse(_ request: String, now: Date = Date(), calendar: Calendar = .current) throws -> DateInterval? {
        let today = calendar.startOfDay(for: now)
        let text = expanded(request.lowercased())
        let tokens = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        if let recent = try recentPeriod(in: text, now: now, calendar: calendar) {
            guard tokens.isEmpty else { throw PeriodError.invalid }
            return recent
        }
        guard !tokens.isEmpty else { return nil }

        var first = Bound()
        var last = Bound()
        var separator: String?
        var previousEnd: String.Index?
        for token in tokens {
            guard let range = Range(token.range, in: text) else { throw PeriodError.invalid }
            if let previousEnd {
                let gap = text[previousEnd..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                if ["до", "по", "-", "–", "—", "−"].contains(gap) {
                    guard separator == nil else { throw PeriodError.invalid }
                    separator = gap
                } else if !["", ",", "в", "с", "за", "t", "от", "г.", "года", "года в", "года с"].contains(gap) {
                    throw PeriodError.invalid
                }
            }
            if separator == nil {
                try assign(token, in: text, to: &first, today: today, calendar: calendar)
            } else {
                try assign(token, in: text, to: &last, today: today, calendar: calendar)
            }
            previousEnd = range.upperBound
        }
        if let previousEnd, text[previousEnd...].range(
            of: #"^\s*(?:(?:до|по)\s+\d|[-–—]\s*\d|(?:до|по|[-–—])\s*[.!?]?\s*$)"#, options: .regularExpression
        ) != nil {
            throw PeriodError.invalid
        }
        let dates = try days(first.day, last.day, today: today, calendar: calendar)
        let start = try instant(dates.0, time: first.time, calendar: calendar)
        guard let separator else {
            if first.time != nil {
                return DateInterval(start: start, duration: 60)
            }
            let morning = text.range(of: #"\b(?:за\s+утро|утром)\b"#, options: .regularExpression) != nil
            let end = morning
                ? try instant(start, time: DateComponents(hour: 12, minute: 0), calendar: calendar)
                : try advance(start, by: .day, calendar: calendar)
            return DateInterval(start: start, end: end)
        }
        var end = try instant(dates.1, time: last.time, calendar: calendar)
        if first.time != nil && last.time != nil && (first.day == nil || last.day == nil) && end < start {
            end = try advance(end, by: .day, calendar: calendar)
        }
        if last.time == nil {
            end = try advance(end, by: .day, calendar: calendar)
        } else if separator == "по" || text.contains("включительно") {
            end = try advance(end, by: .minute, calendar: calendar)
        }
        guard start < end else { throw PeriodError.invalid }
        return DateInterval(start: start, end: end)
    }

    private static func recentPeriod(in text: String, now: Date, calendar: Calendar) throws -> DateInterval? {
        let pattern = #"\bпоследни[ех]\s+\d+\s+(?:час(?:а|ов)?|минут[уы]?|дня|дней)\b"#
        guard let range = text.range(of: pattern, options: .regularExpression) else { return nil }
        let duration = text[range].split(whereSeparator: \.isWhitespace)
        guard let count = Int(duration[1]), count > 0 else { throw PeriodError.invalid }
        let unit: Calendar.Component = switch duration[2].first {
        case "ч": .hour
        case "м": .minute
        default: .day
        }
        let start = try advance(now, by: unit, value: -count, calendar: calendar)
        guard start < now else { throw PeriodError.invalid }
        return DateInterval(start: start, end: now)
    }

    // Expand shared months and whole-hour ranges without treating message counts as dates.
    private static func expanded(_ text: String) -> String {
        let names = months.joined(separator: "|")
        let days = #"(?<![\d:./])(\d{1,2})(\s*(?:по|до|[-–—])\s*\d{1,2}\s+(?:\#(names)|числ[ао])\b)"#
        let dates = text.replacingOccurrences(of: days, with: "$1 число$2", options: .regularExpression)
        let hours = #"\b(с|от)\s+(\d{1,2})(?:\s+час(?:а|ов)?)?\s+(до|по)\s+(\d{1,2})(?![:./\d])\b(?!\s+(?:сообщени\w*|дн\w*|числ\w*|\#(names)))"#
        return dates.replacingOccurrences(of: hours, with: "$1 $2:00 $3 $4:00", options: .regularExpression)
    }

    private static let expression: NSRegularExpression = {
        let names = months.joined(separator: "|")
        let iso = #"(?<!\d)(?<isoYear>\d{4})-(?<isoMonth>\d{1,2})-(?<isoDay>\d{1,2})(?!\d)"#
        let day = #"(?<![\d./:])(?<day>\d{1,2})(?:\s+(?<name>\#(names))\b|\s+числ[ао]\b|[./](?<month>\d{1,2})\b)(?:[\s./]+(?<year>\d{4})\b)?"#
        let relative = #"\b(?<relative>позавчера|вчера|вчерашн\w*|сегодня|сегодняшн\w*)\b"#
        let clock = #"(?<![\d:])(?<hour>\d{1,2}):(?<minute>\d{1,2})(?!\d)"#
        return try! NSRegularExpression(pattern: [iso, day, relative, clock].joined(separator: "|"))
    }()

    private static func assign(_ token: NSTextCheckingResult, in text: String, to bound: inout Bound,
                               today: Date, calendar: Calendar) throws {
        func field(_ name: String) -> String? {
            Range(token.range(withName: name), in: text).map { String(text[$0]) }
        }
        if let hour = field("hour").flatMap(Int.init), let minutes = field("minute") {
            guard bound.time == nil, hour < 24, minutes.count == 2,
                  let minute = Int(minutes), minute < 60 else { throw PeriodError.invalid }
            bound.time = DateComponents(hour: hour, minute: minute)
            return
        }
        guard bound.day == nil else { throw PeriodError.invalid }
        if let relative = field("relative") {
            let offset = relative == "позавчера" ? -2 : relative.hasPrefix("вчера") ? -1 : 0
            let day = try advance(today, by: .day, value: offset, calendar: calendar)
            bound.day = calendar.dateComponents([.year, .month, .day], from: day)
            return
        }
        let named = field("name").flatMap { months.firstIndex(of: $0) }.map { $0 + 1 }
        bound.day = DateComponents(
            year: (field("year") ?? field("isoYear")).flatMap(Int.init),
            month: named ?? (field("month") ?? field("isoMonth")).flatMap(Int.init),
            day: (field("day") ?? field("isoDay")).flatMap(Int.init)
        )
    }

    private static func days(_ first: DateComponents?, _ last: DateComponents?, today: Date,
                             calendar: Calendar) throws -> (Date, Date) {
        let current = calendar.dateComponents([.year, .month, .day], from: today)
        guard let year = current.year, let month = current.month, let day = current.day else {
            throw PeriodError.invalid
        }
        var right = last ?? first ?? current
        if right.month == nil {
            let previous = (right.day ?? 0) > day
            let anchor = try advance(today, by: .month, value: previous ? -1 : 0, calendar: calendar)
            right.month = calendar.component(.month, from: anchor)
            right.year = calendar.component(.year, from: anchor)
        }
        guard let rightMonth = right.month else { throw PeriodError.invalid }
        if right.year == nil {
            if let leftYear = first?.year, let leftMonth = first?.month {
                right.year = leftYear + (leftMonth > rightMonth ? 1 : 0)
            } else {
                right.year = year - (rightMonth > month ? 1 : 0)
            }
        }
        let end = try checkedDate(right, calendar: calendar)
        guard var left = first, last != nil else { return (end, end) }
        left.month = left.month ?? rightMonth
        if left.year == nil, let rightYear = right.year, let leftMonth = left.month {
            left.year = rightYear - (leftMonth > rightMonth ? 1 : 0)
        }
        return (try checkedDate(left, calendar: calendar), end)
    }

    private static func instant(_ date: Date, time: DateComponents?, calendar: Calendar) throws -> Date {
        guard let time else { return date }
        var components = calendar.dateComponents([.year, .month, .day], from: date)
        components.hour = time.hour
        components.minute = time.minute
        return try checkedDate(components, calendar: calendar)
    }

    private static func checkedDate(_ components: DateComponents, calendar: Calendar) throws -> Date {
        guard let date = calendar.date(from: components),
              calendar.component(.year, from: date) == components.year,
              calendar.component(.month, from: date) == components.month,
              calendar.component(.day, from: date) == components.day,
              calendar.component(.hour, from: date) == (components.hour ?? 0),
              calendar.component(.minute, from: date) == (components.minute ?? 0) else {
            throw PeriodError.invalid
        }
        return date
    }

    private static func advance(_ date: Date, by component: Calendar.Component, value: Int = 1,
                                calendar: Calendar) throws -> Date {
        guard let result = calendar.date(byAdding: component, value: value, to: date) else { throw PeriodError.invalid }
        return result
    }
}
