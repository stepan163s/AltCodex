import SwiftUI

@main struct AltCodex: App {
  @StateObject private var model = Controller()
  var body: some Scene {
    Window("AltCodex", id: "main") {
      Dashboard(m: model).frame(minWidth: 820, minHeight: 590)
    }.windowStyle(.hiddenTitleBar).defaultSize(width: 940, height: 640)
    MenuBarExtra("AltCodex", systemImage: model.running == nil ? "terminal" : "bolt.circle.fill") {
      MenuContent(m: model)
    }
  }
}
struct MenuContent: View {
  @ObservedObject var m: Controller
  @Environment(\.openWindow) var open
  var body: some View {
    Button("Открыть AltCodex") {
      open(id: "main")
      NSApp.activate(ignoringOtherApps: true)
    }
    Divider()
    ForEach(m.state.profiles) { p in
      Text(p.email + "   " + p.windows.map { "\($0.remaining)%" }.joined(separator: " / "))
    }
    Text(
      m.busy.isEmpty ? "В очереди · \(m.state.chats.filter{$0.pending}.count)" : m.busy)
    if m.directStatus == .listening {
      Text("Codex · " + m.directDescription)
      Button("Отключить Codex") { m.stopDirect() }
    }
    Button("Обновить лимиты") { m.refresh() }.disabled(!m.busy.isEmpty)
    Divider()
    Button("Выйти") {
      m.stop()
      NSApp.terminate(nil)
    }.keyboardShortcut("q")
  }
}
struct Dashboard: View {
  @ObservedObject var m: Controller
  var first: Bool { m.state.showWelcome }
  var idle: Bool { m.busy.isEmpty && !m.locked }
  var waiting: Int { m.state.chats.filter { $0.pending }.count }
  var body: some View {
    Group {
      if first {
        HStack(spacing: 0) {
          Alpine().frame(minWidth: 325, maxWidth: .infinity, maxHeight: .infinity).overlay(
            alignment: .topLeading
          ) {
            Brand(size: 25).padding(.leading, 38).padding(.top, 72)
          }
          signIn.frame(width: 360).padding(.horizontal, 60)
            .frame(maxHeight: .infinity)
            .overlay(alignment: .topTrailing) {
              if idle {
                Button {
                  m.skipLogin()
                } label: {
                  HStack(spacing: 6) {
                    Text("Пропустить")
                    Image(systemName: "arrow.right")
                  }
                }.buttonStyle(ActionStyle()).padding(.top, 40).padding(.trailing, 28)
                  .help("Открыть AltCodex без входа")
              }
            }
        }
      } else {
        HStack(spacing: 0) {
          sidebar
          VStack(alignment: .leading, spacing: 22) {
            if m.page == 0 { accounts } else if m.page == 1 { queue } else { settings }
          }.padding(.horizontal, 30).padding(.top, 55).padding(.bottom, 24).frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.ink).ignoresSafeArea()
      .sheet(isPresented: $m.adding) {
        VStack(alignment: .leading) {
          close("Добавить аккаунт") {
            m.stop()
            m.adding = false
          }
          signIn
        }.padding(30).frame(width: 430).background(Color.ink)
      }
      .onChange(of: m.state.profiles.map(\.id)) { _, _ in m.adding = false }
      .sheet(isPresented: $m.composing) { composer }
      .sheet(isPresented: $m.viewing) { details }
      .sheet(isPresented: $m.picking) { history }
      .alert(
        "AltCodex",
        isPresented: Binding(get: { !m.alert.isEmpty }, set: { if !$0 { m.alert = "" } })
      ) {
        Button("OK") { m.alert = "" }
      } message: {
        Text(m.alert)
      }
      .alert(
        "Удалить профиль?",
        isPresented: Binding(get: { m.removing != nil }, set: { if !$0 { m.removing = nil } })
      ) {
        Button("Отмена", role: .cancel) {}
        Button("Удалить", role: .destructive) { if let p = m.removing, idle { m.remove(p) } }
      } message: {
        Text("Данные входа в AltCodex будут удалены. История чатов сохранится.")
      }
      .alert("Подключить официальный Codex?", isPresented: $m.confirmDirect) {
        Button("Отмена", role: .cancel) {}
        Button("Подключить") { m.startDirect() }
      } message: {
        Text(
          "AltCodex временно изменит openai_base_url в ~/.codex/config.toml. Запросы к моделям из Codex и CLI будут идти через подключённые аккаунты. Отключите маршрутизацию OpenCodex, если она активна. Перезапустите Codex после включения и отключения. Оставьте AltCodex открытым."
        )
      }
      .tint(.pearl).preferredColorScheme(.dark)
  }
  func close(_ title: String, _ action: @escaping () -> Void) -> some View {
    HStack {
      Text(title).heading(21).lineLimit(1)
      Spacer()
      Button(action: action) {
        Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(Color.mist)
      }.buttonStyle(.plain).keyboardShortcut(.cancelAction)
    }
  }
  var signIn: some View {
    VStack(alignment: .leading, spacing: 0) {
      if m.busy == "Вход в ChatGPT" {
        ProgressView().padding(.bottom, 22)
        Text(m.code.isEmpty ? "Завершите вход" : "Введите код").heading()
        Text(
          m.code.isEmpty
            ? "Подтвердите вход в браузере. Окно обновится автоматически."
            : "Скопируйте код и введите его на странице ChatGPT."
        ).hint().padding(.vertical, 14)
        if !m.code.isEmpty {
          HStack {
            Text(m.code).font(.title.monospaced()).textSelection(.enabled)
            Spacer()
            Button("Копировать") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(m.code, forType: .string)
            }
          }.tile().padding(.bottom, 18)
        }
        if let url = m.loginURL {
          Button("Открыть в браузере") { NSWorkspace.shared.open(url) }.buttonStyle(
            ActionStyle(primary: true, wide: true))
        }
        if m.loginURL != nil && m.code.isEmpty {
          Button("Вставить ссылку возврата из буфера") { m.submitCallback() }.buttonStyle(
            ActionStyle(wide: true)
          ).padding(.top, 12)
          Text(
            "Если браузер не вернулся в AltCodex, скопируйте адрес страницы localhost из адресной строки."
          ).hint().padding(.top, 8)
        }
        if !m.loginHint.isEmpty { Text(m.loginHint).hint().padding(.top, 10) }
        Button("Отменить вход") { m.stop() }.buttonStyle(ActionStyle(wide: true)).padding(.top, 12)
      } else {
        if m.state.profiles.isEmpty && m.state.chats.isEmpty {
          if first { Text("Добро пожаловать").heading(26) }
          Text("Войдите в ChatGPT, чтобы следить за лимитами и продолжать чаты после их сброса.")
            .hint().padding(.top, 10)
          Text("История чатов").foregroundStyle(Color.mist).padding(.top, 30).padding(.bottom, 4)
          historyChoice(false, "Только AltCodex", "Отдельная история чатов")
          Divider()
          historyChoice(true, "Вместе с Codex", "Доступ к существующим чатам")
        } else {
          Text(
            "При автопереключении новый аккаунт сможет продолжать задачи из очереди и получит их контекст."
          ).hint().padding(.top, 12)
        }
        Button {
          m.login(false)
        } label: {
          HStack {
            Text("Войти через браузер")
            Image(systemName: "arrow.up.right")
          }
        }.buttonStyle(ActionStyle(primary: true, wide: true)).padding(.top, 28).disabled(!idle)
        Button {
          m.login(true)
        } label: {
          Text("Войти по коду устройства").foregroundStyle(Color.mist).frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.top, 18).disabled(!idle)

      }
    }.interactiveDismissDisabled(!idle)
  }
  func historyChoice(_ shared: Bool, _ title: String, _ detail: String) -> some View {
    let active = m.state.shared == shared
    return Button {
      m.state.shared = shared
      m.save()
    } label: {
      HStack(spacing: 14) {
        Image(systemName: active ? "circle.inset.filled" : "circle").font(.system(size: 17))
          .foregroundStyle(active ? Color.pearl : Color.mist.opacity(0.55))
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.system(size: 14, weight: .semibold))
          Text(detail).font(.system(size: 12)).foregroundStyle(Color.mist)
        }
        Spacer()

      }.padding(.vertical, 13).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  var status: String {
    if let chat = m.state.chats.first(where: { $0.executing }) {
      return (chat.phase == .running ? "В работе" : "В работе в Codex") + "\n" + chat.title
    }
    if !m.busy.isEmpty { return m.busy }
    if m.locked { return "Очередь недоступна" }
    if m.state.profiles.isEmpty { return "Добавьте аккаунт" }
    if waiting == 0 {
      if m.state.chats.contains(where: { $0.phase == .handedOff && $0.follow?.delivery == .resume })
      {
        return "Проверьте Resume в Codex"
      }
      return "Готов к работе"
    }
    if let queued = m.state.chats.first(where: {
      $0.phase == .waiting && $0.sent && m.state.choose($0) == nil
    }) {
      return "Ждём сброса лимита\n" + queued.title
    }
    if let watch = m.state.chats.first(where: { $0.phase == .watching }),
      !m.state.chats.contains(where: { $0.phase == .waiting })
    {
      return watch.follow?.note ?? "Ждём завершения хода в Codex"
    }
    if m.nextCheck <= Date()
      || m.state.chats.contains(where: { $0.phase == .waiting && m.state.choose($0) != nil })
    {
      return "Подготовка задачи"
    }
    return "Ожидание лимита\nПроверка в " + m.nextCheck.formatted(date: .omitted, time: .standard)
  }
  var sidebar: some View {
    VStack(alignment: .leading, spacing: 7) {
      Brand(size: 21).padding(.leading, 10).padding(.bottom, 23)
      Button {
        compose()
      } label: {
        Label("Новая задача", systemImage: "plus")
      }.buttonStyle(ActionStyle(primary: true, wide: true)).keyboardShortcut("n").disabled(
        m.state.profiles.isEmpty
      ).padding(.bottom, 17)
      nav(0, "Аккаунты", "person.2", m.state.profiles.count)
      nav(1, "Очередь", "tray.2", waiting)
      nav(2, "Настройки", "slider.horizontal.3", 0)
      Spacer()
      HStack {
        if idle && !m.state.chats.contains(where: { $0.executing }) {
          Circle().fill(Color.mist).frame(width: 7, height: 7)
        } else {
          ProgressView().controlSize(.small)
        }
        Text(status).font(.callout).foregroundStyle(Color.mist).lineLimit(3)
      }.padding(.horizontal, 10)
      if m.running != nil && m.busy != "Передача в Codex" {
        Button("Остановить") { m.stop() }.buttonStyle(ActionStyle(wide: true))
      }
    }.padding(.top, 56).padding(.horizontal, 16).padding(.bottom, 24).frame(width: 211).background(
      Color(rgb: 0x131314)
    ).background(alignment: .bottom) { Color.clear }
  }
  func nav(_ id: Int, _ title: String, _ icon: String, _ count: Int) -> some View {
    let active = m.page == id
    return Button {
      m.page = id
    } label: {
      HStack(spacing: 11) {
        Image(systemName: icon).frame(width: 21)
        Text(title).fontWeight(.medium)
        Spacer()
        if count > 0 { Text("\(count)").monospacedDigit().font(.caption.bold()) }
      }
      .padding(.horizontal, 12).frame(height: 40).foregroundStyle(active ? Color.pearl : Color.mist)
      .background(
        active ? Color.pearl.opacity(0.09) : .clear, in: RoundedRectangle(cornerRadius: 10)
      ).contentShape(Rectangle())
    }.buttonStyle(.plain)
  }
  var directSwitch: some View {
    HStack(spacing: 16) {
      VStack(alignment: .leading, spacing: 5) {
        HStack {
          Text("Официальный Codex").font(.headline)
          if m.directStatus == .listening { Image(systemName: "link").foregroundStyle(Color.mist) }
        }
        Text(m.directDescription).hint()
      }
      Spacer()
      if m.directStatus == .starting || m.directStatus == .stopping {
        ProgressView().controlSize(.small)
      } else {
        Toggle(
          "Официальный Codex",
          isOn: Binding(
            get: { m.directStatus == .listening },
            set: { enable in
              if enable { m.confirmDirect = true } else { m.stopDirect() }
            })
        ).labelsHidden().toggleStyle(.switch).disabled(m.directStatus == .off && !m.canStartDirect)
      }
    }
  }
  var accounts: some View {
    Group {
      HStack {
        Text("Аккаунты").heading()
        Spacer()
        if !m.state.profiles.isEmpty {
          Button {
            m.refresh()
          } label: {
            Image(systemName: "arrow.clockwise")
          }.buttonStyle(ActionStyle()).help("Обновить лимиты").disabled(!idle)
          Button("Добавить", systemImage: "plus") { m.adding = true }.buttonStyle(ActionStyle())
            .disabled(!idle)
        }
      }
      directSwitch
      if m.state.profiles.isEmpty {
        VStack(spacing: 16) {
          Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 36))
            .foregroundStyle(Color.mist)
          Text("Нет подключённых аккаунтов").heading(19)
          Text("Добавьте аккаунт ChatGPT, чтобы видеть лимиты и запускать чаты.").hint()
            .multilineTextAlignment(.center)
          Button("Добавить аккаунт", systemImage: "plus") { m.adding = true }.buttonStyle(
            ActionStyle(primary: true)
          ).disabled(!idle)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        HStack(spacing: 14) {
          VStack(alignment: .leading, spacing: 4) {
            Text("Автопереключение").font(.headline)
            Text(
              m.state.rotate
                ? "При исчерпании лимита следующий запрос может перейти на другой аккаунт."
                : "При исчерпании лимита другой аккаунт не используется."
            ).hint()
          }
          Spacer()
          rotation
        }.padding(.bottom, 16).overlay(alignment: .bottom) { Divider() }
        HStack {
          Text("Остаток лимитов").font(.headline)
          Spacer()
          Text("Доступно \(m.state.profiles.filter(\.ready).count) из \(m.state.profiles.count)")
            .foregroundStyle(Color.mist)
        }
        ScrollView {
          VStack(spacing: 0) {
            ForEach(m.state.profiles) { p in
              profile(p)
              Divider()
            }
          }.padding(1)
        }.scrollIndicators(.hidden)
      }
    }
  }
  var rotation: some View {
    Toggle("Автопереключение", isOn: $m.state.rotate).labelsHidden().toggleStyle(.switch).onChange(
      of: m.state.rotate
    ) { _, _ in m.save() }
  }
  func profile(_ p: Profile) -> some View {
    VStack(alignment: .leading, spacing: 17) {
      HStack(spacing: 12) {
        Text(String(p.email.prefix(1)).uppercased()).font(.headline).foregroundStyle(Color.pearl)
          .frame(width: 36, height: 36).background(Color.pearl.opacity(0.12), in: Circle())
        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(p.email).font(.system(size: 14, weight: .semibold)).lineLimit(1).truncationMode(
              .middle)
            if p.id == m.state.preferred {
              Image(systemName: "star.fill").foregroundStyle(Color.mist).help("Основной аккаунт")
            }
          }
          Text(p.plan.uppercased()).font(.caption).foregroundStyle(Color.mist)
        }
        Spacer()
        Text(p.ready ? "Доступен" : p.error != nil ? "Ошибка" : "Ожидание").foregroundStyle(
          p.ready ? Color.pearl : Color.sun
        ).font(.callout)
        Menu {
          Button(p.id == m.state.preferred ? "Снять приоритет" : "Сделать основным") {
            m.state.preferred = p.id == m.state.preferred ? nil : p.id
            m.save()
          }
          Button("Удалить аккаунт", role: .destructive) { m.removing = p }
        } label: {
          Image(systemName: "ellipsis")
        }.menuStyle(.borderlessButton).fixedSize().disabled(!idle)
      }
      if let error = p.error {
        Text(error).hint().textSelection(.enabled)
      } else if !p.windows.isEmpty {
        HStack(spacing: 24) {
          ForEach(p.windows.indices, id: \.self) { i in meter(p.windows[i], i) }
        }
      }
    }.padding(.vertical, 18)
  }
  func meter(_ w: WindowLimit, _ i: Int) -> some View {
    let tone: Color = w.remaining <= 15 ? .sun : Color(rgb: 0xCBCBD0)
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(w.minutes == 0 ? (i == 0 ? "Основной" : "Дополнительный") : w.name)
        Spacer()
        Text("\(w.remaining)%").fontWeight(.semibold).monospacedDigit().foregroundStyle(tone)
      }
      GeometryReader { g in
        ZStack(alignment: .leading) {
          Capsule().fill(.white.opacity(0.09))
          Capsule().fill(tone).frame(width: g.size.width * Double(w.remaining) / 100)
        }
      }.frame(height: 4)
      if let d = w.reset {
        Text("Сброс " + d.formatted(date: .abbreviated, time: .shortened)).font(.caption)
          .foregroundStyle(Color.mist)
      }
    }.frame(maxWidth: .infinity)
  }
  var queue: some View {
    Group {
      HStack {
        Text("Очередь").heading()
        Spacer()
        Button("Из истории", systemImage: "clock.arrow.circlepath") { m.list() }.buttonStyle(
          ActionStyle()
        ).disabled(!idle || m.state.profiles.isEmpty)
      }
      if m.state.chats.isEmpty {
        VStack(spacing: 16) {
          Image(systemName: "tray").font(.system(size: 36)).foregroundStyle(Color.pearl)
          Text("Здесь пока нет задач").heading(19)
          if m.state.profiles.isEmpty {
            Text("Для запуска чатов подключите ChatGPT.").hint()
            Button("Добавить аккаунт", systemImage: "plus") { m.adding = true }.buttonStyle(
              ActionStyle(primary: true)
            ).disabled(!idle)
          } else {
            Text("Создайте задачу или продолжите чат из истории.").hint()
            Button("Новая задача", systemImage: "plus") { compose() }.buttonStyle(
              ActionStyle(primary: true))
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollView {
          LazyVStack(spacing: 10) {
            ForEach(m.state.chats.reversed()) { chat in
              Button {
                m.selected = chat.id
                m.viewing = true
              } label: {
                HStack(spacing: 12) {
                  Image(systemName: "text.bubble").foregroundStyle(Color.mist).font(.title3)
                  VStack(alignment: .leading, spacing: 6) {
                    Text(chat.title).lineLimit(1).font(.headline)
                    if chat.executing {
                      activity(chat)
                    } else {
                      Text(chat.cwd).lineLimit(1).truncationMode(.middle).font(.callout)
                        .foregroundStyle(Color.mist)
                    }
                  }
                  Spacer()
                  phase(chat)
                  Image(systemName: "chevron.right").foregroundStyle(Color.mist)
                }.padding(.vertical, 14).overlay(alignment: .bottom) { Divider() }.contentShape(
                  Rectangle())
              }.buttonStyle(.plain)
            }
          }.padding(1)
        }
      }
    }
  }
  func activity(_ chat: Chat) -> some View {
    HStack(spacing: 6) {
      if let date = chat.startedAt { Text(date, style: .timer).monospacedDigit().fixedSize() }
      Text(chat.activity ?? "Выполняется в Codex").lineLimit(1)
      if let profile = m.state.profiles.first(where: { $0.id == chat.account }) {
        Text(profile.email).lineLimit(1)
      }
    }.font(.callout).foregroundStyle(Color.mist)
  }
  func phase(_ chat: Chat) -> some View {
    let waiting = chat.phase == .watching && chat.follow?.finishedAt != nil
    let needConnection = chat.follow?.mode != .local && m.directStatus != .listening
    let label =
      chat.phase == .waiting && chat.sent && m.state.choose(chat) == nil
      ? "Ждёт лимита"
      : waiting
        ? (chat.follow?.retryAfter != nil
          ? "Чат занят" : needConnection ? "Ждёт подключения" : "Ждёт лимита")
        : (chat.follow?.delivery?.rawValue ?? chat.phase.rawValue)
    return HStack(spacing: 7) {
      if chat.executing || chat.phase == .starting { ProgressView().controlSize(.small) }
      Text(label).font(.callout.weight(.medium)).fixedSize().foregroundStyle(
        chat.phase == .failed
          ? Color(rgb: 0xDFA29C) : chat.executing || chat.phase == .done ? Color.pearl : Color.mist)
    }
  }
  var modeSettings: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Запуск чатов из общей истории").font(.headline)
      Picker(
        "Режим запуска",
        selection: Binding(
          get: { m.state.mode },
          set: { value in
            m.state.launchMode = value
            m.save()
          })
      ) {
        Text("Самостоятельно").tag(LaunchMode.local)
        Text("Очередь Codex").tag(LaunchMode.native)
      }.labelsHidden().pickerStyle(.segmented).disabled(m.locked)
      Text(
        m.state.mode == .local
          ? "AltCodex отправит ваш текст, а после исчерпания лимита продолжит на доступном аккаунте. Чат может быть занят в Codex."
          : "Сообщение получает официальный клиент. После прерывания он может ждать Resume."
      ).hint()
      Text("Применяется к новым заданиям.").hint()
    }.tile()
  }
  var followDefaults: some View {
    VStack(alignment: .leading, spacing: 9) {
      Text("Автопродолжение · по умолчанию").font(.headline)
      Toggle(
        "Также после обычного завершения",
        isOn: Binding(
          get: { m.state.defaultAlsoOnSuccess },
          set: { value in
            m.state.followAfterSuccess = value
            m.save()
          }
        )
      ).toggleStyle(.switch).disabled(m.locked)
      Text(
        m.state.defaultAlsoOnSuccess
          ? "Для новых сообщений в активных чатах — после лимита или успешного завершения."
          : "Для новых сообщений в активных чатах — только при остановке из-за лимита."
      ).hint()
    }.frame(maxWidth: .infinity, alignment: .leading).tile()
  }
  var settings: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        Text("Настройки").heading()
        modeSettings
        followDefaults
        directSwitch.tile()
        HStack {
          VStack(alignment: .leading, spacing: 8) {
            Text("Автопереключение").font(.headline)
            Text(
              "При смене аккаунта контекст чата передаётся другому профилю. Добавляйте только те аккаунты, которым доступны данные проекта."
            ).hint()
          }
          Spacer()
          rotation
        }.tile()
        VStack(alignment: .leading, spacing: 10) {
          Label(
            m.state.shared ? "Общая история с Codex" : "Отдельная история AltCodex",
            systemImage: "clock.arrow.circlepath"
          ).font(.headline)
          Text(
            m.state.shared
              ? "Не запускайте один чат одновременно в обоих приложениях."
              : "В списке истории видны только чаты AltCodex."
          ).hint()
          if m.state.profiles.isEmpty && m.state.chats.isEmpty {
            Toggle("Вместе с Codex", isOn: $m.state.shared).toggleStyle(.switch).onChange(
              of: m.state.shared
            ) { _, _ in m.save() }
          } else {
            Text("Чтобы выбрать другую историю, уберите задания из очереди и удалите профили.")
              .hint()
          }
        }.frame(maxWidth: .infinity, alignment: .leading).tile()
        Link(
          "Авторизация Cockpit Tools · CC BY-NC-SA 4.0",
          destination: URL(string: "https://github.com/jlcodes99/cockpit-tools")!)
        Label("AltCodex 1.2.5   ·   macOS", systemImage: "info.circle").foregroundStyle(Color.mist)
      }.padding(1)
    }
  }
  func compose(_ target: Recent? = nil) { m.prepareMessage(target) }
  var composer: some View {
    VStack(alignment: .leading, spacing: 18) {
      close(m.target == nil ? "Новая задача" : "Продолжить чат") { m.composing = false }
      if let t = m.target {
        Text(t.title).font(.headline).lineLimit(2)
        Text(t.cwd).hint()
      } else {
        HStack {
          Text("Проект").font(.headline)
          Spacer()
          Button("Из истории", systemImage: "clock.arrow.circlepath") {
            m.composing = false
            m.list()
          }.buttonStyle(.plain).foregroundStyle(Color.pearl).disabled(!idle)
        }
        Button {
          let panel = NSOpenPanel()
          panel.canChooseDirectories = true
          panel.canChooseFiles = false
          if panel.runModal() == .OK { m.cwd = panel.url?.path ?? "" }
        } label: {
          Label(m.cwd.isEmpty ? "Выбрать папку проекта" : m.cwd, systemImage: "folder").lineLimit(1)
            .truncationMode(.middle)
        }.buttonStyle(ActionStyle(wide: true))
      }
      Text("Сообщение для Codex").font(.headline)
      TextField("Что нужно сделать?", text: $m.prompt, axis: .vertical).lineLimit(5...10)
        .textFieldStyle(.plain).tile()
      if m.target != nil && m.state.shared && m.state.mode == .local && m.composeError.isEmpty {
        Text(
          "Самостоятельный запуск · AltCodex сможет менять файлы проекта. Если чат занят, дождёмся освобождения."
        ).hint()
      }
      if m.followTurn != nil {
        VStack(alignment: .leading, spacing: 9) {
          Text("Сейчас в Codex выполняется задача").font(.headline)
          Text(
            "Дождёмся окончания текущего хода. При остановке из-за лимита сообщение уйдёт, когда будет доступен аккаунт."
          ).hint()
          Toggle("Также после обычного завершения", isOn: $m.alsoOnSuccess).toggleStyle(.switch)
          if m.state.mode == .native && m.directStatus != .listening {
            Text("Для отправки включите «Официальный Codex» в разделе «Аккаунты».").hint()
          }
        }.tile()
      } else if !m.composeError.isEmpty {
        Text(m.composeError).hint()
      } else if m.target != nil && m.state.shared && m.state.mode == .native {
        if m.idleTurn?.interrupted == true {
          Label("Предыдущий ход прерван", systemImage: "pause.circle").font(.headline)
          Text(
            "Codex может оставить очередь на паузе. После добавления проверьте кнопку Resume над полем ввода в чате."
          ).hint()
        } else {
          followDefaults
        }
        if m.directStatus != .listening {
          Text("Для передачи включите «Официальный Codex» в разделе «Аккаунты».").hint()
        }
        Text(
          "Задача не выполняется. При доступном лимите сообщение попадёт в очередь Codex. Оставьте чат открытым."
        ).hint()
      } else {
        Text("Задача запустится при доступном лимите. Codex сможет менять файлы в папке проекта.")
          .hint()
      }
      Button(
        m.target != nil && m.state.shared && m.state.mode == .native && m.followTurn == nil
          ? "Передать в очередь Codex" : "Добавить в очередь", systemImage: "plus"
      ) {
        m.enqueue(
          Chat(
            thread: m.target?.id, cwd: m.target?.cwd ?? m.cwd,
            title: m.target?.title ?? String(m.prompt.prefix(80)), prompt: m.prompt,
            follow: m.followTurn.map { FollowUp(turn: $0, alsoOnSuccess: m.alsoOnSuccess) }
              ?? m.idleTurn.map { FollowUp.message(for: $0, alsoOnSuccess: false) }))
        m.composing = false
        m.page = 1
      }.buttonStyle(ActionStyle(primary: true, wide: true)).keyboardShortcut(
        .return, modifiers: .command
      ).disabled(
        !m.composeError.isEmpty || (m.target == nil && m.cwd.isEmpty)
          || m.prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || m.locked
          || m.state.profiles.isEmpty)
    }.padding(28).frame(width: 510).background(Color.ink)
  }
  var details: some View {
    VStack(alignment: .leading, spacing: 16) {
      if let i = m.state.chats.firstIndex(where: { $0.id == m.selected }) {
        let chat = m.state.chats[i]
        close(chat.title) { m.viewing = false }
        HStack {
          phase(chat)
          Text(chat.cwd).lineLimit(1).truncationMode(.middle).foregroundStyle(Color.mist)
        }
        if chat.executing { activity(chat) }
        if chat.retries > 0 { Text("Остановок из-за лимита · " + String(chat.retries)).hint() }
        if let follow = chat.follow { Text("Режим · " + (follow.mode ?? .native).rawValue).hint() }
        if chat.phase == .handedOff, let status = chat.follow?.delivery {
          Text(status.hint).hint().tile()
        }
        if let follow = chat.follow, [.watching, .paused].contains(chat.phase) {
          VStack(alignment: .leading, spacing: 10) {
            Text(
              follow.note
                ?? "Ждём завершения текущего хода в Codex. При ручной остановке сообщение не уйдёт."
            ).hint()
            if follow.explicitStart != true {
              Toggle(
                "Также после обычного завершения",
                isOn: Binding(
                  get: { follow.alsoOnSuccess },
                  set: { value in
                    m.state.chats[i].follow?.alsoOnSuccess = value
                    m.save()
                  })
              ).toggleStyle(.switch).disabled(follow.finishedAt != nil)
            }
          }.tile()
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            Text(chat.prompt).fontWeight(.medium)
            Text(chat.log).lineSpacing(3)
          }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }.tile()
        HStack {
          if [.waiting, .watching].contains(chat.phase) {
            Button("Пауза") {
              m.state.chats[i].phase = .paused
              m.save()
            }
          }
          if chat.phase == .running { Button("Остановить") { m.stop() } }
          if [.failed, .paused].contains(chat.phase) {
            Button("Возобновить") {
              if let thread = chat.thread,
                m.state.chats.contains(where: { $0.thread == thread && $0.pending })
              {
                m.alert = "Чат уже в очереди."
                return
              }
              m.state.chats[i].phase = chat.follow == nil ? .waiting : .watching
              m.state.chats[i].retries = 0
              m.save()
              m.nextCheck = .distantPast
            }
          }
          if let t = chat.thread, !chat.pending, chat.phase != .uncertain, chat.phase != .handedOff
          {
            Button("Продолжить чат") {
              m.viewing = false
              compose(Recent(["id": t, "name": chat.title, "cwd": chat.cwd]))
            }
          }
          Spacer()
          Button("Убрать из списка") {
            m.viewing = false
            m.state.chats.remove(at: i)
            m.selected = nil
            m.save()
          }.disabled(m.running != nil)
        }.buttonStyle(ActionStyle())
      }
    }.padding(28).frame(width: 590, height: 460).background(Color.ink)
  }
  var history: some View {
    VStack(alignment: .leading, spacing: 16) {
      close("История чатов") { m.picking = false }
      TextField("Поиск по последним 100 чатам", text: $m.search).textFieldStyle(.plain).tile()
      if m.recent.isEmpty { Text("В выбранной истории нет доступных чатов.").hint() }
      ScrollView {
        LazyVStack(spacing: 10) {
          ForEach(
            m.recent.filter {
              m.search.isEmpty || $0.title.localizedCaseInsensitiveContains(m.search)
            }
          ) { r in
            Button {
              m.picking = false
              compose(r)
            } label: {
              VStack(alignment: .leading, spacing: 6) {
                Text(r.title).lineLimit(1).font(.headline)
                Text(r.cwd).font(.caption).foregroundStyle(Color.mist)
              }.frame(maxWidth: .infinity, alignment: .leading).tile().contentShape(Rectangle())
            }.buttonStyle(.plain)
          }
        }.padding(1)
      }
    }.padding(28).frame(width: 550, height: 460).background(Color.ink)
  }
}
