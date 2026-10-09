import SwiftUI
import WidgetKit
import AppIntents

#if DEBUG || GROO_DEV
private let grooAppGroup = "group.com.gracenote.graceNote.dev.widgets"
#else
private let grooAppGroup = "group.com.gracenote.graceNote.widgets"
#endif
private let grooPayloadKey = "prayer_widget_payload"

struct GrooPrayer: Codable, Identifiable {
  let id: String
  let name: String
  let content: String
}

struct GrooPrayerWidgetPayload: Codable {
  let weekStart: String
  let weekLabel: String
  let groupName: String
  let days: [Bool]
  let entries: [GrooPrayer]
  let hasMore: Bool?
  let latestPreview: GrooLatestPrayerPreview?

  enum CodingKeys: String, CodingKey {
    case weekStart = "week_start"
    case weekLabel = "week_label"
    case groupName = "group_name"
    case days
    case entries
    case hasMore = "has_more"
    case latestPreview = "latest_preview"
  }

  static let placeholder = GrooPrayerWidgetPayload(
    weekStart: "",
    weekLabel: "이번 주 기도",
    groupName: "",
    days: Array(repeating: false, count: 7),
    entries: [],
    hasMore: false,
    latestPreview: nil,
  )
}

struct GrooLatestPrayerPreview: Codable {
  let weekStart: String
  let weekLabel: String
  let entries: [GrooPrayer]
  let hasMore: Bool?

  enum CodingKeys: String, CodingKey {
    case weekStart = "week_start"
    case weekLabel = "week_label"
    case entries
    case hasMore = "has_more"
  }
}

struct GrooPrayerWidgetEntry: TimelineEntry {
  let date: Date
  let payload: GrooPrayerWidgetPayload
  let isPlaceholder: Bool
  let showLatest: Bool
  var prayerIndex: Int = 0
  var displayAll: Bool = false
}

struct GrooPrayerWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> GrooPrayerWidgetEntry {
    GrooPrayerWidgetEntry(
      date: Date(),
      payload: .placeholder,
      isPlaceholder: true,
      showLatest: false,
    )
  }

  func getSnapshot(
    in context: Context,
    completion: @escaping (GrooPrayerWidgetEntry) -> Void
  ) {
    completion(loadEntry(family: context.family))
  }

  func getTimeline(
    in context: Context,
    completion: @escaping (Timeline<GrooPrayerWidgetEntry>) -> Void
  ) {
    let now = Date()
    let interval = GrooWidgetRotation.minutes(UserDefaults(suiteName: grooAppGroup)) * 60
    // Supply known local content up front; rotating never performs a network request.
    let entries = (0...48).map { step in
      loadEntry(at: now.addingTimeInterval(Double(step * interval)), family: context.family)
    }
    completion(Timeline(entries: entries, policy: .atEnd))
  }

  private func loadEntry(at date: Date = Date(), family: WidgetFamily) -> GrooPrayerWidgetEntry {
    let defaults = UserDefaults(suiteName: grooAppGroup)
    let isEnabled = defaults?.bool(forKey: "prayer_widget_enabled") == true
    var showLatest = defaults?.bool(forKey: "prayer_widget_show_latest") == true
    if !isEnabled {
      return GrooPrayerWidgetEntry(
        date: Date(),
        payload: .placeholder,
        isPlaceholder: true,
        showLatest: false,
      )
    }
    guard
      let raw = defaults?.string(forKey: grooPayloadKey),
      let sourceData = raw.data(using: .utf8),
      let source = try? JSONSerialization.jsonObject(with: sourceData) as? [String: Any],
      let data = try? JSONSerialization.data(withJSONObject: GrooWidgetWeek.normalized(source, at: date)),
      let payload = try? JSONDecoder().decode(GrooPrayerWidgetPayload.self, from: data)
    else {
      return GrooPrayerWidgetEntry(
        date: Date(),
        payload: .placeholder,
        isPlaceholder: false,
        showLatest: showLatest,
      )
    }

    if source["week_start"] as? String != payload.weekStart { showLatest = false }
    let prayers = payload.entries.isEmpty && showLatest
        ? (payload.latestPreview?.entries ?? []) : payload.entries
    let week = payload.entries.isEmpty && showLatest
        ? (payload.latestPreview?.weekStart ?? payload.weekStart) : payload.weekStart
    let identity = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["profile_id"] as? String ?? ""
    let scope = identity + ":" + payload.groupName + ":" + week + ":" + prayers.map(\.id).joined(separator: ",")
    if defaults?.string(forKey: "prayer_widget_rotation_scope") != scope {
      defaults?.set(scope, forKey: "prayer_widget_rotation_scope")
      defaults?.set(Date().timeIntervalSince1970, forKey: "prayer_widget_rotation_anchor")
      defaults?.set(0, forKey: "prayer_widget_rotation_offset")
    }
    let displayAll = defaults?.string(forKey: "prayer_widget_display_mode") == "all"
    let pageSize = family == .systemLarge ? 4 : (family == .systemMedium ? 2 : 1)
    let itemCount = displayAll ? max(1, (prayers.count + pageSize - 1) / pageSize) : prayers.count
    let index = GrooWidgetRotation.index(
      at: displayAll ? 0 : date.timeIntervalSince1970,
      anchor: defaults?.double(forKey: "prayer_widget_rotation_anchor") ?? date.timeIntervalSince1970,
      minutes: GrooWidgetRotation.minutes(defaults),
      offset: defaults?.integer(forKey: "prayer_widget_rotation_offset") ?? 0,
      count: itemCount)
    return GrooPrayerWidgetEntry(
      date: date, payload: payload, isPlaceholder: false,
      showLatest: showLatest, prayerIndex: index, displayAll: displayAll)

  }
}

// Normalize cached content without a server call when the Seoul week changes.
enum GrooWidgetWeek {
  static func normalized(_ original: [String: Any], at date: Date) -> [String: Any] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let weekday = calendar.component(.weekday, from: date) - 1
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    let week = formatter.string(from: calendar.date(byAdding: .day, value: -weekday, to: date)!)
    guard let stored = original["week_start"] as? String, !stored.isEmpty, stored < week else { return original }
    var result = original
    if let entries = original["entries"] as? [[String: Any]], !entries.isEmpty {
      result["latest_preview"] = ["week_start": stored,
          "week_label": original["week_label"] as? String ?? "최근 주차", "entries": entries, "has_more": false]
    }
    result["week_start"] = week
    result["week_label"] = "이번 주"
    result["entries"] = [[String: Any]]()
    result["days"] = Array(repeating: false, count: 7)
    return result
  }

  static func refreshStored(_ defaults: UserDefaults) {
    guard let raw = defaults.string(forKey: grooPayloadKey), let data = raw.data(using: .utf8),
          let source = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
    let result = normalized(source, at: Date())
    guard result["week_start"] as? String != source["week_start"] as? String,
          let updated = try? JSONSerialization.data(withJSONObject: result) else { return }
    defaults.set(String(data: updated, encoding: .utf8), forKey: grooPayloadKey)
    defaults.set(false, forKey: "prayer_widget_show_latest")
  }
}

// Pure selection policy shared by timeline generation and regression tests.
enum GrooWidgetRotation {
  static func minutes(_ defaults: UserDefaults?) -> Int {
    let value = defaults?.integer(forKey: "prayer_widget_rotation_minutes") ?? 30
    return [30, 60, 120].contains(value) ? value : 30
  }

  static func index(at now: TimeInterval, anchor: TimeInterval, minutes: Int, offset: Int, count: Int) -> Int {
    guard count > 0 else { return 0 }
    let step = Int(max(0, now - anchor) / Double(max(30, minutes) * 60))
    return ((step + offset) % count + count) % count
  }
}

struct GrooPrayerWidgetView: View {
  let entry: GrooPrayerWidgetEntry
  @Environment(\.widgetFamily) private var family
  private let teal = Color(red: 0.086, green: 0.529, blue: 0.478)
  private let ink = Color(red: 0.09, green: 0.13, blue: 0.20)
  private var small: Bool { family == .systemSmall }
  private var compact: Bool { family != .systemLarge }
  private var showingLatest: Bool {
    entry.payload.entries.isEmpty && entry.showLatest && !(entry.payload.latestPreview?.entries.isEmpty ?? true)
  }
  private var prayers: [GrooPrayer] {
    showingLatest ? (entry.payload.latestPreview?.entries ?? []) : entry.payload.entries
  }
  private var weekLabel: String {
    showingLatest ? (entry.payload.latestPreview?.weekLabel ?? entry.payload.weekLabel) : entry.payload.weekLabel
  }

  var body: some View {
    if #available(iOSApplicationExtension 17.0, *) {
      content.containerBackground(.white, for: .widget)
    } else {
      content.background(.white)
    }
  }

  private var pageSize: Int { entry.displayAll ? (family == .systemLarge ? 4 : (small ? 1 : 2)) : 1 }
  private var pageCount: Int { max(1, (prayers.count + pageSize - 1) / pageSize) }
  private var pageIndex: Int { entry.prayerIndex % pageCount }
  private var visiblePrayers: [GrooPrayer] {
    Array(prayers.dropFirst(pageIndex * pageSize).prefix(pageSize))
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: compact ? 3 : 8) {
      HStack(alignment: .top, spacing: 4) {
        VStack(alignment: .leading, spacing: 2) {
          Text("우리 조 기도").font(.system(size: compact ? 14 : 17, weight: .bold))
          Text([entry.payload.groupName, weekLabel].filter { !$0.isEmpty }.joined(separator: " · "))
            .font(.system(size: compact ? 10 : 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer(minLength: 0)
        if !prayers.isEmpty && pageCount > 1 {
          if #available(iOSApplicationExtension 17.0, *) {
            Button(intent: NextPrayerIntent()) {
              VStack(spacing: 2) {
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold))
                Text("\(pageIndex + 1)/\(pageCount)").font(.system(size: 9)).monospacedDigit()
              }.frame(width: compact ? 28 : 40, height: compact ? 32 : 40)
                .background(teal.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
            }.buttonStyle(.plain).foregroundStyle(teal)
              .accessibilityLabel(entry.displayAll ? "다음 기도 목록" : "다음 조원")
          }
        }
      }
      if entry.isPlaceholder {
        Spacer(minLength: 0)
        Link("위젯 켜기", destination: URL(string: "groo://widget/more/notifications?homeWidget=1")!)
          .font(.system(size: 13, weight: .semibold)).foregroundStyle(teal)
        Spacer(minLength: 0)
      } else {
        if prayers.isEmpty {
          Text("이번 주 기도제목이 아직 없어요")
            .font(.system(size: small ? 11 : 14)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        } else {
          Group {
            if family == .systemMedium && entry.displayAll {
              HStack(alignment: .top, spacing: 12) {
                ForEach(visiblePrayers) { prayer in prayerCard(prayer) }
              }
            } else {
              VStack(alignment: .leading, spacing: 8) {
                ForEach(visiblePrayers) { prayer in prayerCard(prayer) }
              }
            }
          }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        dayTracker
        HStack(spacing: 6) {
          if prayers.isEmpty {
            if #available(iOSApplicationExtension 17.0, *), !(entry.payload.latestPreview?.entries.isEmpty ?? true) {
              Button(intent: ToggleLatestPrayerIntent(showLatest: true)) { actionLabel("최근 보기", primary: false) }.buttonStyle(.plain)
            }
            Link(destination: URL(string: "groo://widget/record?homeWidget=1")!) { actionLabel("기록하기", primary: true) }
          } else if #available(iOSApplicationExtension 17.0, *) {
            if showingLatest {
              Button(intent: ToggleLatestPrayerIntent(showLatest: false)) { actionLabel("이번 주", primary: false) }.buttonStyle(.plain)
            }
            Button(intent: MarkPrayerDayIntent()) {
              actionLabel(todayIsChecked ? "기도 완료 · 취소" : "오늘 기도하기", primary: !todayIsChecked)
            }.buttonStyle(.plain)
          }
        }
      }
    }
    .foregroundStyle(ink)
    .padding(compact ? 9 : 14)
    .privacySensitive()
    .widgetURL(URL(string: "groo://widget/prayer?homeWidget=1"))
  }

  private func prayerCard(_ prayer: GrooPrayer) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(prayer.name).font(.system(size: small ? 12 : (compact ? 13 : 15), weight: .semibold)).lineLimit(1)
      Text(prayer.content).font(.system(size: small ? 11 : (compact ? 12 : 14)))
        .lineLimit(compact ? 2 : (entry.displayAll ? 2 : 10))
        .foregroundStyle(ink.opacity(0.8))
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func actionLabel(_ title: String, primary: Bool) -> some View {
    Text(title).font(.system(size: compact ? 11 : 13, weight: .semibold)).lineLimit(1)
      .foregroundStyle(primary ? .white : teal)
      .frame(maxWidth: .infinity, minHeight: compact ? 30 : 40)
      .background(primary ? teal : teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
  }

  private var dayTracker: some View {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let today = calendar.component(.weekday, from: entry.date) - 1
    let sunday = calendar.date(byAdding: .day, value: -today, to: entry.date)!
    return HStack(spacing: small ? 2 : 4) {
      ForEach(0..<7, id: \.self) { index in
        let done = index < entry.payload.days.count && entry.payload.days[index]
        let date = calendar.date(byAdding: .day, value: index, to: sunday)!
        VStack(spacing: 3) {
          Text(["일", "월", "화", "수", "목", "금", "토"][index])
            .font(.system(size: compact ? 10 : 12, weight: index == today ? .bold : .medium))
            .foregroundStyle(index == today ? teal : .secondary)
          Text(done ? "✓" : "\(calendar.component(.day, from: date))")
            .font(.system(size: compact ? 11 : 13, weight: .semibold)).monospacedDigit()
            .foregroundStyle(done ? .white : (index == today ? teal : ink.opacity(0.6)))
            .frame(maxWidth: .infinity, minHeight: compact ? 19 : 28)
            .background(done ? teal : teal.opacity(0.05), in: Circle())
            .overlay(Circle().stroke(index == today && !done ? teal : .clear, lineWidth: 1))
        }.frame(maxWidth: .infinity)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("\(calendar.component(.day, from: date))일 " + (done ? "기도 완료" : "아직 기도 표시 없음"))
      }
    }.padding(.vertical, compact ? 1 : 4)
  }

  private var todayIsChecked: Bool {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let index = calendar.component(.weekday, from: entry.date) - 1
    return index < entry.payload.days.count && entry.payload.days[index]
  }
}

@available(iOSApplicationExtension 17.0, *)
struct NextPrayerIntent: AppIntent {
  static var title: LocalizedStringResource = "다음 조원 기도제목"
  static var openAppWhenRun = false
  init() {}
  func perform() async throws -> some IntentResult {
    guard let defaults = UserDefaults(suiteName: grooAppGroup),
          defaults.bool(forKey: "prayer_widget_enabled") else { return .result() }
    defaults.set(defaults.integer(forKey: "prayer_widget_rotation_offset") + 1,
                 forKey: "prayer_widget_rotation_offset")
    WidgetCenter.shared.reloadTimelines(ofKind: "GrooPrayerWidget")
    return .result()
  }
}

@available(iOSApplicationExtension 17.0, *)
struct ToggleLatestPrayerIntent: AppIntent {
  static var title: LocalizedStringResource = "최근 기도제목 전환"
  static var openAppWhenRun = false
  @Parameter(title: "최근 기도제목 보기") var showLatest: Bool

  init() {}
  init(showLatest: Bool) { self.showLatest = showLatest }

  func perform() async throws -> some IntentResult {
    if let defaults = UserDefaults(suiteName: grooAppGroup) {
      GrooWidgetWeek.refreshStored(defaults)
      defaults.set(showLatest, forKey: "prayer_widget_show_latest")
    }
    WidgetCenter.shared.reloadTimelines(ofKind: "GrooPrayerWidget")
    return .result()
  }
}

@available(iOSApplicationExtension 17.0, *)
struct MarkPrayerDayIntent: AppIntent {
  static var title: LocalizedStringResource = "오늘 기도 체크"
  static var openAppWhenRun = false

  init() {}

  func perform() async throws -> some IntentResult {
    guard let defaults = UserDefaults(suiteName: grooAppGroup),
          defaults.bool(forKey: "prayer_widget_enabled") else { return .result() }
    GrooWidgetWeek.refreshStored(defaults)
    // Even a tap on a just-expired timeline must reveal the new empty week.
    defer { WidgetCenter.shared.reloadTimelines(ofKind: "GrooPrayerWidget") }
    guard let raw = defaults.string(forKey: grooPayloadKey),
          let data = raw.data(using: .utf8),
          var payload = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let profileId = payload["profile_id"] as? String,
          !profileId.isEmpty else { return .result() }

    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
    let now = Date()
    let dayIndex = calendar.component(.weekday, from: now) - 1
    let formatter = DateFormatter()
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = "yyyy-MM-dd"
    let dayDate = formatter.string(from: now)
    let weekStart = formatter.string(from: calendar.date(byAdding: .day, value: -dayIndex, to: now)!)
    guard payload["week_start"] as? String == weekStart else { return .result() }

    var entries = payload["entries"] as? [[String: Any]] ?? []
    if entries.isEmpty && defaults.bool(forKey: "prayer_widget_show_latest") {
      let latest = payload["latest_preview"] as? [String: Any] ?? [:]
      entries = latest["entries"] as? [[String: Any]] ?? []
    }
    guard !entries.isEmpty else { return .result() }

    var pending = (defaults.string(forKey: "prayer_widget_pending_days")
      .flatMap { $0.data(using: .utf8) }
      .flatMap { try? JSONSerialization.jsonObject(with: $0) as? [[String: Any]] }) ?? []
    var days = payload["days"] as? [Bool] ?? Array(repeating: false, count: 7)
    while days.count < 7 { days.append(false) }
    let checked = !days[dayIndex]
    pending.removeAll(where: { $0["day_date"] as? String == dayDate })
    guard pending.count < 14 else { return .result() }
    pending.append([
      "profile_id": profileId,
      "week_start": weekStart,
      "day_date": dayDate,
      "checked": checked,
    ])
    days[dayIndex] = checked
    payload["days"] = days
    defaults.set(String(data: try JSONSerialization.data(withJSONObject: payload), encoding: .utf8),
                 forKey: grooPayloadKey)
    defaults.set(String(data: try JSONSerialization.data(withJSONObject: pending), encoding: .utf8),
                 forKey: "prayer_widget_pending_days")
    WidgetCenter.shared.reloadTimelines(ofKind: "GrooPrayerWidget")
    return .result()
  }
}

@main
struct GrooPrayerWidget: Widget {
  let kind = "GrooPrayerWidget"

  var body: some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: GrooPrayerWidgetProvider()) { entry in
      GrooPrayerWidgetView(entry: entry)
    }
    .configurationDisplayName("이번 주 기도")
    .description("공개된 조원 기도제목과 일주일 기도 기록을 보여 줍니다.")
    .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
    .contentMarginsDisabled()
  }
}
