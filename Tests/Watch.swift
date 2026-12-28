import CryptoKit
import Foundation
import SQLite3

#if !TEST
  #error("Requires isolated storage")
#endif

@main struct WatchTest {
  @MainActor static func main() async throws {
    let m = Controller()
    defer { try? files.removeItem(at: root) }
    precondition(m.state.mode == .local)
    m.state.launchMode = .native
    m.state.shared = true
    let home = m.state.history
    let thread = UUID().uuidString
    let sessions = home.appendingPathComponent("sessions")
    try folder(sessions)
    let path = sessions.appendingPathComponent(thread + ".jsonl")
    try Data(thread.utf8).write(to: home.appendingPathComponent("thread"))
    let log = home.appendingPathComponent("submitted")
    func sql(_ name: String, _ stmt: String) {
      var db: OpaquePointer?
      precondition(
        sqlite3_open(home.appendingPathComponent(name + ".sqlite").path, &db) == SQLITE_OK)
      defer { sqlite3_close(db) }
      precondition(sqlite3_exec(db, stmt, nil, nil, nil) == SQLITE_OK)
    }
    sql(
      "state_5",
      "CREATE TABLE threads(id TEXT,archived INTEGER,rollout_path TEXT); INSERT INTO threads VALUES('\(thread)',0,'\(path.path)')"
    )
    sql("queue_1", "CREATE TABLE queued_items(thread_id TEXT)")
    let chat = Chat(thread: thread, cwd: root.path, title: "test", prompt: "Продолжить")
    let key = Data(SHA256.hash(data: Data(thread.utf8))).base64EncodedString().replacingOccurrences(
      of: "+", with: "-"
    ).replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    func record(_ kind: String, _ error: String = "", id: String = "a") throws {
      var payload: JSON = ["type": kind, "turn_id": id]
      if !error.isEmpty { payload["error"] = ["codex_error_info": error] }
      var data = try JSONSerialization.data(withJSONObject: [
        "type": "event_msg", "payload": payload,
      ])
      data.append(10)
      try data.write(to: path)
    }
    func start(_ both: Bool = false) throws {
      m.state.chats = []
      m.state.profiles = [Profile(), Profile()]
      m.bindings[key] = m.state.profiles[0].id
      m.directStatus = .listening
      try record("task_started")
      m.prepareMessage(Recent(["id": thread, "cwd": root.path, "name": "test"]))
      precondition(m.followTurn == "a" && !m.alsoOnSuccess && m.prompt == "Продолжить")
      m.enqueue(chat)
      m.enqueue(chat)
      precondition(m.state.chats.count == 1 && m.state.chats[0].phase == .watching)
      m.state.chats[0].follow?.alsoOnSuccess = both
      precondition(!m.checkFollowUps())
    }
    for message in ["AltCodex: нет доступного аккаунта.", "HTTP 429"] {
      let event: JSON = [
        "type": "event_msg",
        "payload": ["type": "task_complete", "turn_id": "a", "error": ["message": message]] as JSON,
      ]
      let line = try JSONSerialization.data(withJSONObject: event)
      precondition(ObservedTurn.event(line)?.outcome == .stopped)
    }
    try record("task_complete")
    let recent = Recent(["id": thread, "cwd": root.path, "name": "test"])
    m.prepareMessage(recent)
    precondition(m.followTurn == nil && !m.alsoOnSuccess)
    m.state.followAfterSuccess = true
    precondition(m.save())
    let saved = try JSONDecoder().decode(State.self, from: Data(contentsOf: m.file))
    precondition(saved.defaultAlsoOnSuccess)
    try record("task_started")
    m.prepareMessage(recent)
    precondition(m.followTurn == "a" && m.alsoOnSuccess)
    m.enqueue(chat)
    m.state.followAfterSuccess = false
    precondition(m.state.chats[0].follow?.alsoOnSuccess == true)
    print("OK · idle chat, stored default, per-message override")
    try start()
    let previous = try Data(contentsOf: path)
    try (previous + Data((String(repeating: "x", count: 160000) + "\n").utf8)).write(to: path)
    let active = try TurnWatch.latest(thread, home: home)
    precondition(active.outcome == .active)
    try (previous + Data("{".utf8)).write(to: path)
    precondition((try? TurnWatch.latest(thread, home: home)) == nil)
    try record("task_complete")
    precondition(!m.checkFollowUps() && m.state.chats[0].phase == .skipped)
    for kind in ["task_complete", "turn_aborted", "task_started"] {
      try start(true)
      try record(kind, "network", id: kind == "task_started" ? "b" : "a")
      precondition(!m.checkFollowUps() && m.state.chats[0].phase == .skipped)
    }
    precondition(!files.fileExists(atPath: log.path))
    for index in 0...2 {
      try start(index == 1)
      try record("task_complete", index == 1 ? "" : "usage_limit_exceeded")
      precondition(!m.checkFollowUps())
      m.state.chats[0].follow?.finishedAt = Date().addingTimeInterval(-5)
      m.nextCheck = .distantFuture
      precondition(!m.checkFollowUps())
      for i in m.state.profiles.indices {
        m.state.profiles[i].update([
          "ordinaryUsageAllowed": true, "rateLimits": ["primary": ["usedPercent": 20]],
        ])
      }
      m.directStatus = .off
      precondition(!m.checkFollowUps())
      m.directStatus = .listening
      if index == 2 {
        sql("queue_1", "INSERT INTO queued_items VALUES('\(thread)')")
        precondition(!m.checkFollowUps() && m.state.chats[0].phase == .skipped)
        break
      }
      precondition(m.chooseDirect(thread: key, attempt: 0)?.id == m.state.profiles[1 - index].id)
      precondition(m.checkFollowUps())
      for _ in 0..<100 where !m.busy.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
      precondition(m.state.chats[0].phase == .handedOff && !m.checkFollowUps())
    }
    sql("queue_1", "DELETE FROM queued_items")
    m.state.chats = []
    try record("task_complete")
    m.prepareMessage(recent)
    precondition(m.idleTurn?.outcome == .completed)
    m.enqueue(chat)
    precondition(
      m.state.chats[0].phase == .watching && m.state.chats[0].follow?.explicitStart == true)
    m.nextCheck = .distantFuture
    m.state.chats[0].follow?.finishedAt = Date().addingTimeInterval(-5)
    precondition(m.checkFollowUps())
    for _ in 0..<100 where !m.busy.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
    precondition(m.state.chats[0].phase == .handedOff && m.server == nil)
    sql("queue_1", "INSERT INTO queued_items VALUES('\(thread)')")
    m.checkDeliveries()
    precondition(m.state.chats[0].follow?.delivery == .waiting)
    try record("turn_aborted")
    m.checkDeliveries()
    m.prepareMessage(recent)
    precondition(m.state.chats[0].follow?.delivery == .resume && m.composeError.contains("Resume"))
    sql("queue_1", "DELETE FROM queued_items")
    m.checkDeliveries()
    precondition(m.state.chats[0].follow?.delivery == .removed)
    m.prepareMessage(recent)
    precondition(m.idleTurn?.interrupted == true && m.composeError.isEmpty)
    try record("task_started", id: "next")
    m.checkDeliveries()
    precondition(
      m.state.chats[0].follow?.delivery == .external && m.state.chats[0].executing
        && m.state.chats[0].startedAt != nil)
    try record("task_complete", id: "next")
    m.checkDeliveries()
    precondition(m.state.chats[0].follow?.delivery == .externalDone && !m.state.chats[0].executing)
    try record("task_complete")
    print("OK · interrupted queue, duplicate prevention, removal and next turn")
    m.state.chats = [chat]
    await m.execute(0, m.state.profiles[0])
    precondition(m.state.chats[0].phase == .watching && m.server == nil)
    try record("task_started", id: "next")
    precondition(!m.checkFollowUps() && m.state.chats[0].phase == .skipped)
    print("OK · idle and legacy shared threads use native queue without acquiring a writer")
    m.state.launchMode = nil
    m.state.chats = []
    m.directStatus = .off
    try record("turn_aborted")
    m.enqueue(chat)
    precondition(m.state.chats[0].follow?.mode == .local)
    m.state.launchMode = .native
    m.state.chats[0].follow?.finishedAt = Date().addingTimeInterval(-6)
    m.nextCheck = .distantFuture
    let profile = m.state.choose(chat)!
    try folder(profile.home)
    let lock = profile.home.appendingPathComponent("occupied")
    try Data().write(to: lock)
    precondition(m.checkFollowUps())
    for _ in 0..<100 where !m.busy.isEmpty { try await Task.sleep(for: .milliseconds(25)) }
    precondition(
      m.state.chats[0].phase == .watching && m.state.chats[0].follow?.retryAfter != nil
        && !m.state.chats[0].sent)
    try files.removeItem(at: lock)
    m.state.chats[0].follow?.retryAfter = .distantPast
    precondition(m.checkFollowUps())
    var sawRunning = false
    for _ in 0..<200 where !m.busy.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
      let row = m.state.chats[0]
      if row.executing && row.startedAt != nil && row.activity == "Выполняет команду" {
        sawRunning = true
      }
    }
    precondition(
      sawRunning && m.state.chats[0].phase == .done && m.state.chats[0].log.contains("success"),
      "\(m.state.chats[0])")
    print("OK · default standalone, locked writer retry, live command status and completion")
    let submissions = try Data(contentsOf: log)
    precondition(submissions == Data("111".utf8))
    m.state.chats[0].phase = .transferring
    m.state.recover()
    precondition(m.state.chats[0].phase == .uncertain && !m.checkFollowUps())
    print(
      "OK · wait, quota rotation, optional completion, cancellation, stale turns, duplicates and recovery"
    )
  }
}
