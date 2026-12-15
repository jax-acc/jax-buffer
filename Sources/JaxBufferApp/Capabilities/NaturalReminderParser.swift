import Foundation

public struct ParsedNaturalReminder: Equatable, Sendable {
  public let title: String
  public let trigger: ScheduleTriggerKind
  public let urgency: String
  public let confirmationSummary: String
}

public enum NaturalReminderParser {
  private static let countdown = try! NSRegularExpression(
    pattern: #"^(半小时|\d{1,3}\s*小时(?:\s*\d{1,2}\s*分(?:钟)?)?|\d{1,4}\s*分(?:钟)?)\s*[以之]?后\s*(?:提醒|叫)\s*我?\s*(.+)$"#
  )
  private static let english = try! NSRegularExpression(
    pattern: #"^remind me in\s+(\d{1,4})\s*(min(?:ute)?s?|hours?|hrs?)\s+to\s+(.+)$"#,
    options: .caseInsensitive
  )
  private static let clock = try! NSRegularExpression(
    pattern: #"^(每天|每日|今天|明天)?\s*(凌晨|早上|上午|中午|下午|傍晚|晚上|今晚)?\s*(\d{1,2})(?:[:：](\d{2})|点(?:(半)|(\d{1,2})分?)?)\s*(?:提醒|叫)\s*我?\s*(.+)$"#
  )
  private static let numbers = try! NSRegularExpression(pattern: #"\d+"#)
  private static let strictWords = [
    "站会", "开会", "会议", "外卖", "快递", "吃药", "截止", "死线", "强提醒", "准时",
    "别忘", "面试", "上线", "抢票", "打卡", "meeting", "deadline", "urgent",
  ]

  public static func parse(
    _ text: String, now: Date = Date(), calendar: Calendar = .current
  ) -> ParsedNaturalReminder? {
    let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let lower = input.lowercased()
    let urgency = strictWords.contains { lower.contains($0) } ? "strict" : "gentle"

    if let parts = captures(countdown, input) {
      let expression = parts[1]
      let values = numbers.matches(in: expression, range: NSRange(expression.startIndex..., in: expression))
        .compactMap { Range($0.range, in: expression).flatMap { Int(expression[$0]) } }
      let minutes: Int
      if expression == "半小时" {
        minutes = 30
      } else if expression.contains("小时") {
        let extra = values.dropFirst().first ?? 0
        guard extra < 60 else { return nil }
        minutes = (values.first ?? 0) * 60 + extra
      } else {
        minutes = values.first ?? 0
      }
      return makeCountdown(parts[2], minutes: minutes, urgency: urgency, now: now)
    }
    if let parts = captures(english, input), let amount = Int(parts[1]) {
      let minutes = amount * (parts[2].lowercased().hasPrefix("h") ? 60 : 1)
      return makeCountdown(parts[3], minutes: minutes, urgency: urgency, now: now)
    }
    guard let parts = captures(clock, input), var hour = Int(parts[3]) else { return nil }
    let minute = parts[5].isEmpty ? (Int(parts[4]) ?? Int(parts[6]) ?? 0) : 30
    guard hour < 24, minute < 60 else { return nil }
    switch parts[2] {
    case "下午", "傍晚", "晚上", "今晚":
      if hour < 12 { hour += 12 }
    case "中午" where hour < 11: hour += 12
    case "凌晨" where hour == 12: hour = 0
    default: break
    }

    let label = String(format: "%02d:%02d", hour, minute)
    if parts[1] == "每天" || parts[1] == "每日" {
      return make(parts[7], .dailyClock(hour: hour, minute: minute, weekdays: []), urgency, "每天 \(label)，")
    }
    let explicitToday = parts[1] == "今天" || parts[2] == "今晚"
    let matching = DateComponents(hour: hour, minute: minute, second: 0)
    let start: Date
    if parts[1] == "明天" {
      guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) else { return nil }
      start = tomorrow.addingTimeInterval(-1)
    } else {
      start = now
    }
    guard let date = calendar.nextDate(after: start, matching: matching, matchingPolicy: .strict),
          !explicitToday || calendar.isDate(date, inSameDayAs: now) else { return nil }
    let day = calendar.isDate(date, inSameDayAs: now) ? "今天" : "明天"
    return make(parts[7], .oneShot(fireAtEpochMs: Int64(date.timeIntervalSince1970 * 1000)), urgency, "\(day) \(label)，")
  }

  private static func makeCountdown(_ title: String, minutes: Int, urgency: String, now: Date) -> ParsedNaturalReminder? {
    guard minutes > 0 else { return nil }
    let due = Int64(now.addingTimeInterval(Double(minutes) * 60).timeIntervalSince1970 * 1000)
    return make(title, .oneShot(fireAtEpochMs: due), urgency, "\(minutes) 分钟后，")
  }

  private static func make(_ title: String, _ trigger: ScheduleTriggerKind, _ urgency: String, _ summary: String) -> ParsedNaturalReminder? {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "。！？!?，,.")))
    guard !title.isEmpty, title != "我" else { return nil }
    return ParsedNaturalReminder(title: title, trigger: trigger, urgency: urgency, confirmationSummary: summary)
  }

  private static func captures(_ pattern: NSRegularExpression, _ input: String) -> [String]? {
    guard let match = pattern.firstMatch(in: input, range: NSRange(input.startIndex..., in: input)) else { return nil }
    return (0..<match.numberOfRanges).map { index in
      Range(match.range(at: index), in: input).map { String(input[$0]) } ?? ""
    }
  }
}
