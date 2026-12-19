import Foundation

/// Validate the StandardMessageCodec payload before presenting EventKit.
/// Match Dart and Android lengths in UTF-16, including emoji in note titles.
struct CalendarDraft {
  let title: String
  let location: String
  let start: Date
  let end: Date
  let alarmOffset: TimeInterval?

  private static func integer(_ value: Any?) -> Int64? {
    // NSNumber also represents booleans and floating point values. The
    // Flutter codec sends integers as signed 32-bit or 64-bit numbers.
    guard let number = value as? NSNumber,
          ["i", "q"].contains(String(cString: number.objCType)) else { return nil }
    return number.int64Value
  }

  init?(_ arguments: Any?) {
    guard let values = arguments as? [String: Any],
          let title = values["title"] as? String,
          !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          title.utf16.count <= 200 else { return nil }
    self.title = title
    if let raw = values["location"], !(raw is NSNull) {
      guard let place = raw as? String, place.utf16.count <= 200 else { return nil }
      location = place
    } else {
      location = ""
    }

    // Bound both values to Dart DateTime before subtracting, even if a
    // malformed channel payload contains an Int64 extreme.
    let limit: Int64 = 8_640_000_000_000_000
    guard let begin = Self.integer(values["start"]), let finish = Self.integer(values["end"]),
          begin >= -limit, finish <= limit, finish > begin,
          finish - begin <= 604_800_000 else { return nil }
    start = Date(timeIntervalSince1970: Double(begin) / 1000)
    end = Date(timeIntervalSince1970: Double(finish) / 1000)
    if let raw = values["reminderMinutes"], !(raw is NSNull) {
      guard let minutes = Self.integer(raw), (0...10080).contains(minutes) else { return nil }
      alarmOffset = -TimeInterval(minutes) * 60
    } else {
      alarmOffset = nil
    }
  }
}
