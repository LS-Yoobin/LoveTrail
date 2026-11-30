import Foundation

private struct DayPlaceKey: Hashable {
    let date: Date
    let placeName: String
}

struct DaySection: Identifiable {
    let date: Date
    let placeName: String?
    let moments: [Moment]

    var id: String {
        "\(date.timeIntervalSince1970)_\(placeName ?? "")"
    }

    init(date: Date, placeName: String? = nil, moments: [Moment]) {
        self.date = date
        self.placeName = placeName
        self.moments = moments
    }

    /// Dates are shown, and moments grouped into days, in the phone's own time zone.
    /// Stored timestamps are absolute instants and never change; only how they are shown
    /// does. (They used to be shown in Los Angeles time everywhere: 16:32 in Seoul read
    /// "Thursday, Nov 26 • 11:32 PM", QA 2026-11-27.)
    var displayTitle: String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEEE, MMM d • h:mm a"
        formatter.timeZone = .autoupdatingCurrent
        let referenceDate = moments.first?.dateTaken ?? date
        return formatter.string(from: referenceDate)
    }

    var placeDisplay: String {
        if let place = placeName, !place.isEmpty {
            return place
        }
        return moments.compactMap(\.placeName).first ?? "Somewhere with you"
    }

    var isPlaceNameUserSet: Bool {
        moments.first?.isPlaceNameUserSet ?? false
    }

    /// Display string for UI (adds "Near" prefix when not user-picked).
    var formattedPlaceName: String? {
        guard let moment = moments.first else { return nil }
        let raw = moment.placeName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !raw.isEmpty else { return nil }
        return PlaceNameFormatting.displayName(raw: moment.placeName, isUserSet: moment.isPlaceNameUserSet) ?? raw
    }

    var timeDisplay: String {
        guard let firstMoment = moments.first else { return "" }
        let formatter = DateFormatter()
        formatter.dateFormat = "MMM d, yyyy • h:mm a"
        formatter.timeZone = .autoupdatingCurrent
        return formatter.string(from: firstMoment.dateTaken)
    }

    /// Latest capture time in this section; used for timeline ordering.
    var timelineSortDate: Date {
        moments.map(\.dateTaken).max() ?? date
    }

    static func grouped(from moments: [Moment]) -> [DaySection] {
        var calendar = Calendar.current
        calendar.timeZone = .autoupdatingCurrent

        let grouped = Dictionary(grouping: moments) { moment in
            DayPlaceKey(
                date: calendar.startOfDay(for: moment.dateTaken),
                placeName: moment.placeName ?? ""
            )
        }

        return grouped.map { key, dayMoments in
            DaySection(
                date: key.date,
                placeName: key.placeName.isEmpty ? nil : key.placeName,
                moments: dayMoments.sorted { $0.dateTaken < $1.dateTaken }
            )
        }
        .sorted { lhs, rhs in
            if lhs.timelineSortDate != rhs.timelineSortDate {
                return lhs.timelineSortDate > rhs.timelineSortDate
            }
            return lhs.id < rhs.id
        }
    }
}
