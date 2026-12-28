import Foundation

@main struct Check {
  @MainActor static func main() async throws {
    let s = Server()
    defer { s.close() }
    let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try await s.start(
      dir.appendingPathComponent("profile"), history: dir.appendingPathComponent("db"))
    let a = try await s.call("account/read", ["refreshToken": false])
    precondition(a["account"] is NSNull)
    let r = try await s.call(
      "thread/list",
      [
        "limit": 100, "sortKey": "updated_at",
        "sourceKinds": ["vscode", "cli", "exec", "appServer"], "modelProviders": [],
      ])
    precondition((r["data"] as? [JSON])?.isEmpty == true)
    precondition(files.fileExists(atPath: dir.appendingPathComponent("db/state_5.sqlite").path))
    print("OK · Codex CLI, isolated auth and history")
    s.close()
    try await Task.sleep(for: .seconds(1))
    try files.removeItem(at: dir)
  }
}
