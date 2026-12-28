import SwiftUI

@MainActor final class Controller: ObservableObject {
  @Published var page = 0
  @Published var adding = false
  @Published var composing = false
  @Published var viewing = false
  @Published var prompt = ""
  @Published var idleTurn: ObservedTurn?
  @Published var followTurn: String?
  @Published var alsoOnSuccess = false
  @Published var composeError = ""
  @Published var cwd = ""
  @Published var search = ""
  @Published var target: Recent?
  @Published var removing: Profile?
  @Published var state = State()
  @Published var busy = ""
  @Published var alert = ""
  @Published var loginURL: URL?
  @Published var code = ""
  @Published var recent: [Recent] = []
  @Published var selected: UUID?
  @Published var picking = false
  @Published var directStatus = DirectStatus.off
  @Published var directLast: UUID?
  @Published var confirmDirect = false
  var direct: Server?
  var bindings = [String: UUID]()
  var server: Server?
  var running: UUID?
  var turnID = ""
  @Published var loginHint = ""
  var cancelled = false
  var nextCheck = Date.distantPast
  let file = root.appendingPathComponent("queue.json")
  var locked = false
  init() {
    Task { [weak self] in
      while self != nil {
        self?.checkDeliveries()
        self?.tick()
        try? await Task.sleep(for: .seconds(2))
      }
    }
    do {
      try folder(root)
      if files.fileExists(atPath: file.path) {
        state = try JSONDecoder().decode(State.self, from: Data(contentsOf: file))
        state.recover()
      }
      selected = state.chats.last?.id
      if files.fileExists(atPath: root.appendingPathComponent("direct-route.json").path) {
        startDirect(repair: true)
      }
      restoreIfNeeded()
    } catch {
      locked = true
      alert = "Не удалось загрузить очередь. \(error.localizedDescription)"
    }
  }
  @discardableResult func save() -> Bool {
    guard !locked else { return false }
    do {
      try JSONEncoder().encode(state).write(to: file, options: .atomic)
      return true
    } catch {
      locked = true
      alert = "Ошибка записи очереди. \(error.localizedDescription)"
      return false
    }
  }
  func begin(_ name: String, _ action: @escaping @MainActor () async throws -> Void) {
    guard busy.isEmpty, !locked else { return }
    busy = name
    cancelled = false
    Task {
      defer {
        server?.close()
        server = nil
        loginURL = nil
        loginHint = ""
        code = ""
        busy = ""
        running = nil
        turnID = ""
      }
      do { try await action() } catch {
        if !cancelled {
          if busy == "Вход в ChatGPT" { adding = false }
          alert = error.localizedDescription
        }
      }
    }
  }
  func connect(_ p: Profile) async throws -> Server {
    if files.fileExists(atPath: p.home.appendingPathComponent("auth.json").path) {
      let helper = Server()
      server = helper
      defer { helper.close() }
      try helper.startCockpit(p.home, mode: "refresh")
      let reply = try await helper.next()
      guard reply.str("event") == "success" else { throw cockpitError(reply) }
    }
    guard !cancelled else { throw Failure("Остановлено") }
    let s = Server()
    server = s
    try await s.start(p.home, history: state.history)
    return s
  }
  func stop() {
    cancelled = true
    if busy == "Вход в ChatGPT" {
      try? server?.send(["cancel": true])
      if let s = server, loginURL != nil || !loginHint.isEmpty {
        Task {
          try? await Task.sleep(for: .seconds(2))
          if self.server === s { s.close() }
        }
        return
      }
    }
    if let id = running, let t = state.chats.first(where: { $0.id == id })?.thread, !turnID.isEmpty
    {
      try? server?.send([
        "method": "turn/interrupt", "id": 999, "params": ["threadId": t, "turnId": turnID],
      ])
    }
    server?.close()
  }
  var signInFolder: URL { root.appendingPathComponent("SignIn") }
  func skipLogin() {
    state.skippedLogin = true
    page = 0
    save()
  }
  func restoreIfNeeded() {
    if ["oauth_pending/codex_oauth_pending.json", "auth.json"].contains(where: {
      files.fileExists(atPath: signInFolder.appendingPathComponent($0).path)
    }) {
      adding = !state.showWelcome
      login(false, restore: true)
    }
  }
  func submitCallback() {
    guard let text = NSPasteboard.general.string(forType: .string), text.utf8.count <= 16384,
      let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
      ["localhost", "127.0.0.1"].contains(url.host ?? ""), url.port == 1455, url.scheme == "http",
      url.path == "/auth/callback"
    else {
      loginHint = "Скопируйте из браузера адрес localhost:1455/auth/callback целиком."
      return
    }
    do { try server?.send(["callback": url.absoluteString]) } catch {
      loginHint = "Не удалось обработать ссылку."
    }
  }
  func login(_ device: Bool, restore: Bool = false) {
    begin("Вход в ChatGPT") { [self] in
      guard !cancelled else { return }
      var p = Profile()
      let s = Server()
      server = s
      try s.startCockpit(signInFolder, mode: restore ? "restore" : device ? "device" : "browser")
      while true {
        let msg = try await s.next(device ? 945 : 345)
        if cancelled {
          if msg.str("event") == "success" {
            try? files.removeItem(at: signInFolder.appendingPathComponent("auth.json"))
          }
          return
        }
        switch msg.str("event") {
        case "expired":
          adding = false
          return
        case "start":
          guard let url = URL(string: msg.str("url")), url.scheme == "https",
            url.host == "auth.openai.com",
            url.path == (device ? "/codex/device" : "/oauth/authorize")
          else { throw Failure("Некорректный адрес входа.") }
          loginURL = url
          code = msg.str("code")
          if restore {
            loginHint = "Предыдущий вход восстановлен. Завершите его в браузере."
          } else {
            NSWorkspace.shared.open(url)
          }
        case "invalid": loginHint = "Ссылка не подходит. Скопируйте адрес из текущей вкладки входа."
        case "exchange":
          loginURL = nil
          code = ""
          loginHint = "Проверяем ответ ChatGPT…"
        case "success":
          p.email = msg.str("email")
          p.plan = msg.str("plan")
          p.accountID = msg.str("account")
          guard !p.email.isEmpty, !msg.str("account").isEmpty else {
            throw Failure("Не удалось определить аккаунт.")
          }
          try folder(p.home)
          try files.moveItem(
            at: signInFolder.appendingPathComponent("auth.json"),
            to: p.home.appendingPathComponent("auth.json"))
          if let i = state.profiles.firstIndex(where: {
            $0.email == p.email && ($0.accountID == nil || $0.accountID == p.accountID)
          }) {
            let old = state.profiles[i]
            state.profiles[i] = p
            bindings = bindings.mapValues { $0 == old.id ? p.id : $0 }
            if state.preferred == old.id { state.preferred = p.id }
            for n in state.chats.indices where state.chats[n].account == old.id {
              state.chats[n].account = p.id
            }
            if save() { try? files.removeItem(at: old.home) }
          } else {
            state.profiles.append(p)
            save()
          }
          nextCheck = .distantPast
          adding = false
          page = 0
          NSApp.activate(ignoringOtherApps: true)
          return
        default: throw cockpitError(msg)
        }
      }
    }
  }
  func remove(_ p: Profile) {
    state.profiles.removeAll { $0.id == p.id }
    bindings = bindings.filter { $0.value != p.id }
    if state.profiles.isEmpty { stopDirect() }
    if state.preferred == p.id { state.preferred = nil }
    for i in state.chats.indices where state.chats[i].account == p.id {
      state.chats[i].account = nil
      if state.chats[i].phase == .waiting && !state.rotate { state.chats[i].phase = .paused }
    }
    if save() {
      do { try files.removeItem(at: p.home) } catch { alert = error.localizedDescription }
    }
  }
  func refresh() {
    begin("Обновление лимитов") { [self] in
      for i in state.profiles.indices {
        if cancelled { break }
        defer {
          server?.close()
          server = nil
        }
        do {
          let s = try await connect(state.profiles[i])
          let limits = try await s.call("account/rateLimits/read")
          state.profiles[i].update(limits)
        } catch {
          state.profiles[i].error = error.localizedDescription
          state.profiles[i].allowed = false
        }
      }
      let now = Date()
      let dates = state.profiles.flatMap { [$0.reset, $0.blocked] }.compactMap { $0 }.filter {
        $0 > now
      }
      nextCheck = min(
        now.addingTimeInterval(
          state.chats.contains {
            $0.phase == .waiting || $0.phase == .watching && $0.follow?.finishedAt != nil
          } ? 90 : 270),
        dates.min()?.addingTimeInterval(2) ?? .distantFuture)
      save()
    }
  }
  func tick() {
    guard !locked, busy.isEmpty, !state.profiles.isEmpty else { return }
    if checkFollowUps() { return }
    if Date() >= nextCheck {
      refresh()
      return
    }
    guard
      let i = state.chats.firstIndex(where: { $0.phase == .waiting && state.choose($0) != nil }),
      let p = state.choose(state.chats[i])
    else { return }
    running = state.chats[i].id
    begin("Запуск · \(p.email)") { [self] in await execute(i, p) }
  }
  func list() {
    begin("Загрузка чатов") { [self] in
      guard let p = state.profiles.first else { return }
      let s = try await connect(p)
      let r = try await s.call(
        "thread/list",
        [
          "limit": 100, "sortKey": "updated_at",
          "sourceKinds": ["vscode", "cli", "exec", "appServer"], "modelProviders": [],
        ])
      recent = (r["data"] as? [JSON] ?? []).compactMap(Recent.init)
      picking = true
    }
  }
  func enqueue(_ input: Chat) {
    var chat = input
    if let t = chat.thread,
      state.chats.contains(where: { $0.thread == t && $0.pending })
    {
      alert = "Чат уже в очереди."
      return
    }
    if state.shared, let t = chat.thread, chat.follow == nil {
      do {
        let turn = try TurnWatch.latest(t, home: state.history)
        chat.follow = .message(for: turn, alsoOnSuccess: state.defaultAlsoOnSuccess)
      } catch {
        alert = "Не удалось проверить текущий ход. Сообщение не отправлено."
        return
      }
    }
    if chat.follow != nil {
      chat.follow?.mode = state.mode
      chat.phase = .watching
    }
    state.chats.append(chat)
    selected = chat.id
    save()
    nextCheck = .distantPast
  }
  func execute(_ i: Int, _ p: Profile, expected: ObservedTurn? = nil) async {
    if expected == nil, state.shared, state.chats[i].createdLocally != true,
      let t = state.chats[i].thread
    {
      do {
        let turn = try TurnWatch.latest(t, home: state.history)
        if state.chats[i].follow == nil {
          state.chats[i].follow = .message(for: turn, alsoOnSuccess: state.defaultAlsoOnSuccess)
        }
        state.chats[i].phase = .watching
        nextCheck = .distantPast
      } catch {
        state.chats[i].phase = .paused
        state.chats[i].log += "Не удалось проверить ход Codex. Сообщение не отправлено.\n"
      }
      save()
      return
    }
    state.chats[i].phase = .starting
    state.chats[i].activity = nil
    state.chats[i].startedAt = nil
    state.chats[i].account = p.id
    guard save() else { return }
    var requestingWriter = false
    defer {
      save()
      if state.chats[i].follow?.retryAfter == nil { nextCheck = .distantPast }
    }
    do {
      let chat = state.chats[i]
      var dir: ObjCBool = false
      guard files.fileExists(atPath: chat.cwd, isDirectory: &dir), dir.boolValue else {
        throw Failure("Папка проекта недоступна.")
      }
      let s = try await connect(p)
      var args: JSON = ["cwd": chat.cwd, "approvalPolicy": "never", "sandbox": "workspace-write"]
      if let t = chat.thread {
        args["threadId"] = t
        args["excludeTurns"] = true
      }
      func unchanged() throws -> Bool {
        guard let expected, let id = chat.thread else { return true }
        guard try TurnWatch.latest(id, home: state.history) == expected,
          try !TurnWatch.queued(id, home: state.history)
        else {
          state.chats[i].phase = .skipped
          state.chats[i].log += "Чат уже продолжен или в Codex есть сообщение. Запуск отменён.\n"
          return false
        }
        return true
      }
      guard try unchanged() else { return }
      requestingWriter = expected != nil
      let thread = try await s.call(chat.thread == nil ? "thread/start" : "thread/resume", args)
        .obj("thread")
      let tid = thread.str("id")
      guard !tid.isEmpty, chat.thread == nil || tid == chat.thread,
        thread.obj("status").str("type") != "active"
      else { throw Failure("Чат занят или недоступен.") }
      requestingWriter = false
      guard try unchanged() else { return }
      if chat.thread == nil { state.chats[i].createdLocally = true }
      state.chats[i].thread = tid
      guard save(), !cancelled else { throw Failure("Запуск отменён.") }
      let turn = try await s.call(
        "turn/start",
        [
          "threadId": tid,
          "input": [["type": "text", "text": chat.prompt, "text_elements": []] as JSON],
        ])
      turnID = turn.obj("turn").str("id")
      guard !turnID.isEmpty else { throw Failure("Codex не подтвердил запуск.") }
      state.chats[i].sent = true
      state.chats[i].phase = .running
      state.chats[i].startedAt = Date()
      state.chats[i].activity = "Ход начался"
      busy = "В работе · " + p.email
      state.chats[i].log += "\n▶ \(p.email) · \(Date().formatted())\n"
      save()
      while !cancelled {
        let event = try await s.next(3600)
        let params = event.obj("params")
        if event["id"] != nil && !event.str("method").isEmpty {
          throw Failure("Запрос требует участия пользователя. Откройте чат в Codex.")
        }
        guard params.str("threadId") == tid else { continue }
        let method = event.str("method")
        if method == "item/started" {
          let names = [
            "commandExecution": "Выполняет команду", "fileChange": "Изменяет файлы",
            "reasoning": "Анализирует задачу", "agentMessage": "Готовит ответ",
            "mcpToolCall": "Использует инструмент", "webSearch": "Ищет информацию",
          ]
          state.chats[i].activity = names[params.obj("item").str("type")] ?? "Выполняет шаг"
        }
        if method == "item/completed" {
          state.chats[i].activity = "Шаг завершён"
          let item = params.obj("item")
          if item.str("type") == "agentMessage" {
            state.chats[i].log += item.str("text") + "\n"
            save()
          }
        }
        let done = params.obj("turn")
        guard event.str("method") == "turn/completed", done.str("id") == turnID else { continue }
        if cancelled { throw Failure("Остановлено") }
        if done.str("status") == "completed" {
          state.chats[i].phase = .done
          return
        }
        let failure = done.obj("error")
        if ["usageLimitExceeded", "usage_limit_exceeded"].contains(failure.str("codexErrorInfo")),
          !cancelled,
          let n = state.profiles.firstIndex(where: { $0.id == p.id })
        {
          state.profiles[n].blocked = Date().addingTimeInterval(90)
          state.chats[i].retries += 1
          state.chats[i].activity = nil
          state.chats[i].startedAt = nil
          if expected != nil {
            state.chats[i].follow = FollowUp(
              turn: turnID, finishedAt: Date(), note: "Лимит исчерпан. Проверяем аккаунты.",
              explicitStart: true, mode: .local)
            state.chats[i].phase = .watching
          } else {
            state.chats[i].phase = .waiting
          }
          state.chats[i].log += "Лимит исчерпан. Проверяем доступные аккаунты.\n"
          return
        }
        throw Failure(
          failure.str("message").isEmpty ? "Выполнение прервано." : failure.str("message"))
      }
      throw Failure("Остановлено")
    } catch {
      if requestingWriter, !cancelled,
        error.localizedDescription.contains("already has an active writer")
      {
        state.chats[i].phase = .watching
        state.chats[i].follow?.retryAfter = Date().addingTimeInterval(12)
        state.chats[i].follow?.note =
          "Чат занят. Освободите его в Codex. AltCodex повторит запуск автоматически."
        return
      }
      state.chats[i].phase = cancelled ? .paused : .failed
      state.chats[i].log += "\n" + (cancelled ? "Остановлено" : error.localizedDescription) + "\n"
    }
  }
}

func cockpitError(_ msg: JSON) -> Failure {
  switch msg.str("code") {
  case "port":
    return Failure(
      "Порт 1455 занят другим входом. Завершите его или выберите «Войти по коду устройства».")
  case "device":
    return Failure(
      "Не удалось войти по коду устройства. Проверьте сеть и разрешение входа по коду в ChatGPT.")
  case "timeout": return Failure("Время входа истекло. Начните заново.")
  case "network":
    return Failure("Нет ответа от сервера авторизации. Проверьте соединение и повторите попытку.")
  case "exchange":
    return Failure(
      "ChatGPT не подтвердил код авторизации. Начните вход заново или войдите по коду устройства.")
  case "identity": return Failure("Не удалось определить профиль ChatGPT. Повторите вход.")
  case "storage": return Failure("Не удалось прочитать или сохранить профиль AltCodex.")
  case "reauth": return Failure("Сессия истекла. Добавьте этот аккаунт повторно.")
  default: return Failure("Не удалось завершить вход через Cockpit. Попробуйте ещё раз.")
  }
}
