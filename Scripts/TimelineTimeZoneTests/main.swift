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
print(failures == 0 ? "ALL PASSED" : "\(failures) FAILED")
exit(failures == 0 ? 0 : 1)
