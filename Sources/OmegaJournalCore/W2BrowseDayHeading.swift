import Foundation

// MARK: - Day inspector heading (pure)

/// The Calendar day inspector's two-line heading: the weekday as a small
/// caption and a short date as the title ("SUNDAY" / "Nov 29, 2026"). The old
/// one-line "Sunday, November 29, 2026" wrapped mid-date in the fixed-width
/// inspector. The full date stays the accessibility label.
public struct W2BrowseDayHeading: Equatable, Sendable {
    public let caption: String
    public let title: String

    public init(date: Date, calendar: Calendar = .current, locale: Locale = .current) {
        let weekday = DateFormatter()
        weekday.calendar = calendar
        weekday.timeZone = calendar.timeZone
        weekday.locale = locale
        weekday.setLocalizedDateFormatFromTemplate("EEEE")
        caption = weekday.string(from: date)

        let short = DateFormatter()
        short.calendar = calendar
        short.timeZone = calendar.timeZone
        short.locale = locale
        short.setLocalizedDateFormatFromTemplate("MMMdyyyy")
        title = short.string(from: date)
    }
}
