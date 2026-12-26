import Foundation
// Timeline dates are shown in the phone's time zone (QA 2026-11-27: 16:32 in Seoul showed
// as "Nov 26 11:32 PM"). Stored timestamps are never changed; only display and the
// day a moment is grouped under follow the device.
var failures = 0
func check(_ c: Bool, _ m: String) { print(c ? "  ok    \(m)" : "  FAIL  \(m)"); if !c { failures += 1 } }
func iso(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
/// Each zone runs in its own process (run.sh sets TZ): the process time zone is read once.
let zone = TimeZone.current.identifier
func inZone(_ id: String, _ body: () -> Void) { if id == zone { body() } }
print("process time zone: \(zone)")

let seoul1632 = iso("2026-11-27T07:32:01Z")          // 16:32 Fri in Seoul, 23:32 Thu in LA
print("T1 Seoul: shown as the Seoul time")
inZone("Asia/Seoul") {
    let s = DaySection.grouped(from: [Moment(dateTaken: seoul1632)])
    check(s.first?.displayTitle == "Friday, Nov 27 • 4:32 PM", "title \(s.first?.displayTitle ?? "-")")
    check(s.first?.timeDisplay == "Nov 27, 2026 • 4:32 PM", "time \(s.first?.timeDisplay ?? "-")")
}
print("T2 Los Angeles: same instant shown as LA time")
inZone("America/Los_Angeles") {
    let s = DaySection.grouped(from: [Moment(dateTaken: seoul1632)])
    check(s.first?.displayTitle == "Thursday, Nov 26 • 11:32 PM", "title \(s.first?.displayTitle ?? "-")")
}
print("T3 New York")
inZone("America/New_York") {
    let s = DaySection.grouped(from: [Moment(dateTaken: seoul1632)])
    check(s.first?.displayTitle == "Friday, Nov 27 • 2:32 AM", "title \(s.first?.displayTitle ?? "-")")
}
print("T4 day boundary in Seoul: 23:59 and 00:01 are different days; 00:01 and 08:00 the same")
inZone("Asia/Seoul") {
    let late = Moment(dateTaken: iso("2026-11-27T14:59:00Z"))      // 23:59 Fri Seoul
    let early = Moment(dateTaken: iso("2026-11-27T15:01:00Z"))     // 00:01 Sat Seoul
    let morning = Moment(dateTaken: iso("2026-11-27T23:00:00Z"))   // 08:00 Sat Seoul
    let s = DaySection.grouped(from: [late, early, morning])
    check(s.count == 2, "two day cards (got \(s.count))")
    let sat = s.first { $0.moments.count == 2 }
    check(sat?.displayTitle == "Saturday, Nov 28 • 12:01 AM", "Saturday card \(sat?.displayTitle ?? "-")")
    var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
    check(sat.map { cal.component(.hour, from: $0.date) } == 0, "card date is Seoul midnight")
}
print("T5 day boundary in LA for the same three moments")
inZone("America/Los_Angeles") {
    let s = DaySection.grouped(from: [Moment(dateTaken: iso("2026-11-27T14:59:00Z")), Moment(dateTaken: iso("2026-11-27T15:01:00Z")), Moment(dateTaken: iso("2026-11-27T23:00:00Z"))])
    check(s.count == 1, "one card in LA (all Fri Nov 27 there) (got \(s.count))")
}
print("T6 stored timestamps unchanged")
inZone("Asia/Seoul") {
    let m = Moment(dateTaken: seoul1632)
    check(DaySection.grouped(from: [m]).first?.moments.first?.dateTaken == seoul1632, "dateTaken untouched")
}

// MARK: Special dates share the photos' day boundaries (PR #3 review r4851361298)

var local = Calendar(identifier: .gregorian); local.timeZone = TimeZone(identifier: zone)!
var pacific = Calendar(identifier: .gregorian); pacific.timeZone = TimeZone(identifier: "America/Los_Angeles")!
/// Wall-clock time in the process time zone.
func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Date {
    local.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
}
func ymd(_ date: Date, _ calendar: Calendar) -> [Int] {
    let c = calendar.dateComponents([.year, .month, .day], from: date); return [c.year!, c.month!, c.day!]
}
/// The home feed order, as HomeView builds it (newest first).
func feed(_ sections: [DaySection], _ specials: [SpecialDate]) -> [String] {
    let items = sections.map { ("photo \($0.moments[0].placeName ?? "")", $0.timelineSortDate) }
        + specials.map { ($0.title, $0.timelineSortDate) }
    return HomeTimelineOrdering.sorted(items) {
        .init(date: $0.1, stableKey: $0.0, isProcessing: false, isBirthday: false)
    }.map(\.0)
}

print("T7 a photo and a special date with the same timestamp fall on the same day, on both sides of midnight and on DST days")
// Ordinary days, then the US and EU changeovers (spring and autumn).
for (y, m, d) in [(2026, 11, 28), (2026, 6, 15), (2026, 3, 8), (2026, 11, 1), (2026, 3, 29), (2026, 10, 25)] {
    for (h, min) in [(0, 1), (3, 30), (12, 0), (23, 59)] {
        let t = at(y, m, d, h, min)
        let photo = DaySection.grouped(from: [Moment(dateTaken: t)])[0]
        let special = SpecialDate(title: "Anniversary", date: t)
        if special.timelineSortDate != photo.date || ymd(special.timelineSortDate, local) != [y, m, d] {
            check(false, "\(y)-\(m)-\(d) \(h):\(min) photo day \(photo.date) special day \(special.timelineSortDate)")
        }
        if special.date != t { check(false, "special date's stored timestamp changed") }
    }
}
check(true, "checked 6 days x 4 times")

print("T8 feed order around midnight: a special date sorts with the photos of its own local day")
do {
    let sections = DaySection.grouped(from: [
        Moment(dateTaken: at(2026, 11, 27, 23, 59), placeName: "Fri 23:59"),
        Moment(dateTaken: at(2026, 11, 28, 0, 1), placeName: "Sat 00:01"),
        Moment(dateTaken: at(2026, 11, 28, 23, 59), placeName: "Sat 23:59"),
        Moment(dateTaken: at(2026, 11, 29, 0, 1), placeName: "Sun 00:01"),
    ])
    for (h, min) in [(0, 1), (12, 0), (23, 59)] {
        let order = feed(sections, [SpecialDate(title: "Sat special", date: at(2026, 11, 28, h, min))])
        check(order == ["photo Sun 00:01", "photo Sat 23:59", "photo Sat 00:01", "Sat special", "photo Fri 23:59"], "special at \(h):\(min): \(order)")
    }
}

print("T9 birthday: the day picked on this phone is the day shown, and the yearly reminder keeps that day (it runs on LA time)")
for (y, m, d) in [(2001, 6, 15), (2001, 1, 1), (1999, 12, 31), (2000, 2, 29), (2001, 4, 1), (2001, 10, 28)] {
    for (h, min) in [(0, 1), (9, 0), (17, 0), (23, 59)] {   // the wheel keeps the current time of day
        let stored = SpecialDate.localUserBirthday(title: "B", date: SpecialDate.normalizedTimelineDay(at(y, m, d, h, min)))
        if ymd(stored.date, local) != [y, m, d] { check(false, "picked \(y)-\(m)-\(d) \(h):\(min), shown \(ymd(stored.date, local))") }
        let snapshot = NotificationSnapshot(isPetAdopted: false, petName: nil, userNickname: nil, lastPetInteractionAt: nil,
            litterIsDirty: false, hunger: nil, thirst: nil, specialDates: [.init(id: "b", title: "B", date: stored.date)])
        let trigger = NotificationPlanner().plan(snapshot: snapshot, now: Date(), calendar: pacific).first?.trigger
        if trigger != .calendarAnnual(month: m, day: d, hour: 9, minute: 0) { check(false, "picked \(m)-\(d) \(h):\(min), reminder \(String(describing: trigger))") }
    }
}
check(true, "checked 6 birthdays x 4 times")

print("T10 a birthday stored by an earlier version (LA midnight) isn't moved by re-saving it, wherever the phone is")
do {
    let old = SpecialDate(id: SpecialDate.localUserBirthdayID, title: "B", date: pacific.date(from: DateComponents(year: 2001, month: 6, day: 15))!)
    check(SpecialDate.localUserBirthday(title: "New name", date: old.date, replacing: old).date == old.date, "unedited date kept as stored")
    if zone != "Pacific/Honolulu" { check(SpecialDate.normalizedTimelineDay(old.date) == old.date, "already in the stored form") }
    let edited = SpecialDate.localUserBirthday(title: "B", date: at(2001, 6, 20, 14, 0), replacing: old)
    check(ymd(edited.date, local) == [2001, 6, 20], "an edited date is saved: \(ymd(edited.date, local))")
}

print("T11 the phone changes time zone while the app runs: photos and special dates move to the new day boundaries together")
do {
    /// The system time zone, not `NSTimeZone.default`: `.autoupdatingCurrent` follows only that.
    func move(to id: String) { setenv("TZ", id, 1); tzset(); NSTimeZone.resetSystemTimeZone() }
    let t = at(2026, 11, 28, 0, 30)
    for id in ["Asia/Seoul", "America/Los_Angeles", "America/New_York", "Europe/Berlin"] {
        move(to: id)
        var there = Calendar(identifier: .gregorian); there.timeZone = TimeZone(identifier: id)!
        let photo = DaySection.grouped(from: [Moment(dateTaken: t)])[0]
        let special = SpecialDate(title: "Anniversary", date: t)
        check(photo.date == there.startOfDay(for: t) && special.timelineSortDate == photo.date, "now in \(id)")
    }
    move(to: zone)
}
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
