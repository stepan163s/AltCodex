import Foundation
import SQLite3

enum TurnOutcome: Equatable {
  case active, completed, limited, stopped
}
struct ObservedTurn: Equatable {
  let id: String
  let outcome: TurnOutcome
  var interrupted = false
  private static let lifecycle = [
    "task_started", "task_complete", "turn_aborted", "task_cancelled",
  ].map { Data($0.utf8) }
  static func event(_ line: Data) -> ObservedTurn? {
    guard lifecycle.contains(where: { line.prefix(256).range(of: $0) != nil }),
      line.prefix(200).range(of: Data("event_msg".utf8)) != nil,
      let record = try? JSONSerialization.jsonObject(with: line) as? JSON,
      record.str("type") == "event_msg"
    else { return nil }
    let payload = record.obj("payload")
    let id = payload.str("turn_id")
    let kind = payload.str("type")
    guard ["task_started", "task_complete", "turn_aborted", "task_cancelled"].contains(kind) else {
      return nil
    }
    if id.isEmpty { return ObservedTurn(id: "", outcome: .stopped) }
    if kind == "task_started" { return ObservedTurn(id: id, outcome: .active) }
    guard kind == "task_complete" else {
      return ObservedTurn(id: id, outcome: .stopped, interrupted: true)
    }
    if payload["error"] == nil || payload["error"] is NSNull {
      return ObservedTurn(id: id, outcome: .completed)
    }
    let error = payload.obj("error")
    let quota =
      ["usage_limit_exceeded", "usageLimitExceeded"].contains(error.str("codex_error_info"))
      || error.str("codexErrorInfo") == "usageLimitExceeded"
      || error.str("message").contains("AltCodex: доступный лимит исчерпан.")
    return ObservedTurn(id: id, outcome: quota ? .limited : .stopped)
  }
}

// The projection in thread_history can lag behind a rotated rollout. Read the
// current rollout path from the index, then examine only complete lifecycle events.
enum TurnWatch {
  private static func field(_ file: URL, _ sql: String, _ thread: String) throws -> String {
    guard UUID(uuidString: thread) != nil else { throw Failure("Неверный ID диалога.") }
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
      throw Failure("Не удалось открыть историю Codex.")
    }
    sqlite3_busy_timeout(db, 100)
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK,
      sqlite3_bind_text(
        statement, 1, thread, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0)
    else { throw Failure("Не удалось проверить состояние чата Codex.") }
    return String(cString: text)
  }
  static func queued(_ thread: String, home: URL) throws -> Bool {
    let db = home.appendingPathComponent("queue_1.sqlite")
    if !files.fileExists(atPath: db.path) { return false }
    return try field(db, "SELECT EXISTS(SELECT 1 FROM queued_items WHERE thread_id=?)", thread)
      == "1"
  }
  static func rollout(_ thread: String, home: URL) throws -> URL {
    let path = try field(
      home.appendingPathComponent("state_5.sqlite"),
      "SELECT rollout_path FROM threads WHERE id=? AND archived=0", thread)
    let url = URL(fileURLWithPath: path).resolvingSymlinksInPath()
    guard
      url.path.hasPrefix(
        home.appendingPathComponent("sessions").resolvingSymlinksInPath().path + "/"),
      url.pathExtension == "jsonl", url.lastPathComponent.contains(thread)
    else { throw Failure("История чата недоступна.") }
    return url
  }
  static func latest(_ thread: String, home: URL) throws -> ObservedTurn {
    try latest(in: rollout(thread, home: home))
  }
  static func latest(in url: URL) throws -> ObservedTurn {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var pos = try file.seekToEnd()
    var remainder = Data()
    var last = true
    while pos > 0 {
      let size = min(pos, 128 * 1024)
      pos -= size
      try file.seek(toOffset: pos)
      guard var data = try file.read(upToCount: Int(size)), data.count == Int(size) else { break }
      if last && data.last != 10 { throw Failure("Codex обновляет историю.") }
      data.append(remainder)
      var end = data.endIndex
      while let start = data.range(of: Data([10]), options: .backwards, in: data.startIndex..<end)?
        .lowerBound
      {
        if !last, let turn = ObservedTurn.event(data[(start + 1)..<end]) { return turn }
        last = false
        end = start
      }
      remainder = Data(data[..<end])
      if remainder.count > 32 * 1024 * 1024 {
        throw Failure("Слишком большая запись в истории Codex.")
      }
    }
    if !last, let turn = ObservedTurn.event(remainder) { return turn }
    throw Failure("В истории Codex пока нет подтверждённого хода.")
  }
  static func submit(thread: String, text: String, home: URL, cli: URL) async throws {
    guard UUID(uuidString: thread) != nil,
      !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw Failure("Пустое сообщение или неверный ID.") }
    let process = Process()
    process.executableURL = cli
    process.currentDirectoryURL = home
    process.arguments = ["queue", "--thread", thread, "--message", text]
    var env = ProcessInfo.processInfo.environment.filter {
      !$0.key.hasPrefix("CODEX_") && !$0.key.hasPrefix("OPENAI_") && !$0.key.hasPrefix("CHATGPT_")
    }
    env["CODEX_HOME"] = home.path
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    let status: Int32 = try await withCheckedThrowingContinuation { continuation in
      process.terminationHandler = { p in continuation.resume(returning: p.terminationStatus) }
      do { try process.run() } catch {
        process.terminationHandler = nil
        continuation.resume(throwing: error)
      }
    }
    if status != 0 {
      throw Failure(
        "Codex не подтвердил добавление. Проверьте очередь в официальном клиенте перед повтором.")
    }
  }
}

enum FollowDecision: Equatable {
  case wait, send, completed, stopped, superseded
}
extension ObservedTurn {
  func decision(for expected: String, alsoOnSuccess: Bool) -> FollowDecision {
    guard id == expected else { return .superseded }
    switch outcome {
    case .active: return .wait
    case .limited: return .send
    case .completed: return alsoOnSuccess ? .send : .completed
    case .stopped: return .stopped
    }
  }
}

struct FollowUp: Codable {
  let turn: String
  var alsoOnSuccess = false
  var finishedAt: Date?
  var note: String?
  var explicitStart: Bool?
  var delivery: Delivery?
  var mode: LaunchMode?
  var retryAfter: Date?
  var observedTurn: String?
  enum Delivery: String, Codable {
    case waiting = "Ждёт запуска в Codex"
    case resume = "Проверьте Resume"
    case external = "В работе · Codex"
    case externalDone = "Завершено в Codex"
    case externalStopped = "Остановлено в Codex"
    case continued = "Новый ход в Codex"
    case removed = "Нет в очереди Codex"
    case unknown = "Проверьте Codex"

    var hint: String {
      switch self {
      case .waiting:
        return
          "В очереди чата есть сообщение. Откройте чат в Codex и проверьте, не стоит ли очередь на паузе."
      case .resume:
        return
          "После прерывания в очереди чата осталось сообщение. Если хотите его запустить, нажмите Resume над полем ввода в Codex. Пересоздание сообщения не снимает паузу."
      case .external:
        return
          "В исходном чате выполняется новый ход. Таймер показывает время с момента обнаружения."
      case .externalDone: return "Новый ход завершился в Codex. Результат доступен в исходном чате."
      case .externalStopped: return "Ход в Codex прерван или завершился с ошибкой."
      case .continued: return "В чате начался новый ход. Проверьте результат в Codex."
      case .removed: return "В очереди чата нет сообщений. Начало нового хода пока не подтверждено."
      case .unknown:
        return "Не удалось проверить очередь Codex. Не отправляйте сообщение повторно до проверки."
      }
    }
  }

  static func message(for turn: ObservedTurn, alsoOnSuccess: Bool) -> FollowUp {
    if turn.outcome == .active { return FollowUp(turn: turn.id, alsoOnSuccess: alsoOnSuccess) }
    return FollowUp(
      turn: turn.id, finishedAt: Date(), note: "Проверяем лимиты перед передачей в Codex.",
      explicitStart: true)
  }
  func decision(_ current: ObservedTurn) -> FollowDecision {
    if explicitStart == true {
      return current.id == turn && current.outcome != .active ? .send : .superseded
    }
    return current.decision(for: turn, alsoOnSuccess: alsoOnSuccess)
  }
}
