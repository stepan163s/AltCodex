import Foundation

#if TEST
  @main struct DirectHarness {
    @MainActor static func main() async throws {
      let m = Controller()
      let dir = m.directConfig.deletingLastPathComponent()
      try folder(dir)
      defer { try? files.removeItem(at: root) }
      let fixture = URL(fileURLWithPath: CommandLine.arguments[1])
      let original = try Data(contentsOf: fixture.appendingPathComponent("config.toml"))
      try original.write(to: m.directConfig)
      try files.copyItem(
        at: fixture.appendingPathComponent("auth.json"), to: dir.appendingPathComponent("auth.json")
      )
      for name in ["alpha", "beta"] {
        var p = Profile(email: name)
        try folder(p.home)
        try files.copyItem(
          at: fixture.appendingPathComponent(name + ".json"),
          to: p.home.appendingPathComponent("auth.json"))
        p.update(["ordinaryUsageAllowed": true, "rateLimits": ["primary": ["usedPercent": 20]]])
        m.state.profiles.append(p)
      }
      m.nextCheck = .distantFuture
      m.state.preferred = m.state.profiles[0].id
      m.startDirect()
      for _ in 0..<100 where m.directStatus != .listening {
        try await Task.sleep(for: .milliseconds(40))
      }
      precondition(m.directStatus == .listening, m.alert)
      print(dir.path)
      fflush(stdout)
      let cmd = await Task.detached { readLine() }.value
      if cmd == "verify" {
        precondition(m.directLast == m.state.profiles[1].id)
        precondition(m.state.profiles[0].blocked != nil)
        m.state.rotate = false
        precondition(m.chooseDirect(thread: "x", attempt: 1) == nil)
        precondition(m.chooseDirect(thread: "x", attempt: 0) == nil)
      }
      m.stopDirect()
      for _ in 0..<100 where m.directStatus != .off { try await Task.sleep(for: .milliseconds(40)) }
      precondition(m.directStatus == .off, m.alert)
      let after = try Data(contentsOf: m.directConfig)
      if cmd == "verify" { precondition(after == original) }
      print("RESTORED")
    }
  }
#endif
