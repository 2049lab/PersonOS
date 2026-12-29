import Foundation

extension SessionReadings.Session {
    /// File each summary once, on its start day. A narrower window can also
    /// find a continuation, but a quiet day between two turns is not activity.
    func readingDate(in interval: DateInterval?) -> Date? {
        guard let interval else { return first }
        guard first < interval.end, end >= interval.start else { return nil }
        if first >= interval.start { return first }

        // The final turn and cited replies may fall outside the user-turn index.
        var date = end
        if let turn = activityTimes.first(where: { $0 >= interval.start }) {
            date = min(date, turn)
        }
        for ref in refs where ref.date >= interval.start {
            date = min(date, ref.date)
        }
        return date < interval.end ? date : nil
    }
}
