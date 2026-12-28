import CryptoKit
import Foundation

@MainActor extension Controller {
  func prepareMessage(_ target: Recent?) {
    self.target = target
    followTurn = nil
    idleTurn = nil
    alsoOnSuccess = state.defaultAlsoOnSuccess
    composeError = ""
    prompt = target == nil ? "" : "Продолжить"
    if let target, state.shared {
      do {
        let turn = try TurnWatch.latest(target.id, home: state.history)
        if turn.outcome == .active { followTurn = turn.id } else { idleTurn = turn }
      } catch { composeError = "Не удалось проверить, завершён ли ход. Откройте историю повторно." }
    }
    composing = true
  }

  func checkFollowUps() -> Bool {
    for i in state.chats.indices where state.chats[i].phase == .watching {
      guard let follow = state.chats[i].follow, let thread = state.chats[i].thread, state.shared
      else {
        finishWatch(i, "Для этого чата недоступна общая история.")
        continue
      }
      do {
        let turn = try TurnWatch.latest(thread, home: state.history)
        switch follow.decision(turn) {
        case .wait: continue
        case .stopped:
          finishWatch(i, "Задача остановлена вручную или завершилась другой ошибкой.")
          continue
        case .superseded:
          finishWatch(i, "В чате уже начался новый ход.")
          continue
        case .completed:
          finishWatch(i, "Ход завершился без исчерпания лимита.")
          continue
        case .send: break
        }
        let key = Data(SHA256.hash(data: Data(thread.utf8))).base64EncodedString()
          .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
          .replacingOccurrences(of: "=", with: "")
        guard let finished = follow.finishedAt else {
          if turn.outcome == .limited, let id = bindings[key],
            let n = state.profiles.firstIndex(where: { $0.id == id })
          {
            state.profiles[n].blocked = Date().addingTimeInterval(90)
          }
          state.chats[i].follow?.finishedAt = Date()
          state.chats[i].follow?.note = "Ход завершён. Проверяем лимиты."
          nextCheck = .distantPast
          save()
          continue
        }
        guard directStatus == .listening else {
          watchNote(i, "Включите «Официальный Codex» для передачи сообщения.")
          continue
        }
        guard Date().timeIntervalSince(finished) > 2, let p = chooseDirect(thread: key, attempt: 0),
          let checked = p.checked, checked >= finished
        else {
          watchNote(i, "Ждём доступного лимита.")
          continue
        }
        if try TurnWatch.queued(thread, home: state.history) {
          finishWatch(i, "В очереди Codex уже есть сообщение.")
          continue
        }
        running = state.chats[i].id
        begin("Передача в Codex") { [self] in
          defer { save() }
          do {
            guard !cancelled, state.chats[i].phase == .watching, directStatus == .listening else {
              return
            }
            let cli = try executable()
            guard try TurnWatch.latest(thread, home: state.history) == turn,
              try !TurnWatch.queued(thread, home: state.history)
            else {
              finishWatch(i, "Чат уже продолжен.")
              return
            }
            state.chats[i].phase = .transferring
            guard save() else { return }
            try await TurnWatch.submit(
              thread: thread, text: state.chats[i].input, home: state.history, cli: cli)
            state.chats[i].phase = .handedOff
            state.chats[i].sent = true
            state.chats[i].log +=
              "\nСообщение добавлено в штатную очередь Codex. Откройте исходный чат в Codex, чтобы он принял сообщение.\n"
          } catch {
            state.chats[i].phase = .uncertain
            state.chats[i].log += "\nПроверьте очередь Codex. Повторная отправка отключена.\n"
          }
        }
        return true
      } catch { watchNote(i, "Не удалось прочитать состояние. Повторяем проверку без отправки.") }
    }
    return false
  }
  private func watchNote(_ i: Int, _ value: String) {
    if state.chats[i].follow?.note != value { state.chats[i].follow?.note = value }
  }
  private func finishWatch(_ i: Int, _ reason: String) {
    state.chats[i].phase = .skipped
    state.chats[i].log += "\n" + reason + " Сообщение не отправлено.\n"
    save()
  }
}
