import Foundation
@main struct Check {
  @MainActor static func main() async throws {
    let dir = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let helper = Server()
    defer { helper.close(); try? files.removeItem(at:dir) }
    try helper.startCockpit(dir,mode:"browser")
    let event = try await helper.next(5)
    precondition(event.str("event")=="start" && event.str("url").hasPrefix("https://auth.openai.com/oauth/authorize?"))
    try helper.send(["cancel":true])
    let reply = try await helper.next(5)
    precondition(reply.str("code")=="cancel")
    print("OK · Swift → bundled Cockpit helper → OAuth URL → cancel")
  }
}
