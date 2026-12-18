#!/usr/bin/env bash
# Фоновый запуск pad-сервера без открытия браузера.
# Используется Android-обёрткой (Termux RUN_COMMAND / termux-url-opener),
# boot-скриптом и виджетом Termux. Работает в Termux, proot-дистрибутиве
# и обычном Linux/macOS, если доступны node и opencode.

set -uo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${PAD_PORT:-4719}"
LOG="${TMPDIR:-/tmp}/opencode-pad.log"
PIDFILE="${TMPDIR:-/tmp}/opencode-pad.pid"

file_size() {
  if [ -f "$1" ]; then
    wc -c <"$1" 2>/dev/null | tr -d '[:space:]'
  else
    echo 0
  fi
}

# В Termux RUN_COMMAND может запускать с урезанным PATH.
# Внутри proot/Ubuntu ничего не подменяем — там свои node и opencode.
TERMUX_PREFIX="${PREFIX:-/data/data/com.termux/files/usr}"
if [ ! -x /usr/bin/node ] && [ -d "$TERMUX_PREFIX/bin" ]; then
  export PATH="$TERMUX_PREFIX/bin:${HOME:-/data/data/com.termux/files/home}/.local/bin:$PATH"
fi

is_up() {
  if command -v curl >/dev/null 2>&1; then
    curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/api/info" >/dev/null 2>&1
  elif command -v node >/dev/null 2>&1; then
    node -e "fetch('http://127.0.0.1:${PORT}/api/info').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1
  else
    return 1
  fi
}

# Уже работает?
is_up && exit 0

# PAD_FOREGROUND=1: держим процесс в переднем плане, чтобы proot-сессия
# (с --kill-on-exit) не убила сервер. Так лаунчер запускает APK через Termux.
if [ "${PAD_FOREGROUND:-0}" = "1" ]; then
  if command -v node >/dev/null 2>&1; then
    cd "$DIR" || exit 1
    exec node "$DIR/server.mjs"
  fi
  opencode service start >/dev/null 2>&1 || true
  exit 1
fi

if command -v node >/dev/null 2>&1; then
  # Не даём логу расти бесконечно.
  if [ "$(file_size "$LOG")" -gt 1048576 ] 2>/dev/null; then
    tail -c 262144 "$LOG" >"$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" || true
  fi
  cd "$DIR" || exit 1
  nohup node "$DIR/server.mjs" >>"$LOG" 2>&1 </dev/null &
  echo $! >"$PIDFILE"
  exit 0
fi

# Node нет — хотя бы поднимаем сервис OpenCode (APK покажет подсказку).
opencode service start >/dev/null 2>&1 || true
exit 1
