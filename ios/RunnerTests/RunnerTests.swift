import Foundation

// Run the same fixtures as an XCTest or on a Mac with only Command Line Tools.
// This suite never starts an editor or accesses an event store.
private func calendarFailures() -> [String] {
  let start: Int64 = 1_798_757_100_000
  let minute: Int64 = 60_000
  let limit: Int64 = 7 * 24 * 60 * minute
  let full = String(repeating: "文", count: 198) + "🌕"
  let valid: [String: Any] = [
    "title": full, "location": "302", "start": start, "end": start + 90 * minute,
    "reminderMinutes": Int32(15)
  ]
  var failures = [String]()
  guard let draft = CalendarDraft(valid), draft.title == full, draft.location == "302",
        draft.start == Date(timeIntervalSince1970: Double(start) / 1000),
        draft.end.timeIntervalSince(draft.start) == 90 * 60,
        draft.alarmOffset == -900 else { return ["valid"] }

  let minimal: [String: Any] = ["title": "x", "start": Int32(-1), "end": 0]
  if let brief = CalendarDraft(minimal) {
    if brief.location != "" || brief.alarmOffset != nil { failures.append("defaults") }
  } else { failures.append("short") }

  for (value, offset) in [(NSNull() as Any, nil as Double?),
                          (Int32(0) as Any, 0.0), (Int64(10080) as Any, -604800.0)] {
    var copy = valid
    copy["reminderMinutes"] = value
    copy["location"] = full
    copy["end"] = start + limit
    if let event = CalendarDraft(copy) {
      if event.alarmOffset != offset || event.location != full { failures.append("bounds") }
    } else { failures.append("limits") }
  }

  let invalid: [(String, Any)] = [
    ("title", "  \n"), ("title", full + "x"), ("title", 9), ("title", NSNull()),
    ("location", full + "x"), ("location", false), ("start", 0.5), ("start", NSNull()),
    ("start", start + 90 * minute), ("end", start), ("end", start - 1),
    ("end", start + limit + 1), ("end", String(start + minute)),
    ("reminderMinutes", -1), ("reminderMinutes", 10081), ("reminderMinutes", false),
    ("reminderMinutes", 1.0), ("reminderMinutes", "15")
  ]
  for (index, item) in invalid.enumerated() {
    var copy = valid
    copy[item.0] = item.1
    if CalendarDraft(copy) != nil { failures.append("invalid \(index)") }
  }

  let invalidPairs: [(Any, Any)] = [
    (false, 1), (0, true), (1.0, 2.0), (Double.nan, 1),
    (Int64.min, Int64.max), (Int64.max - 1, Int64.max)
  ]
  for (index, pair) in invalidPairs.enumerated() {
    let data: [String: Any] = ["title": "x", "start": pair.0, "end": pair.1]
    if CalendarDraft(data) != nil { failures.append("timestamp \(index)") }
  }
  if CalendarDraft([]) != nil || CalendarDraft(nil) != nil { failures.append("envelope") }
  return failures
}

#if NIANXIA_HOST_CHECK
@main
private struct CalendarCheck {
  static func main() {
    let failures = calendarFailures()
    precondition(failures.isEmpty, "calendar failures: \(failures)")
  }
}
#else
import XCTest

final class RunnerTests: XCTestCase {
  func testCalendarDraft() {
    XCTAssertEqual(calendarFailures(), [])
  }
}
#endif
