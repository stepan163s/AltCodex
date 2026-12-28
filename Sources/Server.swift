import Foundation

typealias JSON = [String: Any]
struct Failure: LocalizedError {
  let message: String
  var errorDescription: String? { message }
  init(_ text: String) { message = text }
}
extension Dictionary where Key == String, Value == Any {
  func obj(_ key: String) -> JSON { self[key] as? JSON ?? [:] }
  func str(_ key: String) -> String { self[key] as? String ?? "" }
}
let files = FileManager.default
#if TEST
  let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
#else
  let root = files.homeDirectoryForCurrentUser.appendingPathComponent(
    "Library/Application Support/AltCodex")
#endif
#if TEST
  let desktopHome = root.appendingPathComponent("test-codex")
#else
  let desktopHome = files.homeDirectoryForCurrentUser.appendingPathComponent(".codex")
#endif
func folder(_ dir: URL) throws {
  try files.createDirectory(
    at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}
func executable() throws -> URL {
  #if TEST
    return URL(fileURLWithPath: files.currentDirectoryPath).appendingPathComponent("Tests/Mock.py")
  #else
    let options =
      [
        "/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
        "/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex",
        "/usr/local/bin/codex",
      ]
      + (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map {
        "\($0)/codex"
      }
    guard let path = options.first(where: { files.isExecutableFile(atPath: $0) }) else {
      throw Failure("Установите ChatGPT или Codex CLI.")
    }
    return URL(fileURLWithPath: path)
  #endif
}

// One subprocess and one JSON line protocol per operation.
@MainActor final class Server {
  let process = Process(), input = Pipe(), output = Pipe()
  var serial = 0
  var inbox: [JSON] = []
  var waiter: CheckedContinuation<JSON, Error>?
  var ended = false
  var timer: Task<Void, Never>?
  func start(_ home: URL, history: URL) async throws {
    try folder(home)
    try folder(history)
    for name in ["sessions", "thread-writer-locks"] {
      let target = history.appendingPathComponent(name)
      let link = home.appendingPathComponent(name)
      try folder(target)
      if !files.fileExists(atPath: link.path) {
        try files.createSymbolicLink(at: link, withDestinationURL: target)
      }
      guard link.resolvingSymlinksInPath() == target.resolvingSymlinksInPath() else {
        throw Failure("Папка истории изменилась.")
      }
    }
    process.executableURL = try executable()
    let encoder = JSONEncoder()
    encoder.outputFormatting = .withoutEscapingSlashes
    process.arguments = [
      "app-server", "-c", "cli_auth_credentials_store=\"file\"", "-c",
      "sqlite_home=" + String(decoding: try encoder.encode(history.path), as: UTF8.self),
    ]
    var env = ProcessInfo.processInfo.environment
    for key in env.keys
    where key.hasPrefix("CODEX_") || key.hasPrefix("OPENAI_") || key.hasPrefix("CHATGPT_") {
      env[key] = nil
    }
    env["CODEX_HOME"] = home.path
    env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
    process.environment = env
    process.currentDirectoryURL = home
    try launch()
    _ = try await call("initialize", ["clientInfo": ["name": "altcodex", "version": "1.2.0"]])
    try send(["method": "initialized"])
  }
  func startCockpit(_ home: URL, mode: String, config: URL? = nil) throws {
    try folder(home)
    let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/cockpit-auth")
    guard files.isExecutableFile(atPath: helper.path) else {
      throw Failure("Модуль Cockpit отсутствует в сборке.")
    }
    process.executableURL = helper
    process.arguments = [mode] + (config.map { [$0.path] } ?? [])
    process.currentDirectoryURL = home
    process.environment = ProcessInfo.processInfo.environment.filter {
      !$0.key.hasPrefix("OPENAI_") && !$0.key.hasPrefix("CODEX_") && !$0.key.hasPrefix("CHATGPT_")
    }
    try launch()
  }
  private func launch() throws {
    process.standardInput = input
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let pipe = output.fileHandleForReading
    DispatchQueue.global(qos: .utility).async { [weak self] in
      var data = Data()
      while true {
        let part = pipe.availableData
        if part.isEmpty { break }
        data.append(part)
        while let n = data.firstIndex(of: 10) {
          let line = Data(data[..<n])
          data.removeSubrange(...n)
          DispatchQueue.main.async { [weak self] in self?.receive(line) }
        }
      }
      DispatchQueue.main.async { [weak self] in self?.finish("Codex завершил работу.") }
    }
  }
  func receive(_ data: Data) {
    guard !ended, let value = try? JSONSerialization.jsonObject(with: data) as? JSON else { return }
    if let w = waiter {
      waiter = nil
      w.resume(returning: value)
    } else {
      inbox.append(value)
    }
  }
  func finish(_ message: String) {
    ended = true
    timer?.cancel()
    waiter?.resume(throwing: Failure(message))
    waiter = nil
  }
  func close() {
    finish("Остановлено")
    try? input.fileHandleForWriting.close()
    let p = process
    DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { p.terminate() } }
  }
  func send(_ j: JSON) throws {
    guard !ended else { throw Failure("Соединение с Codex закрыто.") }
    try input.fileHandleForWriting.write(
      contentsOf: JSONSerialization.data(withJSONObject: j) + Data([10]))
  }
  func next(_ seconds: Int = 40) async throws -> JSON {
    if !inbox.isEmpty { return inbox.removeFirst() }
    guard !ended else { throw Failure("Соединение с Codex закрыто.") }
    if seconds > 0 {
      timer = Task {
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled { self.finish("Codex не ответил вовремя. Повторите попытку.") }
      }
    }
    defer { timer?.cancel() }
    return try await withCheckedThrowingContinuation { waiter = $0 }
  }
  func call(_ method: String, _ params: JSON = [:]) async throws -> JSON {
    serial += 1
    try send(["method": method, "id": serial, "params": params])
    var events = [JSON]()
    defer { inbox.insert(contentsOf: events, at: 0) }
    while true {
      let j = try await next()
      if !j.str("method").isEmpty {
        events.append(j)
        continue
      }
      guard j["id"] as? Int == serial else { continue }
      if j["error"] != nil { throw Failure(String(j.obj("error").str("message").prefix(350))) }
      return j.obj("result")
    }
  }
}
