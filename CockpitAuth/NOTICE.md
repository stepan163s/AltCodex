# Cockpit Tools — авторизация Codex

Автор исходных модулей — jlcodes99 и участники Cockpit Tools.
https://github.com/jlcodes99/cockpit-tools/tree/328eed99c0f8634e35d07a76d425820430179973

В AltCodex 1.2 использованы файлы из crates/cockpit-core/src/modules на указанном коммите.

* codex_oauth.rs — оригинальная реализация OAuth, PKCE, локального callback, авторизации по коду устройства и обновления токенов. Изменены заголовок, текст и фон HTML-страницы возврата.
* oauth_pending_state.rs — исходный модуль хранения незавершённых сеансов без изменений.
* main.rs — адаптация для AltCodex. Вместо Tauri используется локальный процесс с каналами stdin/stdout, собственным каталогом данных и атомарной записью. Журналирование отключено.

Лицензия на эти материалы и адаптацию — Creative Commons Attribution-NonCommercial-ShareAlike 4.0 International (CC BY-NC-SA 4.0).
https://creativecommons.org/licenses/by-nc-sa/4.0/
https://creativecommons.org/licenses/by-nc-sa/4.0/legalcode

Сборка предназначена для некоммерческого использования. При распространении сохраняйте атрибуцию и условия лицензии. Для коммерческого использования Cockpit Tools автор просит получить отдельное письменное разрешение.

В релизе AltCodex 1.2.0 вызовы chrono в codex_oauth.rs заменены на эквивалентные операции time, упрощён возврат номера порта. Локальная маршрутизация в direct.rs разработана для AltCodex. Тексты лицензий сторонних библиотек Rust включены в Contents/Resources/ThirdPartyNotices.txt.
