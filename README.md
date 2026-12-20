# OpenCode Mobile

Маленький локальный лаунчер-приложение (PWA) для [OpenCode](https://opencode.ai):
один тап по иконке — сервис OpenCode запускается сам, открывается веб-интерфейс.
Работает на Linux, macOS, Windows (через Node.js), в Termux и на Android
(WebView-обёртка + Termux).

Проект неофициальный и не связан с авторами OpenCode.

## Возможности

- **Без зависимостей**: сервер на Node.js (`server.mjs`), только встроенные модули.
- **PWA**: страница-лаунчер с manifest'ом и service worker'ом, устанавливается
  как приложение на главный экран / в браузере.
- **Умный запуск**: проверяет сервис OpenCode напрямую по HTTP через
  `service.json`, при необходимости запускает `opencode service start`,
  получает ссылку через `opencode pair` и открывает веб-интерфейс.
- **Кэширование**: gzip/ETag/304 для страницы и ассетов, immutable-кэш иконок,
  положительный/отрицательный кэш статуса и dedupe одновременных запросов.
- **Кроссплатформенность**: `server.mjs` и `start.sh` работают в Termux,
  Linux, macOS и WSL; сервер можно запустить просто через `node server.mjs`.
- **Android (опционально)**: WebView-приложение, которое поднимает сервер через
  Termux (`RUN_COMMAND` в F-Droid/GitHub-сборке или `termux-url-opener` в
  Play-сборке). Не привязано к конкретному дистрибутиву: поддерживается
  нативный Termux и proot-distro (любой установленный дистрибутив).

## Требования

- Node.js 18+ (для `server.mjs`, `start.sh` и тестов).
- OpenCode CLI в `PATH` (или путь в `OPENCODE_BIN`).
- Для Android-части: Termux (F-Droid/GitHub или Play-сборка), JDK 17 и
  Android SDK только для сборки APK.

## Быстрый старт

```bash
git clone https://github.com/nymos111/Opencode-Mobile.git
cd Opencode-Mobile

# вариант 1: напрямую
node server.mjs
# открой http://127.0.0.1:4719/

# вариант 2: через скрипт (поднимет сервер в фоне и откроет браузер)
chmod +x start.sh ensure-pad.sh install-termux.sh
./start.sh
```

Или через npm:

```bash
npm start          # node server.mjs
npm test           # встроенные тесты Node
npm run check      # синтаксис JS и bash-скриптов
```

На Windows команды `start.sh` нет — запусти `node server.mjs` (или `npm start`)
и открой `http://127.0.0.1:4719/` в браузере.

При первом запуске сервис OpenCode поднимается автоматически при нажатии
кнопки «Открыть OpenCode». Страницу лаунчера можно установить как приложение
(«Установить приложение» / «Добавить на главный экран»).

## Настройки

| Переменная | По умолчанию | Назначение |
|---|---|---|
| `PAD_PORT` | `4719` | порт HTTP-сервера лаунчера |
| `PAD_HOST` | `127.0.0.1` | адрес прослушивания; `0.0.0.0` — доступ из локальной сети |
| `PAD_DIR` | текущая папка | рабочая папка OpenCode |
| `OPENCODE_BIN` | `opencode` | путь к бинарнику OpenCode |
| `OPENCODE_STATE_FILE` | `~/.local/state/opencode/service.json` | путь к `service.json` сервиса |
| `XDG_STATE_HOME` | `~/.local/state` | базовая папка состояния, если `OPENCODE_STATE_FILE` не задан |
| `PAD_FOREGROUND` | — | `1` — `ensure-pad.sh` держит сервер в переднем плане (для APK/proot) |

Пример:

```bash
PAD_DIR=~/projects/my-app PAD_PORT=4800 OPENCODE_BIN=/usr/local/bin/opencode node server.mjs
```

> **Безопасность.** У лаунчера нет авторизации: любой, кто достучится до порта,
> может запустить сервис и получить ссылку входа. Оставляй `PAD_HOST=127.0.0.1`
> по умолчанию и открывай `0.0.0.0` только в доверенной локальной сети.

## Команды `start.sh`

```bash
./start.sh               # запустить лаунчер в фоне и открыть браузер
./start.sh --once        # без лаунчера: сразу pair и открыть OpenCode
./start.sh --status      # проверить, что лаунчер отвечает
./start.sh --stop        # остановить лаунчер
./start.sh --foreground  # запустить сервер в переднем плане
```

## Termux (нативный режим)

Подходит, если `node` и `opencode` установлены прямо в Termux.

```bash
pkg update && pkg install nodejs
# OpenCode должен быть в PATH (проверь: opencode --version)

cd ~/Opencode-Mobile   # папка с проектом
chmod +x start.sh ensure-pad.sh install-termux.sh
./install-termux.sh          # ярлыки, команда opencode-mobile, хук для APK
# или
./install-termux.sh --boot   # + автозапуск после перезагрузки
```

Установщик создаёт:

- `~/.local/bin/opencode-mobile` и `opencode-pad` (и `$PREFIX/bin/...` в Termux) —
  команды, запускающие `start.sh` (`opencode-pad` оставлена для совместимости);
- `~/.local/bin/opencode-pad-android` — универсальный хук для APK;
- `~/.shortcuts/OpenCode Mobile.sh` — ярлык Termux:Widget (открывает браузер);
- `~/.shortcuts/tasks/opencode-pad.sh` — фоновая задача Termux:Widget;
- `~/bin/termux-url-opener` — обработчик триггера `https://opencode.pad/start`
  из APK (существующий файл сохраняется в `~/.local/bin/termux-url-opener.previous`);
- `~/.termux/boot/opencode-pad.sh` — только с `--boot` (Termux:Boot или
  встроенный boot в Play-сборке).

Для ярлыков нужен виджет Termux:Widget; для автозапуска — Termux:Boot
(в Play-сборке Termux он может быть встроен). После установки добавь виджет
Termux:Widget на рабочий стол.

## Termux + proot-distro

Если OpenCode и Node установлены внутри proot-дистрибутива (например, Ubuntu),
а в Termux их нет:

```bash
# 1. Внутри proot-дистрибутива: клонируй проект, например в /root/opencode-pad
#    и убедись, что там работают node и opencode.

# 2. В Termux (в папке с этим репозиторием):
./install-termux.sh --proot ubuntu --proot-dir /root/opencode-pad
# можно добавить --boot
```

`--proot-dir` — путь к проекту **внутри** дистрибутива (по умолчанию
`/root/opencode-pad`). Хук будет запускать `ensure-pad.sh` через
`proot-distro login <distro> -- bash -lc ...`. Подходит любой дистрибутив,
установленный через `proot-distro` (не только Ubuntu).

## Android APK

APK — тонкая WebView-обёртка над `http://127.0.0.1:4719/`:

1. Открывает страницу лаунчера.
2. Если сервер не отвечает — запускает его через Termux:
   - **Termux из F-Droid/GitHub** — через `RUN_COMMAND` (приложение запросит
     разрешение `com.termux.permission.RUN_COMMAND`);
   - **Termux из Google Play** (новые сборки, где `RUN_COMMAND` вырезан) —
     отправляет ссылку-триггер `https://opencode.pad/start` в
     `TermuxFileReceiverActivity`, срабатывает `~/bin/termux-url-opener`.
3. В обоих случаях вызывается `~/.local/bin/opencode-pad-android`, поэтому APK
   не зависит от того, где лежит проект и в каком окружении запущен OpenCode.
4. Экран ожидания показывает пошаговый лог и кнопки «Запустить», «Обновить»,
   «Открыть Termux», «Скопировать команду», «В браузере». Вывод Termux пишется
   в `~/opencode-pad-run.log`.

**Перед использованием APK** один раз выполни `./install-termux.sh` в Termux
(с `--proot ...`, если используешь proot). Порт APK фиксирован на `4719`
(константы `PAD_URL`/`PING_URL` в `MainActivity.java`).

### Сборка APK

Готовые APK в репозиторий не коммитятся — собери сам:

**Gradle (рекомендуется):**

```bash
cd android
gradle :app:assembleDebug     # или :app:assembleRelease
# результат: app/build/outputs/apk/{debug,release}/
```

Нужны JDK 17 и Android SDK с `platforms;android-34` и `build-tools;34.0.0`.
Тот же билд запускается в GitHub Actions (`.github/workflows/android.yml`) и
выкладывает APK артефактом.

**Без Gradle (лёгкий путь, нужен только JDK + несколько утилит):**

```bash
cd android
./build-apk.sh
# результат: android/OpenCodeMobile-1.4.apk
```

Скрипту нужны `aapt`, `apksigner`, `zipalign`, `zip`, `javac`, `java`,
`keytool` (Debian/Ubuntu: `apt install aapt apksigner zipalign zip openjdk-17-jdk-headless`).
`android.jar` и `d8.jar` он ищет в `android/sdk/`, `ANDROID_HOME`,
`ANDROID_SDK_ROOT`, `~/Android/Sdk`, `/usr/lib/android-sdk`; можно задать явно:

```bash
ANDROID_JAR=/path/android.jar D8_JAR=/path/d8.jar ./build-apk.sh
```

Если `android/debug.keystore` нет, скрипт создаст его сам. В репозиторий
`*.keystore`, `*.jks`, `android/sdk/`, `android/build/` и `*.apk` не попадают
(см. `.gitignore`). Для публикации своего APK замени debug-подпись на
собственный release-keystore (в `app/build.gradle.kts` или через `KEYSTORE=...`).

Иконки для старых Android (API 24–25): `node tools/gen-icons.mjs` в `android/`.

## Структура проекта

```text
.
├── server.mjs              # HTTP-сервер + PWA (без зависимостей)
├── start.sh                # запуск/остановка/статус, открытие браузера
├── ensure-pad.sh           # фоновый запуск сервера (Termux/APK/boot)
├── install-termux.sh       # интеграция с Termux (ярлыки, хук, url-opener)
├── package.json            # npm start / test / check
├── test/server.test.mjs    # smoke-тесты сервера (node --test)
├── android/
│   ├── app/                # MainActivity.java, манифест, ресурсы
│   ├── build-apk.sh        # сборка без Gradle
│   ├── tools/gen-icons.mjs # генерация PNG-иконок
│   └── build.gradle.kts и др. # Gradle-сборка
├── .github/workflows/      # CI: node-тесты и сборка APK
├── .gitignore
└── LICENSE                 # MIT
```

## Если что-то не так

- «Сервис не запустился» → проверь `opencode service status`, `opencode service restart`.
- Не открывается ссылка пары → проверь `opencode pair` вручную.
- Лог лаунчера: `${TMPDIR:-/tmp}/opencode-pad.log`.
- Лог запуска из APK: `~/opencode-pad-run.log`.
- APK не видит хук → перезапусти `./install-termux.sh` и проверь
  `~/.local/bin/opencode-pad-android`.

## Лицензия

MIT — см. [LICENSE](LICENSE).

## English summary

**OpenCode Mobile** is a tiny zero-dependency Node.js PWA launcher for OpenCode.
It serves a local page (default `http://127.0.0.1:4719/`), starts the OpenCode
service if needed, mints a pair link and opens the web UI. It works on Linux,
macOS, Windows (via `node server.mjs`), Termux, and Android via an optional
WebView APK. `./install-termux.sh` sets up Termux shortcuts, a universal
`opencode-pad-android` hook (native Termux or any `proot-distro`), and a
`termux-url-opener` trigger used by the APK. Build the APK with Gradle or
`android/build-apk.sh`; CI builds it automatically. Defaults to loopback only
and has no authentication, so don't expose it to untrusted networks. MIT
licensed.
