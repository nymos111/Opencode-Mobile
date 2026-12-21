#!/usr/bin/env bash
# Фоновый запуск pad-сервера без открытия браузера.
# Используется Android-обёрткой (Termux RUN_COMMAND / termux-url-opener),
# boot-скриптом и виджетом Termux. Работает в Termux, proot-дистрибутиве
# и обычном Linux/macOS, если доступны node и opencode.

set -uo pipefail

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
PORT="${PAD_PORT:-4719}"
LOG="${TMPDIR:-/tmp}/opencode-pad.log"
PIDFILE="${TMPDIR:-/tmp}/opencode-pad.pid"

have() { command -v "$1" >/dev/null 2>&1; }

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

pad_info() {
  if have curl; then
    curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/api/info" 2>/dev/null || true
  elif have node; then
    node -e "fetch('http://127.0.0.1:${PORT}/api/info').then(r=>r.ok?r.text():'').then(t=>process.stdout.write(t)).catch(()=>{})" 2>/dev/null || true
  fi
}

json_field() {
  local json="$1" key="$2"
  printf '%s' "$json" | sed -n 's/.*"'"$key"'"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1 || true
}

pad_alive() {
  local info
  info="$(pad_info)"
  [ -n "$info" ] || return 1
  printf '%s' "$info" | grep -qE '"name"[[:space:]]*:[[:space:]]*"opencode-mobile"'
}

pad_pid() {
  local info
  info="$(pad_info)"
  [ -n "$info" ] || return 1
  printf '%s' "$info" | sed -n 's/.*"pid"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n1 || true
}

# Наш сервер с этим же путём проекта уже работает?
is_up() {
  local info app
  info="$(pad_info)"
  [ -n "$info" ] || return 1
  printf '%s' "$info" | grep -qE '"name"[[:space:]]*:[[:space:]]*"opencode-mobile"' || return 1
  app="$(json_field "$info" app)"
  [ -n "$app" ] && [ "$app" = "$DIR" ]
}

is_up && exit 0

# Старые версии pad-сервера не отдавали pid в /api/info — ищем процесс
# по рабочей папке из /api/info и имени server.mjs.
find_pad_pid_by_dir() {
  local want="$1" p pid cwd cmd
  [ -n "$want" ] || return 1
  for p in /proc/[0-9]*; do
    pid="${p#/proc/}"
    [ "$pid" = "$$" ] && continue
    cwd="$(readlink "$p/cwd" 2>/dev/null || true)"
    [ "$cwd" = "$want" ] || continue
    cmd="$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null || true)"
    case "$cmd" in
      *server.mjs*) printf '%s' "$pid"; return 0 ;;
    esac
  done
  return 1
}

# Порт занят устаревшим/чужим pad-сервером (например, из нативного Termux без
# OpenCode v2)? Останавливаем его, иначе наш сервер не сможет занять порт.
if pad_alive; then
  pid="$(pad_pid || true)"
  if [ -z "$pid" ]; then
    pid="$(find_pad_pid_by_dir "$(json_field "$(pad_info)" dir)" || true)"
  fi
  if [ -n "$pid" ] && [ "$pid" != "$$" ]; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null || true; fi
  fi
  for _ in $(seq 1 30); do
    pad_alive || break
    sleep 0.1
  done
fi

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
