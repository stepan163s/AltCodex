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
        if try TurnWatch.queued(target.id, home: state.history) {
          composeError =
            turn.interrupted ? FollowUp.Delivery.resume.hint : FollowUp.Delivery.waiting.hint
        } else if turn.outcome == .active {
          followTurn = turn.id
        } else {
          idleTurn = turn
        }
      } catch { composeError = "Не удалось проверить, завершён ли ход. Откройте историю повторно." }
    }
    composing = true
  }

  // Queue membership is observable, the desktop client's pause flag is not.
  // Never infer that a removed message ran or resubmit it.
  func checkDeliveries() {
    guard !locked, state.shared else { return }
    var checked = Set<String>()
    for i in state.chats.indices.reversed() {
      guard let thread = state.chats[i].thread, checked.insert(thread).inserted,
        state.chats[i].phase == .handedOff,
        let follow = state.chats[i].follow,
        !([.continued, .externalDone, .externalStopped].contains(follow.delivery))
      else { continue }
      let status: FollowUp.Delivery
      do {
        let queued = try TurnWatch.queued(thread, home: state.history)
        let turn = try TurnWatch.latest(thread, home: state.history)
        if turn.id != follow.turn {
          if let detected = follow.observedTurn, detected != turn.id {
            status = .continued
          } else if queued {
            status = .waiting
          } else {
            switch turn.outcome {
            case .active:
              status = .external
              if follow.observedTurn == nil {
                state.chats[i].follow?.observedTurn = turn.id
                state.chats[i].startedAt = Date()
              }
            case .completed: status = .externalDone
            case .limited, .stopped: status = .externalStopped
            }
          }
        } else if queued {
          status = turn.interrupted ? .resume : .waiting
        } else {
          status = .removed
        }
      } catch { status = .unknown }
      if follow.delivery != status {
        state.chats[i].follow?.delivery = status
        save()
      }
    }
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
        if let retry = follow.retryAfter, retry > Date() { continue }
        let local = follow.mode == .local
        guard local || directStatus == .listening else {
          watchNote(i, "Включите «Официальный Codex» для передачи сообщения.")
          continue
        }
        var context = state.chats[i]
        if context.account == nil { context.account = bindings[key] }
        let candidate = local ? state.choose(context) : chooseDirect(thread: key, attempt: 0)
        guard Date().timeIntervalSince(finished) > 2, let p = candidate,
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
        if local {
          state.chats[i].follow?.retryAfter = nil
          begin("Запуск · " + p.email) { [self] in
            guard !cancelled, state.chats[i].phase == .watching else { return }
            await execute(i, p, expected: turn)
          }
          return true
        }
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
              thread: thread, text: state.chats[i].prompt, home: state.history, cli: cli)
            state.chats[i].phase = .handedOff
            state.chats[i].sent = true
            state.chats[i].follow?.note = nil
            state.chats[i].follow?.delivery = turn.interrupted ? .resume : .waiting
            state.chats[i].log +=
              "\nСообщение передано в очередь Codex.\n"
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
