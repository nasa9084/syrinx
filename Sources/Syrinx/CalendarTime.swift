/// A date and time in the Gregorian calendar, where the user is
public struct CalendarTime: Hashable, Sendable {
    public var year: Int
    public var month: Int
    public var day: Int
    public var hour: Int
    public var minute: Int

    public init(year: Int, month: Int, day: Int, hour: Int = 0, minute: Int = 0) {
        self.year = year
        self.month = month
        self.day = day
        self.hour = hour
        self.minute = minute
    }

    /// Days since March 1st of year 0. The years start in March, so that a leap day comes last
    private var dayNumber: Int {
        let years = month > 2 ? year : year - 1
        return 365 * years + years / 4 - years / 100 + years / 400 + (153 * ((month + 9) % 12) + 2) / 5 + day - 1
    }

    /// 0 is Monday
    var weekday: Int { (dayNumber + 2) % 7 }

    func adding(days: Int) -> CalendarTime {
        let number = dayNumber + days
        // The first guess is at most one year too late
        var years = (number * 400 + 400) / 146_097
        while CalendarTime(year: years, month: 3, day: 1).dayNumber > number { years -= 1 }
        let days = number - CalendarTime(year: years, month: 3, day: 1).dayNumber
        let months = (5 * days + 2) / 153
        var result = self
        result.day = days - (153 * months + 2) / 5 + 1
        result.month = (months + 2) % 12 + 1
        result.year = months < 10 ? years : years + 1
        return result
    }

    func adding(months: Int) -> CalendarTime {
        let number = year * 12 + month - 1 + months
        return CalendarTime(year: number / 12, month: number % 12 + 1, day: 1)
    }

    static func daysInMonth(_ month: Int) -> Int { [31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] }
}

/// Years counted from the first of an era
enum Era: CaseIterable {
    case reiwa, heisei, showa, taisho, meiji

    var name: String {
        switch self {
        case .reiwa: "令和"
        case .heisei: "平成"
        case .showa: "昭和"
        case .taisho: "大正"
        case .meiji: "明治"
        }
    }

    var reading: String {
        switch self {
        case .reiwa: "れいわ"
        case .heisei: "へいせい"
        case .showa: "しょうわ"
        case .taisho: "たいしょう"
        case .meiji: "めいじ"
        }
    }

    var firstYear: Int {
        switch self {
        case .reiwa: 2019
        case .heisei: 1989
        case .showa: 1926
        case .taisho: 1912
        case .meiji: 1868
        }
    }

    /// The era ended in the year the next one began
    var lastYear: Int {
        switch self {
        case .reiwa: 2100
        case .heisei: 2019
        case .showa: 1989
        case .taisho: 1926
        case .meiji: 1912
        }
    }

    /// The year as people write it: 令和8年, 平成元年. A year in which the era changed has two, the new one first
    static func years(of year: Int) -> [String] {
        allCases.filter { ($0.firstYear...$0.lastYear).contains(year) }
            .map { "\($0.name)\(year == $0.firstYear ? "元" : String(year - $0.firstYear + 1))年" }
    }
}
