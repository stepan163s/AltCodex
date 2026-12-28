import Foundation

#if !TEST
  #error("Run via test.sh with the isolated test storage.")
#endif

@main struct Check {
  @MainActor static func main() async throws {
    let m = Controller()
    defer { try? files.removeItem(at: root) }
    precondition(m.state.showWelcome)
    m.skipLogin()
    let afterRestart = try JSONDecoder().decode(State.self, from: Data(contentsOf: m.file))
    precondition(
      !afterRestart.showWelcome && afterRestart.profiles.isEmpty && afterRestart.chats.isEmpty)
    print("OK · skip login and remember choice")
    let a = Profile(email: "first")
    let b = Profile(email: "second")
    for profile in [a, b] { try folder(profile.home) }
    try Data().write(to: a.home.appendingPathComponent("fail"))
    try Data().write(to: b.home.appendingPathComponent("blocked"))
    m.state.profiles = [a, b]
    m.state.preferred = a.id
    let original = "  Сверь изменения.\nНе повторяй выполненные шаги.  "
    m.enqueue(Chat(cwd: root.path, title: "chat", prompt: original))
    for _ in 0..<150 {
      m.tick()
      try await Task.sleep(for: .milliseconds(75))
      if m.busy.isEmpty && m.state.chats[0].sent && m.nextCheck > Date() { break }
    }
    let chat = m.state.chats[0]
    precondition(
      chat.phase == .waiting && chat.sent && chat.thread == "test-thread" && chat.account == a.id,
      "\(chat) \(m.alert)")
    precondition(chat.createdLocally == true)
    precondition(m.state.choose(chat) == nil)
    // Advance the clock for alternating exhausted profiles, beyond the old retry cap.
    for attempt in 2...7 {
      let n = (attempt - 1) % 2
      let profile = m.state.profiles[n]
      if attempt == 2 { try Data().write(to: profile.home.appendingPathComponent("fail")) }
      try files.removeItem(at: profile.home.appendingPathComponent("blocked"))
      m.state.profiles[n].blocked = .distantPast
      m.nextCheck = .distantPast
      for _ in 0..<150 {
        m.tick()
        try await Task.sleep(for: .milliseconds(50))
        if m.busy.isEmpty && m.state.chats[0].retries == attempt && m.nextCheck > Date() { break }
      }
      let row = m.state.chats[0]
      precondition(
        row.retries == attempt && row.phase == .waiting && row.account == profile.id
          && row.prompt == original && m.state.choose(row) == nil)
    }
    print("OK · seven consecutive quota stops, alternating profiles, automatic continuation")
    try files.removeItem(at: b.home.appendingPathComponent("fail"))
    m.state.profiles[1].blocked = .distantPast
    try files.removeItem(at: b.home.appendingPathComponent("blocked"))
    m.nextCheck = .distantPast
    for _ in 0..<150 {
      m.tick()
      try await Task.sleep(for: .milliseconds(75))
      if m.state.chats[0].phase == .done { break }
    }
    let result = m.state.chats[0]
    precondition(
      result.phase == .done && result.account == b.id && result.log.contains("success"), "\(result)"
    )
    m.state.rotate = false
    precondition(m.state.choose(chat) == nil)
    var restored = try JSONDecoder().decode(State.self, from: Data(contentsOf: m.file))
    precondition(restored.chats[0].phase == .done && restored.chats[0].prompt == original)
    restored.chats[0].phase = .running
    restored.recover()
    precondition(restored.chats[0].phase == .paused)
    var profile = Profile()
    profile.update([
      "ordinaryUsageAllowed": NSNull(), "rateLimits": ["primary": ["usedPercent": 2]],
    ])
    precondition(!profile.ready)
    profile.update([
      "rateLimits": ["primary": ["usedPercent": 2], "secondary": ["usedPercent": 100]]
    ])
    precondition(!profile.ready)
    print("OK · quota, wait, reset, rotate, resume, persistence, crash recovery")
  }
}
