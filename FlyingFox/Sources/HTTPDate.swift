//
//  HTTPDate.swift
//  FlyingFox
//
//  Created by Ian Gordon on 22.07.26.
//

import Foundation

// Single source of truth for HTTP date formatting: IMF-fixdate per
// RFC 9110 §5.6.7, e.g. "Sun, 06 Nov 1994 08:49:37 GMT". The day of
// month is always two digits, the zone is the literal "GMT", and
// en_US_POSIX pins the English day/month names regardless of the
// system locale.
enum HTTPDate {

    static func string(from date: Date) -> String {
#if compiler(>=6.3)
        // Swift 6.2's Foundation on Linux doesn't have HTTPFormatStyle yet.
        if #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) {
            // Date.HTTPFormatStyle and DateFormatter both take a lock that every concurrent
            // response shares, so format the components from our own calendar instead.
            return DateComponents.HTTPFormatStyle().format(
                calendar.dateComponents(components, from: date)
            )
        }
#endif
        return formatterString(from: date)
    }

    // Calendar(identifier:) takes the lock, so it's only called once.
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    // Kept so that the set isn't built for every date.
    private static let components: Set<Calendar.Component> = [
        .weekday, .day, .month, .year, .hour, .minute, .second
    ]

    /// The string from `DateFormatter`, used where `DateComponents.HTTPFormatStyle` is unavailable.
    static func formatterString(from date: Date) -> String {
        formatter.string(from: date)
    }

    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.locale = Locale(identifier: "en_US_POSIX")
        return df
    }()
}
