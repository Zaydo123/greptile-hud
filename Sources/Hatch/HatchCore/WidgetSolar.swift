import Foundation

/// Sun position and rise/set times computed locally with the NOAA solar calculator equations
/// (Meeus-based, accurate to about a minute for latitudes below ±72°). No network needed.
public enum WidgetSolar {
    /// Standard elevation for sunrise/sunset: refraction plus the sun's apparent radius.
    public static let horizon = -0.833
    /// Golden hour: the sun is below this elevation (but above the horizon).
    public static let goldenHour = 6.0
    /// Civil twilight ends at -6°.
    public static let civilTwilight = -6.0

    public enum Polar: Equatable, Sendable { case alwaysUp, alwaysDown }

    public struct Day: Equatable, Sendable {
        public var solarNoon: Date
        public var sunrise: Date?
        public var sunset: Date?
        /// End of the morning golden hour (sun reaches +6°).
        public var morningGoldenEnd: Date?
        /// Start of the evening golden hour (sun drops below +6°).
        public var eveningGoldenStart: Date?
        public var civilDawn: Date?
        public var civilDusk: Date?
        /// Non-nil when the sun never rises or never sets on this day.
        public var polar: Polar?

        /// Seconds between sunrise and sunset (24h for polar day, 0 for polar night).
        public var dayLength: TimeInterval {
            if let sunrise, let sunset { return sunset.timeIntervalSince(sunrise) }
            return polar == .alwaysUp ? 86_400 : 0
        }
    }

    // MARK: Public API

    /// Solar events for the calendar day containing `date` in `timeZone`.
    public static func day(for date: Date, latitude: Double, longitude: Double, timeZone: TimeZone = .current) -> Day {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        let start = cal.startOfDay(for: date)
        let localNoon = start.addingTimeInterval(12 * 3600)
        let noon = solarNoon(near: localNoon, longitude: longitude)

        func event(_ elevation: Double, rising: Bool) -> Date? {
            time(ofElevation: elevation, rising: rising, solarNoon: noon, latitude: latitude, longitude: longitude)
        }

        var day = Day(solarNoon: noon,
                      sunrise: event(horizon, rising: true),
                      sunset: event(horizon, rising: false),
                      morningGoldenEnd: event(goldenHour, rising: true),
                      eveningGoldenStart: event(goldenHour, rising: false),
                      civilDawn: event(civilTwilight, rising: true),
                      civilDusk: event(civilTwilight, rising: false),
                      polar: nil)
        if day.sunrise == nil || day.sunset == nil {
            day.polar = elevation(at: noon, latitude: latitude, longitude: longitude) > horizon ? .alwaysUp : .alwaysDown
            day.sunrise = nil
            day.sunset = nil
        }
        return day
    }

    /// Geometric sun elevation in degrees (no refraction) at an instant.
    public static func elevation(at date: Date, latitude: Double, longitude: Double) -> Double {
        let p = params(julianCentury(date))
        let utcMinutes = minutesSinceUTCMidnight(date)
        var trueSolarTime = (utcMinutes + p.eqTime + 4 * longitude).truncatingRemainder(dividingBy: 1440)
        if trueSolarTime < 0 { trueSolarTime += 1440 }
        var hourAngle = trueSolarTime / 4 - 180
        if hourAngle < -180 { hourAngle += 360 }
        let lat = rad(latitude), decl = rad(p.declination)
        let cosZenith = sin(lat) * sin(decl) + cos(lat) * cos(decl) * cos(rad(hourAngle))
        let zenith = deg(acos(min(1, max(-1, cosZenith))))
        return 90 - zenith
    }

    // MARK: Internals

    struct Params { var declination: Double; var eqTime: Double }

    static func solarNoon(near approx: Date, longitude: Double) -> Date {
        var t = approx
        for _ in 0..<3 {
            let p = params(julianCentury(t))
            let midnight = utcMidnight(of: t)
            var noon = midnight.addingTimeInterval((720 - 4 * longitude - p.eqTime) * 60)
            let diff = noon.timeIntervalSince(approx)
            if diff > 12 * 3600 { noon.addTimeInterval(-86_400) }
            if diff < -12 * 3600 { noon.addTimeInterval(86_400) }
            t = noon
        }
        return t
    }

    static func time(ofElevation elevation: Double, rising: Bool, solarNoon: Date,
                     latitude: Double, longitude: Double) -> Date? {
        var t = solarNoon
        for _ in 0..<3 {
            let p = params(julianCentury(t))
            guard let ha = hourAngle(elevation: elevation, latitude: latitude, declination: p.declination) else { return nil }
            // Re-anchor on the solar noon of the same day (eqTime drifts slowly) and step by the hour angle.
            let noon = self.solarNoon(near: solarNoon, longitude: longitude)
            t = noon.addingTimeInterval((rising ? -1 : 1) * ha * 4 * 60)
        }
        return t
    }

    /// Hour angle in degrees at which the sun reaches `elevation`, or nil if it never does.
    static func hourAngle(elevation: Double, latitude: Double, declination: Double) -> Double? {
        let lat = rad(latitude), decl = rad(declination)
        let cosHA = (sin(rad(elevation)) - sin(lat) * sin(decl)) / (cos(lat) * cos(decl))
        guard cosHA >= -1, cosHA <= 1 else { return nil }
        return deg(acos(cosHA))
    }

    static func params(_ jc: Double) -> Params {
        let l0 = (280.46646 + jc * (36000.76983 + jc * 0.0003032)).truncatingRemainder(dividingBy: 360)
        let m = 357.52911 + jc * (35999.05029 - 0.0001537 * jc)
        let e = 0.016708634 - jc * (0.000042037 + 0.0000001267 * jc)
        let c = sin(rad(m)) * (1.914602 - jc * (0.004817 + 0.000014 * jc))
            + sin(rad(2 * m)) * (0.019993 - 0.000101 * jc)
            + sin(rad(3 * m)) * 0.000289
        let trueLong = l0 + c
        let omega = 125.04 - 1934.136 * jc
        let appLong = trueLong - 0.00569 - 0.00478 * sin(rad(omega))
        let meanObliq = 23 + (26 + (21.448 - jc * (46.815 + jc * (0.00059 - jc * 0.001813))) / 60) / 60
        let obliq = meanObliq + 0.00256 * cos(rad(omega))
        let decl = deg(asin(sin(rad(obliq)) * sin(rad(appLong))))
        let y = pow(tan(rad(obliq / 2)), 2)
        let eq = y * sin(2 * rad(l0)) - 2 * e * sin(rad(m)) + 4 * e * y * sin(rad(m)) * cos(2 * rad(l0))
            - 0.5 * y * y * sin(4 * rad(l0)) - 1.25 * e * e * sin(2 * rad(m))
        return Params(declination: decl, eqTime: 4 * deg(eq))
    }

    static func julianCentury(_ date: Date) -> Double {
        let jd = date.timeIntervalSince1970 / 86_400 + 2_440_587.5
        return (jd - 2_451_545) / 36_525
    }

    static func utcMidnight(of date: Date) -> Date {
        let s = date.timeIntervalSince1970
        return Date(timeIntervalSince1970: (s / 86_400).rounded(.down) * 86_400)
    }

    static func minutesSinceUTCMidnight(_ date: Date) -> Double {
        date.timeIntervalSince(utcMidnight(of: date)) / 60
    }

    static func rad(_ d: Double) -> Double { d * .pi / 180 }
    static func deg(_ r: Double) -> Double { r * 180 / .pi }
}
