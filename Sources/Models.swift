import Foundation

struct WindowLimit: Codable {
  let remaining: Int
  let minutes: Int
  let reset: Date?
  init?(_ j: JSON) {
    guard let used = j["usedPercent"] as? NSNumber else { return nil }
    remaining = max(0, min(100, 100 - used.intValue))
    minutes = (j["windowDurationMins"] as? NSNumber)?.intValue ?? 0
    reset = (j["resetsAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue) }
  }
  var name: String {
    minutes == 10080
      ? "Неделя" : minutes == 0 ? "Лимит" : minutes % 60 == 0 ? "\(minutes/60) ч" : "\(minutes) мин"
  }
}
struct Profile: Identifiable, Codable {
  var id = UUID()
  var accountID: String?
  var email = ""
  var plan = ""
  var windows: [WindowLimit] = []
  var allowed = false
  var error: String?
  var blocked: Date?
  var checked: Date?
  var home: URL { root.appendingPathComponent(id.uuidString) }
  var reset: Date? { windows.filter { $0.remaining == 0 }.compactMap(\.reset).max() }
  var ready: Bool {
    allowed && error == nil && (blocked ?? .distantPast) <= Date()
      && Date().timeIntervalSince(checked ?? .distantPast) < 300
  }
  mutating func update(_ j: JSON) {
    let snapshot = j.obj("rateLimits")
    windows = ["primary", "secondary"].compactMap { WindowLimit(snapshot.obj($0)) }
    let known = (!windows.isEmpty && windows.allSatisfy { $0.remaining > 0 })
    let permitted =
      j.keys.contains("ordinaryUsageAllowed") ? (j["ordinaryUsageAllowed"] as? Bool == true) : known
    allowed =
      permitted && (windows.isEmpty || known) && snapshot["spendControlReached"] as? Bool != true
      && snapshot.str("rateLimitReachedType").isEmpty
    error = nil
    if let value = blocked, value <= Date() { blocked = nil }
    checked = Date()
  }
}
enum LaunchMode: String, Codable {
  case local = "Самостоятельно"
  case native = "Очередь Codex"
}
enum Phase: String, Codable {
  case watching = "Ждёт завершения"
  case transferring = "Передача в Codex"
  case handedOff = "В очереди Codex"
  case skipped = "Без отправки"
  case uncertain = "Проверьте Codex"
  case waiting = "В очереди"
  case starting = "Запуск"
  case running = "В работе"
  case done = "Готово"
  case paused = "Приостановлен"
  case failed = "Ошибка"
}
struct Chat: Identifiable, Codable {
  var id = UUID()
  var thread: String?
  var cwd: String
  var title: String
  var prompt: String
  var phase: Phase = .waiting
  var sent = false
  var account: UUID?
  var log = ""
  var retries = 0
  var follow: FollowUp?
  var createdLocally: Bool?
  var startedAt: Date?
  var activity: String?
  var executing: Bool {
    phase == .running || (phase == .handedOff && follow?.delivery == .external)
  }
  var pending: Bool {
    [.waiting, .starting, .running, .watching, .transferring].contains(phase) || executing
  }
  var input: String { sent ? "Продолжить" : prompt }
}
struct State: Codable {
  var profiles: [Profile] = []
  var chats: [Chat] = []
  var skippedLogin: Bool?
  var launchMode: LaunchMode?
  var mode: LaunchMode { launchMode ?? .local }
  var followAfterSuccess: Bool?
  var defaultAlsoOnSuccess: Bool { followAfterSuccess ?? false }
  var showWelcome: Bool { skippedLogin != true && profiles.isEmpty && chats.isEmpty }
  var shared = false
  var rotate = true
  var preferred: UUID?
  var history: URL { shared ? desktopHome : root.appendingPathComponent("History") }
  func choose(_ chat: Chat) -> Profile? {
    let first = preferred ?? chat.account
    if let p = profiles.first(where: { $0.id == first && $0.ready }) { return p }
    if !rotate && first != nil { return nil }
    return profiles.filter(\.ready).max {
      ($0.windows.last?.remaining ?? 0) < ($1.windows.last?.remaining ?? 0)
    }
  }
  mutating func recover() {
    for i in chats.indices where [.starting, .running].contains(chats[i].phase) {
      chats[i].phase = .paused
    }
    for i in chats.indices where chats[i].phase == .transferring { chats[i].phase = .uncertain }
    for i in profiles.indices { profiles[i].checked = nil }
  }
}
struct Recent: Identifiable {
  let id: String, title: String, cwd: String
  init?(_ item: JSON) {
    id = item.str("id")
    cwd = item.str("cwd")
    title = String((item.str("name").isEmpty ? item.str("preview") : item.str("name")).prefix(120))
    if id.isEmpty || cwd.isEmpty || title.isEmpty {
      return nil
    }
  }
}
