#!/usr/bin/env bash
# Устанавливает интеграцию OpenCode Mobile в Termux:
#   - ярлык Termux:Widget (открывает лаунчер в браузере);
#   - фоновую задачу Termux:Widget (поднимает сервер без браузера);
#   - команды `opencode-mobile` и `opencode-pad` в ~/.local/bin;
#   - универсальный хук ~/.local/bin/opencode-pad-android для APK;
#   - обработчик ~/bin/termux-url-opener для триггера из APK;
#   - по желанию автозапуск сервера при загрузке (--boot).
#
# Использование:
#   ./install-termux.sh                     # нативный Termux (node + opencode в нём)
#   ./install-termux.sh --boot              # + автозапуск при загрузке
#   ./install-termux.sh --proot ubuntu --proot-dir /root/opencode-pad
#   ./install-termux.sh --proot ubuntu --proot-dir /root/opencode-pad --boot
#
# Для --proot предполагается, что проект уже склонирован внутри proot-дистрибутива
# по пути --proot-dir (по умолчанию /root/opencode-pad), а в Termux установлены
# proot-distro и этот дистрибутив.
set -euo pipefail

script_dir() {
  local src="$1" dir link
  while [ -L "$src" ]; do
    dir="$(cd -P "$(dirname "$src")" && pwd)"
    link="$(readlink "$src")"
    case "$link" in
      /*) src="$link" ;;
      *) src="$dir/$link" ;;
    esac
  done
  cd -P "$(dirname "$src")" && pwd
}

DIR="$(script_dir "${BASH_SOURCE[0]}")"
HOME_DIR="${HOME:?HOME не задан}"
SHORTCUTS="$HOME_DIR/.shortcuts"
TASKS="$SHORTCUTS/tasks"
BIN_DIR="$HOME_DIR/.local/bin"
BOOT_DIR="$HOME_DIR/.termux/boot"
TERMUX_URL_BIN="$HOME_DIR/bin"

BOOT=0
PROOT_DISTRO=""
PROOT_DIR=""
PROOT_DIR_SET=0

usage() {
  cat <<'EOF'
Устанавливает интеграцию OpenCode Mobile в Termux:
  - ярлык Termux:Widget (открывает лаунчер в браузере);
  - фоновую задачу Termux:Widget (поднимает сервер без браузера);
  - команды `opencode-mobile` и `opencode-pad` в ~/.local/bin;
  - универсальный хук ~/.local/bin/opencode-pad-android для APK;
  - обработчик ~/bin/termux-url-opener для триггера из APK;
  - по желанию автозапуск сервера при загрузке (--boot).

Использование:
  ./install-termux.sh
  ./install-termux.sh --boot
  ./install-termux.sh --proot ubuntu --proot-dir /root/opencode-pad
  ./install-termux.sh --proot ubuntu --proot-dir /root/opencode-pad --boot
EOF
}

die() { echo "Ошибка: $*" >&2; exit 1; }
quote() { printf '%q' "$1"; }
have() { command -v "$1" >/dev/null 2>&1; }

is_termux() {
  local p="${PREFIX:-}"
  [ "$p" != "${p#*com.termux}" ] || [ -n "${TERMUX_VERSION:-}" ]
}

while [ $# -gt 0 ]; do
  case "$1" in
    --boot) BOOT=1 ;;
    --proot)
      [ $# -ge 2 ] || die "--proot требует имя дистрибутива"
      PROOT_DISTRO="$2"
      shift
      ;;
    --proot-dir)
      [ $# -ge 2 ] || die "--proot-dir требует путь"
      PROOT_DIR="$2"
      PROOT_DIR_SET=1
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) die "неизвестный аргумент: $1 (см. --help)" ;;
  esac
  shift
done

if [ -n "$PROOT_DIR" ] && [ -z "$PROOT_DISTRO" ]; then
  die "--proot-dir используется только вместе с --proot"
fi
if [ -n "$PROOT_DISTRO" ]; then
  PROOT_DIR="${PROOT_DIR:-/root/opencode-pad}"
  echo "Режим proot: дистрибутив «$PROOT_DISTRO», проект внутри него: $PROOT_DIR"
fi

if [ ! -d /data/data/com.termux/files/usr ]; then
  echo "Предупреждение: это не Termux. Скрипт всё равно создаст файлы в $HOME_DIR." >&2
fi

chmod +x "$DIR/start.sh" "$DIR/ensure-pad.sh" 2>/dev/null || true

mkdir -p "$SHORTCUTS" "$TASKS" "$BIN_DIR" "$TERMUX_URL_BIN"

# shebang для скриптов, которые Termux запускает напрямую (без proot)
if [ -n "${PREFIX:-}" ] && [ -x "$PREFIX/bin/bash" ]; then
  TERMUX_BASH="$PREFIX/bin/bash"
elif [ -x /data/data/com.termux/files/usr/bin/bash ]; then
  TERMUX_BASH=/data/data/com.termux/files/usr/bin/bash
else
  TERMUX_BASH="/usr/bin/env bash"
fi

# APK запускает команды в Termux через RUN_COMMAND — для этого Termux требует
# allow-external-apps=true в ~/.termux/termux.properties. Включаем идемпотентно.
ensure_termux_properties() {
  is_termux || return 0
  local props_dir="$HOME_DIR/.termux"
  local props="$props_dir/termux.properties"
  local backup="$props_dir/termux.properties.pre-opencode-mobile"
  mkdir -p "$props_dir"
  if [ -f "$props" ] && grep -qE '^[[:space:]]*allow-external-apps[[:space:]]*=' "$props"; then
    if grep -qE '^[[:space:]]*allow-external-apps[[:space:]]*=[[:space:]]*true[[:space:]]*$' "$props"; then
      echo "✓ Termux: allow-external-apps уже включён"
      return 0
    fi
    [ -f "$backup" ] || cp "$props" "$backup" 2>/dev/null || true
    sed -i -E 's|^[[:space:]]*allow-external-apps[[:space:]]*=.*|allow-external-apps=true|' "$props"
  else
    if [ -f "$props" ] && [ -s "$props" ] && [ "$(tail -c 1 "$props" 2>/dev/null | wc -l)" -eq 0 ]; then
      printf '\n' >>"$props"
    fi
    printf 'allow-external-apps=true\n' >>"$props"
  fi
  if have termux-reload-settings; then termux-reload-settings >/dev/null 2>&1 || true; fi
  echo "✓ Termux: allow-external-apps=true (автозапуск из APK)"
}
ensure_termux_properties

# ---------- Ярлык Termux:Widget (открывает браузер) ----------
{
  printf '#!%s\n' "$TERMUX_BASH"
  printf '# Ярлык OpenCode Mobile (создан install-termux.sh)\n'
  if [ -n "$PROOT_DISTRO" ]; then
    printf 'exec "$HOME/.local/bin/opencode-mobile"\n'
  else
    printf 'exec %s/start.sh\n' "$(quote "$DIR")"
  fi
} >"$SHORTCUTS/OpenCode Mobile.sh"
chmod +x "$SHORTCUTS/OpenCode Mobile.sh"
echo "✓ Ярлык: $SHORTCUTS/OpenCode Mobile.sh"
OLD_SHORTCUT="$SHORTCUTS/OpenCode Pad.sh"
if [ -f "$OLD_SHORTCUT" ] && grep -q 'создан install-termux.sh' "$OLD_SHORTCUT" 2>/dev/null; then
  rm -f "$OLD_SHORTCUT"
fi

# ---------- Фоновая задача Termux:Widget (без браузера) ----------
{
  printf '#!%s\n' "$TERMUX_BASH"
  printf '# Фоновый запуск сервера OpenCode Mobile (создан install-termux.sh)\n'
  if [ -n "$PROOT_DISTRO" ]; then
    printf 'exec "$HOME/.local/bin/opencode-pad-android"\n'
  else
    printf 'exec %s/ensure-pad.sh\n' "$(quote "$DIR")"
  fi
} >"$TASKS/opencode-pad.sh"
chmod +x "$TASKS/opencode-pad.sh"
echo "✓ Фоновая задача: $TASKS/opencode-pad.sh"

# ---------- Команды opencode-mobile и opencode-pad ----------
# В proot-режиме это обёртки: из Termux они поднимают сервер через хук в proot
# и открывают браузер. Симлинк на /root/... из Termux не работал бы.
write_proot_wrapper() {
  local target="$1"
  rm -f "$target"
  {
    printf '#!%s\n' "$TERMUX_BASH"
    printf '# OpenCode Mobile (proot «%s», создан install-termux.sh)\n' "$PROOT_DISTRO"
    printf 'set -euo pipefail\n'
    printf 'export HOME="${HOME:-/data/data/com.termux/files/home}"\n'
    printf 'export PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"\n'
    printf 'export PATH="$PREFIX/bin:$HOME/.local/bin:$PATH"\n'
    printf 'PORT="${PAD_PORT:-4719}"\n'
    printf 'URL="http://127.0.0.1:${PORT}/"\n'
    printf 'LOG="${TMPDIR:-/tmp}/opencode-pad.log"\n'
    printf 'up() { curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/api/info" 2>/dev/null | grep -qF %s; }\n' "$(quote "\"app\":\"$PROOT_DIR\"")"
    printf 'if ! up; then\n'
    printf '  HOOK="$HOME/.local/bin/opencode-pad-android"\n'
    printf '  if [ ! -x "$HOOK" ]; then echo "Хук не найден: $HOOK (перезапусти install-termux.sh)" >&2; exit 1; fi\n'
    printf '  nohup "$HOOK" >>"$LOG" 2>&1 </dev/null &\n'
    printf '  for _ in $(seq 1 160); do up && break; sleep 0.25; done\n'
    printf 'fi\n'
    printf 'if up; then\n'
    printf '  if command -v termux-open-url >/dev/null 2>&1; then termux-open-url "$URL" >/dev/null 2>&1 || true; fi\n'
    printf '  echo "OpenCode Mobile: $URL"\n'
    printf '  echo "Сервер работает в фоне; не закрывай сессию Termux, пока он нужен."\n'
    printf 'else\n'
    printf '  echo "OpenCode Mobile не запустился. Лог: $LOG" >&2\n'
    printf '  exit 1\n'
    printf 'fi\n'
  } >"$target"
  chmod +x "$target"
}

install_cmd() {
  local target_dir="$1"
  local name
  for name in opencode-mobile opencode-pad; do
    if [ -n "$PROOT_DISTRO" ]; then
      write_proot_wrapper "$target_dir/$name"
    else
      ln -sf "$DIR/start.sh" "$target_dir/$name"
    fi
  done
}

install_cmd "$BIN_DIR"
TERMUX_BIN_DIR="${PREFIX:-}/bin"
if [ -n "${PREFIX:-}" ] && [ -d "$TERMUX_BIN_DIR" ] && [ -w "$TERMUX_BIN_DIR" ]; then
  install_cmd "$TERMUX_BIN_DIR"
  echo "✓ Команды: opencode-mobile, opencode-pad ($TERMUX_BIN_DIR/)"
else
  echo "✓ Команды: opencode-mobile, opencode-pad ($BIN_DIR/)"
  case ":${PATH:-}:" in
    *":$BIN_DIR:"*) ;;
    *) echo "  (добавь $BIN_DIR в PATH, если команда не находится)" ;;
  esac
fi
if [ -n "$PROOT_DISTRO" ]; then
  echo "  → команды запускают лаунчер внутри proot «$PROOT_DISTRO»: $PROOT_DIR"
fi

# ---------- Универсальный хук для APK ----------
# APK вызывает только этот файл, поэтому ему всё равно, где установлен проект:
# в самом Termux, в proot-дистрибутиве или в другом месте.
HOOK="$BIN_DIR/opencode-pad-android"
{
  printf '#!%s\n' "$TERMUX_BASH"
  printf '# Managed by OpenCode Mobile install-termux.sh\n'
  printf 'export PATH="%s/bin:$HOME/.local/bin:$PATH"\n' "${PREFIX:-/data/data/com.termux/files/usr}"
  printf 'export PAD_PORT="${PAD_PORT:-4719}"\n'
  printf 'export PAD_FOREGROUND=1\n'
  if [ -n "$PROOT_DISTRO" ]; then
    printf 'if ! command -v proot-distro >/dev/null 2>&1; then\n'
    printf '  echo "proot-distro не найден. Установи: pkg install proot-distro" >&2\n'
    printf '  exit 127\n'
    printf 'fi\n'
    printf 'exec proot-distro login %s -- env PAD_PORT="${PAD_PORT:-4719}" PAD_FOREGROUND=1 bash -lc %s _ %s\n' \
      "$(quote "$PROOT_DISTRO")" \
      "'cd \"\$1\" && exec \"\$1/ensure-pad.sh\"'" \
      "$(quote "$PROOT_DIR")"
  else
    printf 'cd %s || exit 1\n' "$(quote "$DIR")"
    printf 'exec %s/ensure-pad.sh\n' "$(quote "$DIR")"
  fi
} >"$HOOK"
chmod +x "$HOOK"
echo "✓ Хук для APK: $HOOK"
if [ -n "$PROOT_DISTRO" ]; then
  echo "  → запускает ensure-pad.sh внутри proot «$PROOT_DISTRO»: $PROOT_DIR"
else
  echo "  → запускает ensure-pad.sh напрямую в Termux: $DIR"
fi

# ---------- termux-url-opener для триггера https://opencode.pad/start ----------
URL_OPENER="$TERMUX_URL_BIN/termux-url-opener"
PREV_OPENER="$BIN_DIR/termux-url-opener.previous"
PREV_REF=""
if [ -f "$URL_OPENER" ] && ! grep -q 'Managed by OpenCode Mobile' "$URL_OPENER" 2>/dev/null; then
  cp "$URL_OPENER" "$PREV_OPENER"
  chmod +x "$PREV_OPENER" 2>/dev/null || true
  PREV_REF="$PREV_OPENER"
  echo "✓ Прежний termux-url-opener сохранён: $PREV_OPENER"
elif [ -f "$PREV_OPENER" ]; then
  PREV_REF="$PREV_OPENER"
fi
{
  printf '#!%s\n' "$TERMUX_BASH"
  printf '# Managed by OpenCode Mobile install-termux.sh\n'
  printf 'HOOK="$HOME/.local/bin/opencode-pad-android"\n'
  printf 'RUN_LOG="$HOME/opencode-pad-run.log"\n'
  printf 'APP_COMPONENT="${PAD_APP_COMPONENT:-ai.opencode.pad/.MainActivity}"\n'
  printf 'case "${1:-}" in\n'
  printf '  https://opencode.pad/start*)\n'
  printf '    mkdir -p "$HOME"\n'
  printf '    echo "=== $(date) start (url trigger) ===" >>"$RUN_LOG"\n'
  printf '    nohup "$HOOK" >>"$RUN_LOG" 2>&1 </dev/null &\n'
  printf '    # Вернуть пользователя в приложение, если система разрешает.\n'
  printf '    ( sleep 1; command -v am >/dev/null 2>&1 && am start -n "$APP_COMPONENT" >/dev/null 2>&1 || true ) >/dev/null 2>&1 &\n'
  printf '    exit 0\n'
  printf '    ;;\n'
  printf 'esac\n'
  if [ -n "$PREV_REF" ]; then
    printf 'if [ -x %s ]; then exec %s "$@"; fi\n' "$(quote "$PREV_REF")" "$(quote "$PREV_REF")"
  fi
  printf 'exit 0\n'
} >"$URL_OPENER"
chmod +x "$URL_OPENER"
echo "✓ Обработчик ссылок: $URL_OPENER"

# ---------- Автозапуск при загрузке ----------
if [ "$BOOT" = "1" ]; then
  mkdir -p "$BOOT_DIR"
  BOOT_SCRIPT="$BOOT_DIR/opencode-pad.sh"
  {
    printf '#!%s\n' "$TERMUX_BASH"
    printf '# Автозапуск OpenCode Mobile после перезагрузки (Termux:Boot или встроенный boot Play-сборки).\n'
    printf 'termux-wake-lock >/dev/null 2>&1 || true\n'
    printf 'nohup "$HOME/.local/bin/opencode-pad-android" >>"$HOME/opencode-pad-run.log" 2>&1 </dev/null &\n'
  } >"$BOOT_SCRIPT"
  chmod +x "$BOOT_SCRIPT"
  echo "✓ Автозапуск: $BOOT_SCRIPT"
fi

echo
echo "Готово. Дальше:"
if [ -n "$PROOT_DISTRO" ]; then
  echo "  0. Проверка:        proot-distro login $(quote "$PROOT_DISTRO") -- $(quote "$PROOT_DIR/start.sh") --doctor"
else
  echo "  0. Проверка:        ./start.sh --doctor"
fi
echo "  1. Запусти сервер:  opencode-mobile  (или $BIN_DIR/opencode-mobile)"
echo "  2. Открой в браузере: http://127.0.0.1:4719/"
echo "  3. В меню браузера выбери «Установить приложение» / «На главный экран»."
if [ "$BOOT" != "1" ]; then
  echo "  Автозапуск после перезагрузки: ./install-termux.sh --boot"
fi
