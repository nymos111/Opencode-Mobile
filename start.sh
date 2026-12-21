#!/usr/bin/env bash
# OpenCode Mobile launcher.
#   ./start.sh          start the pad server (background) and open it
#   ./start.sh --once   skip the server: pair and open OpenCode directly
#   ./start.sh --doctor check Node.js, OpenCode v2, service and pad server
#   ./start.sh --stop   stop the pad server
#   ./start.sh --status show whether the pad server is up
#   ./start.sh --foreground  run server in foreground
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PORT="${PAD_PORT:-4719}"
HOST="${PAD_HOST:-127.0.0.1}"
URL="http://127.0.0.1:${PORT}/"
LOG="${TMPDIR:-/tmp}/opencode-pad.log"
PIDFILE="${TMPDIR:-/tmp}/opencode-pad.pid"
BIN="${OPENCODE_BIN:-opencode}"

have() { command -v "$1" >/dev/null 2>&1; }

resolve_bin() {
  if [ -n "${OPENCODE_BIN:-}" ]; then
    BIN="$OPENCODE_BIN"
  elif have opencode; then
    BIN="$(command -v opencode)"
  elif [ -x "$HOME/.opencode/bin/opencode" ]; then
    BIN="$HOME/.opencode/bin/opencode"
  else
    BIN="opencode"
  fi
}

bin_exists() {
  case "$BIN" in
    */*) [ -x "$BIN" ] ;;
    *) have "$BIN" ;;
  esac
}

cli_version() {
  "$BIN" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true
}

cli_compatible() {
  "$BIN" service --help 2>&1 | grep -qiE 'service[[:space:]]+<subcommand>|Manage the background server'
}

is_termux() {
  local p="${PREFIX:-}"
  [ "$p" != "${p#*com.termux}" ] || [ -n "${TERMUX_VERSION:-}" ]
}

print_cli_hint() {
  local termux_hint=""
  if is_termux; then
    termux_hint="  В Termux официальный OpenCode v2 не ставится нативно — запусти лаунчер внутри proot-дистрибутива (см. README, ./install-termux.sh --proot ...)."
  fi
  if ! bin_exists; then
    echo "⚠ OpenCode CLI не найден (${BIN})." >&2
    echo "  Установи OpenCode v2: curl -fsSL https://opencode.ai/v2/install | bash" >&2
    echo "  (или npm install -g @opencode/cli), либо укажи путь: OPENCODE_BIN=/путь/к/opencode ./start.sh" >&2
  elif ! cli_compatible; then
    local v
    v="$(cli_version)"
    echo "⚠ Найден OpenCode ${v:-неизвестной версии} без команды «service»." >&2
    echo "  Лаунчеру нужен OpenCode v2: curl -fsSL https://opencode.ai/v2/install | bash" >&2
    echo "  (или npm install -g @opencode/cli)." >&2
  else
    return 0
  fi
  if [ -n "$termux_hint" ]; then echo "$termux_hint" >&2; fi
  return 1
}

doctor() {
  local ok=0 v st
  echo "OpenCode Mobile — диагностика"
  echo "Папка: $DIR"
  if have node; then echo "✓ Node.js: $(node --version)"; else echo "✗ Node.js не найден (нужен 18+)"; ok=1; fi
  resolve_bin
  if bin_exists; then
    v="$(cli_version)"
    echo "✓ OpenCode CLI: $BIN${v:+ ($v)}"
    if cli_compatible; then
      echo "✓ Команда service поддерживается (OpenCode v2)"
    else
      echo "✗ OpenCode CLI не поддерживает service/pair (нужен OpenCode v2)"
      print_cli_hint || true
      ok=1
    fi
  else
    echo "✗ OpenCode CLI не найден (${BIN})"
    print_cli_hint || true
    ok=1
  fi
  if is_up; then echo "✓ Pad-сервер работает: $URL"; else echo "• Pad-сервер не запущен"; fi
  if bin_exists && cli_compatible; then
    st="$("$BIN" service status 2>&1 | head -n1 || true)"
    if [ -n "$st" ]; then echo "✓ Сервис OpenCode: $st"; else echo "• Сервис OpenCode не запущен"; fi
  fi
  if [ "$ok" = "0" ]; then echo "Всё готово."; else echo "Есть проблемы — см. подсказки выше."; fi
  return "$ok"
}

open_url() {
  local u="$1"
  if have termux-open-url; then
    termux-open-url "$u" >/dev/null 2>&1 || true
  elif have xdg-open; then
    xdg-open "$u" >/dev/null 2>&1 || true
  elif have open; then
    open "$u" >/dev/null 2>&1 || true
  elif have wslview; then
    wslview "$u" >/dev/null 2>&1 || true
  elif have cmd.exe; then
    cmd.exe /c start "" "$u" >/dev/null 2>&1 || true
  else
    echo "Открой вручную: $u"
  fi
}

file_size() {
  if [ -f "$1" ]; then
    wc -c <"$1" 2>/dev/null | tr -d '[:space:]'
  else
    echo 0
  fi
}

is_up() {
  if have curl; then
    curl -fsS --max-time 2 "http://127.0.0.1:${PORT}/api/info" >/dev/null 2>&1
  else
    node -e "fetch('http://127.0.0.1:${PORT}/api/info').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))" >/dev/null 2>&1
  fi
}

wait_up() {
  for _ in $(seq 1 60); do
    is_up && return 0
    sleep 0.25
  done
  return 1
}

stop_pad() {
  if [ -f "$PIDFILE" ]; then
    kill "$(cat "$PIDFILE")" 2>/dev/null || true
    rm -f "$PIDFILE"
  fi
  if have pkill; then pkill -f "$DIR/server.mjs" 2>/dev/null || true; fi
  echo "Pad остановлен."
}

# Direct mode: no Node needed.
once() {
  resolve_bin
  if ! bin_exists || ! cli_compatible; then
    print_cli_hint || true
    exit 1
  fi
  if ! "$BIN" api get /api/info >/dev/null 2>&1; then
    "$BIN" service start >/dev/null 2>&1 || true
    for _ in $(seq 1 40); do
      "$BIN" api get /api/info >/dev/null 2>&1 && break
      sleep 0.4
    done
  fi
  local link
  link="$("$BIN" pair 2>&1 | grep -oE 'https?://[^[:space:]]+/auth/connect/[A-Za-z0-9_-]+' | head -n1 || true)"
  if [ -z "$link" ]; then
    echo "Не удалось получить ссылку. Проверь: $BIN service status"
    exit 1
  fi
  open_url "$link"
  echo "Открываю: $link"
}

resolve_bin

case "${1:-}" in
  --stop) stop_pad; exit 0 ;;
  --once) once; exit 0 ;;
  --doctor) doctor; exit $? ;;
  --status)
    if is_up; then
      echo "Pad работает: $URL"
      if have curl; then curl -fsS "http://127.0.0.1:${PORT}/api/info"; echo; fi
    else
      echo "Pad не запущен."
      exit 1
    fi
    exit 0
    ;;
  --foreground)
    exec env PAD_PORT="$PORT" PAD_HOST="$HOST" OPENCODE_BIN="$BIN" node "$DIR/server.mjs"
    ;;
esac

if is_up; then
  open_url "$URL"
  echo "Pad уже работает: $URL"
  exit 0
fi

if ! have node; then
  echo "Node.js не найден — запускаю напрямую (без PWA-лаунчера)."
  echo "Для приложения установи: pkg install nodejs"
  once
  exit 0
fi

print_cli_hint || true

if [ "$(file_size "$LOG")" -gt 1048576 ] 2>/dev/null; then
  tail -c 262144 "$LOG" >"$LOG.tmp" 2>/dev/null && mv -f "$LOG.tmp" "$LOG" || true
fi

cd "$DIR"
nohup env PAD_PORT="$PORT" PAD_HOST="$HOST" OPENCODE_BIN="$BIN" node server.mjs >>"$LOG" 2>&1 </dev/null &
echo $! >"$PIDFILE"

if wait_up; then
  open_url "$URL"
  echo "Pad запущен: $URL"
  echo "Лог: $LOG"
else
  echo "Pad не поднялся за 15 секунд. Лог:"
  tail -n 30 "$LOG" 2>/dev/null || true
  exit 1
fi
