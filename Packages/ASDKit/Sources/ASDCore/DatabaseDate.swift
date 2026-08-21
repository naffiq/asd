import Foundation

extension Date {
    /// The same instant, rounded to the precision the database can actually store.
    ///
    /// SQLite keeps dates as `yyyy-MM-dd HH:mm:ss.SSS`, so anything finer than a millisecond is
    /// lost on write. Without rounding up front, a record never equals its own reloaded copy —
    /// which quietly breaks equality checks, change detection and every `==` in a test.
    public var truncatedToStorablePrecision: Date {
        let milliseconds = (timeIntervalSinceReferenceDate * 1000).rounded()
        return Date(timeIntervalSinceReferenceDate: milliseconds / 1000)
    }

    /// "Now", at storable precision. The default for every record's timestamps.
    public static var storableNow: Date {
        Date().truncatedToStorablePrecision
    }
}
