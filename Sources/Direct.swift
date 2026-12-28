import Foundation

enum DirectStatus: Equatable {
  case off, starting, listening, stopping
}

@MainActor extension Controller {
  var directConfig: URL {
    #if TEST
      return root.appendingPathComponent("test-codex/config.toml")
    #else
      return desktopHome.appendingPathComponent("config.toml")
    #endif
  }
  var canStartDirect: Bool {
    !locked && state.profiles.contains(where: \.ready)
  }
  var directDescription: String {
    switch directStatus {
    case .off:
      if state.profiles.isEmpty { return "Добавьте аккаунт, чтобы подключить официальный Codex." }
      return canStartDirect
        ? "Направлять запросы Codex через аккаунты AltCodex."
        : "Для подключения нужен аккаунт с доступным лимитом."
    case .starting: return "Проверка настроек Codex…"
    case .stopping: return "Восстанавливаем настройки Codex…"
    case .listening:
      if !canStartDirect { return "Нет доступных аккаунтов. Проверяем лимиты." }
      if let p = state.profiles.first(where: { $0.id == directLast }) {
        return "Последний запрос · " + p.email
      }
      return "Ожидаем запрос. Перезапустите официальный Codex и отправьте сообщение."
    }
  }

  func startDirect(repair: Bool = false) {
    guard directStatus == .off, repair || canStartDirect else { return }
    directStatus = repair ? .stopping : .starting
    let s = Server()
    direct = s
    Task {
      var connected = false
      defer {
        s.close()
        direct = nil
        directStatus = .off
        directLast = nil
        bindings.removeAll()
      }
      do {
        try folder(directConfig.deletingLastPathComponent())
        try s.startCockpit(root, mode: repair ? "repair" : "route", config: directConfig)
        while true {
          let msg = try await s.next(connected ? 0 : 15)
          switch msg.str("event") {
          case "listening":
            connected = true
            directStatus = .listening
          case "choose":
            guard let seq = msg["id"] as? Int else { throw Failure("Ошибка запроса профиля.") }
            let profile = chooseDirect(
              thread: msg.str("thread"), attempt: msg["attempt"] as? Int ?? 0)
            try s.send(["id": seq, "profile": profile?.id.uuidString ?? ""])
          case "quota":
            if let i = state.profiles.firstIndex(where: { $0.id.uuidString == msg.str("profile") })
            {
              state.profiles[i].blocked = Date().addingTimeInterval(90)
              if directLast == state.profiles[i].id { directLast = nil }
              save()
              nextCheck = .distantPast
            }
          case "served":
            if let id = UUID(uuidString: msg.str("profile")) {
              directLast = id
              let thread = msg.str("thread")
              if !thread.isEmpty {
                if bindings.count >= 4096 { bindings.removeAll() }
                bindings[thread] = id
              }
            }
          case "stopped": return
          default: throw directError(msg.str("code"))
          }
        }
      } catch {
        alert = error.localizedDescription
        if !repair
          && files.fileExists(atPath: root.appendingPathComponent("direct-route.json").path)
        {
          do {
            let recovery = Server()
            defer { recovery.close() }
            try recovery.startCockpit(root, mode: "repair", config: directConfig)
            let result = try await recovery.next(8)
            if result.str("event") != "stopped" { alert = directError(result.str("code")).message }
          } catch { alert = directError("restore").message }
        }
      }
    }
  }
  func chooseDirect(thread: String, attempt: Int) -> Profile? {
    guard !locked, directStatus == .listening, attempt == 0 || state.rotate else { return nil }
    var ctx = Chat(cwd: "", title: "", prompt: "")
    ctx.account = bindings[thread]
    return state.choose(ctx)
  }
  func stopDirect() {
    guard let s = direct, directStatus == .listening else { return }
    directStatus = .stopping
    do { try s.send(["stop": true]) } catch { s.close() }
  }
  private func directError(_ code: String) -> Failure {
    switch code {
    case "provider":
      return Failure(
        "В Codex выбран сторонний провайдер. Для подключения выберите встроенный OpenAI.")
    case "symlink":
      return Failure("config.toml является символической ссылкой. AltCodex не менял этот файл.")
    case "busy": return Failure("Другой экземпляр AltCodex уже управляет настройками Codex.")
    case "conflict":
      return Failure(
        "Настройки изменило другое приложение. Проверьте маршрут и перезапустите Codex.")
    case "restore":
      return Failure(
        "Не удалось восстановить config.toml. Исходная копия находится в ~/Library/Application Support/AltCodex/direct-route.json. Перезапустите AltCodex для восстановления."
      )
    default:
      return Failure(
        "Не удалось настроить локальное подключение. Проверьте ~/.codex/config.toml и права доступа."
      )
    }
  }
}
