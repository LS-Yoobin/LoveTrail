import Foundation
// Only what DaySection reads from Moment / PlaceNameFormatting.
struct Moment {
    var dateTaken: Date
    var placeName: String? = nil
    var isPlaceNameUserSet = false
}
enum PlaceNameFormatting {
    static func displayName(raw: String?, isUserSet: Bool) -> String? { raw }
}
// Only what SpecialDate.migrateBirthdayEntries touches.
struct CoupleProfile { var specialDates: [SpecialDate] = [] }
