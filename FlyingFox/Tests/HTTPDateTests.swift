//
//  HTTPDateTests.swift
//  FlyingFox
//
//  Distributed under the permissive MIT license
//  Get the latest version from here:
//
//  https://github.com/swhitty/FlyingFox
//

@testable import FlyingFox
import Foundation
import Testing

struct HTTPDateTests {

    @Test
    func stringFromDate_isIMFFixdate() {
        // Example dates from RFC 9110 §5.6.7 and §6.6.1
        #expect(
            HTTPDate.string(from: Date(timeIntervalSince1970: 784111777)) == "Sun, 06 Nov 1994 08:49:37 GMT"
        )
        #expect(
            HTTPDate.string(from: Date(timeIntervalSince1970: 784887151)) == "Tue, 15 Nov 1994 08:12:31 GMT"
        )
    }

    @Test
    func stringFromDate_zeroPadsDayOfMonth() {
        #expect(
            HTTPDate.string(from: Date(timeIntervalSince1970: 1767323045)) == "Fri, 02 Jan 2026 03:04:05 GMT"
        )
    }

    @Test
    func stringFromDate_matchesFormatter() {
        // 2000 dates from 1970 to 2097: a 23 day step moves the weekday by 2, so every
        // weekday and month is covered, at varied times and with fractional seconds
        let step: TimeInterval = .days(23) + .hours(7) + .minutes(13) + .seconds(17.5)
        let sweep = (0..<2000).map { Date(timeIntervalSince1970: Double($0) * step) }
        let edges: [Date] = [
            .utc(year: 2000, month: 2, day: 29),  // century leap year
            .utc(year: 2096, month: 2, day: 29),
            .utc(year: 2096, month: 2, day: 29, hour: 23, minute: 59, second: 59),
            .utc(year: 2100, month: 2, day: 28, hour: 23, minute: 59, second: 59),
            .utc(year: 2100, month: 3, day: 1),   // 2100 has no 29 Feb
            .utc(year: 1999, month: 12, day: 31, hour: 23, minute: 59, second: 59, millisecond: 999),
            .utc(year: 2000, month: 1, day: 1)
        ]

        for date in sweep + edges {
            #expect(HTTPDate.string(from: date) == HTTPDate.formatterString(from: date))
        }
    }

    @Test
    func stringFromDate_roundTripsThroughIMFFixdateParser() {
        let date = Date(timeIntervalSince1970: 784111777)
        let parser = DateFormatter()
        parser.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        parser.timeZone = TimeZone(secondsFromGMT: 0)
        parser.locale = Locale(identifier: "en_US_POSIX")
        #expect(
            parser.date(from: HTTPDate.string(from: date)) == date
        )
    }
}

private extension TimeInterval {
    static func days(_ days: Double) -> TimeInterval { days * 86400 }
    static func hours(_ hours: Double) -> TimeInterval { hours * 3600 }
    static func minutes(_ minutes: Double) -> TimeInterval { minutes * 60 }
    static func seconds(_ seconds: Double) -> TimeInterval { seconds }
}

private extension Date {
    /// A `Date` in UTC on the Gregorian calendar.
    static func utc(
        year: Int,
        month: Int,
        day: Int,
        hour: Int = 0,
        minute: Int = 0,
        second: Int = 0,
        millisecond: Int = 0
    ) -> Date {
        let comps = DateComponents(
            calendar: Calendar(identifier: .gregorian),
            timeZone: TimeZone(identifier: "UTC")!,
            year: year,
            month: month,
            day: day,
            hour: hour,
            minute: minute,
            second: second,
            nanosecond: millisecond * 1_000_000
        )
        return comps.date!
    }
}
