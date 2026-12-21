#!/usr/bin/env bash
# OpenCode Mobile launcher.
#   ./start.sh          start the pad server (background) and open it
#   ./start.sh --once   skip the server: pair and open OpenCode directly
#   ./start.sh --doctor check Node.js, OpenCode v2, service and pad server
#   ./start.sh --stop   stop the pad server
#   ./start.sh --status show whether the pad server is up
#   ./start.sh --foreground  run server in foreground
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
PORT="${PAD_PORT:-4719}"
HOST="${PAD_HOST:-127.0.0.1}"
URL="http://127.0.0.1:${PORT}/"
LOG="${TMPDIR:-/tmp}/opencode-pad.log"
PIDFILE="${TMPDIR:-/tmp}/opencode-pad.pid"
BIN="${OPENCODE_BIN:-opencode}"

have() { command -v "$1" >/dev/null 2>&1; }

path_exists() {
  case "$1" in
    */*) [ -x "$1" ] ;;
    *) have "$1" ;;
  esac
}

bin_version() {
  "$1" --version 2>&1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -n1 || true
}

bin_compatible() {
  "$1" service --help 2>&1 | grep -qiE 'service[[:space:]]+<subcommand>|Manage the background server'
}

resolve_bin() {
  if [ -n "${OPENCODE_BIN:-}" ]; then
    BIN="$OPENCODE_BIN"
    return
  fi
  local c cand first=""
  for c in opencode "$HOME/.opencode/bin/opencode" "$HOME/.local/bin/opencode" "/usr/local/bin/opencode"; do
    if [ "$c" = "opencode" ]; then
      have opencode || continue
      cand="$(command -v opencode)"
    else
      path_exists "$c" || continue
      cand="$c"
    fi
    [ -n "$first" ] || first="$cand"
    if bin_compatible "$cand"; then
      BIN="$cand"
      return
    fi
  done
  BIN="${first:-opencode}"
}

bin_exists() { path_exists "$BIN"; }

cli_version() {
  bin_version "$BIN"
}

cli_compatible() {
  bin_compatible "$BIN"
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

# ---------- Pad server identity / status ----------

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

# PID наших pad-серверов из этого checkout, слушающих именно нужный порт.
# Несколько экземпляров на разных портах (например, рабочий 4719 и тестовый)
# не должны убивать друг друга.
find_pad_pids_on_port() {
  local want_dir="$1" want_port="$2" p pid cwd cmd port env
  case "$want_port" in ''|*[!0-9]*) return 0 ;; esac
  for p in /proc/[0-9]*; do
    pid="${p#/proc/}"
    [ "$pid" = "$$" ] && continue
    cwd="$(readlink "$p/cwd" 2>/dev/null || true)"
    [ "$cwd" = "$want_dir" ] || continue
    cmd="$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null || true)"
    case "$cmd" in *server.mjs*) ;; *) continue ;; esac
    env="$(tr '\0' '\n' <"$p/environ" 2>/dev/null || true)"
    port="$(printf '%s\n' "$env" | sed -n 's/^PAD_PORT=//p' | head -n1)"
    [ -n "$port" ] || port="$(printf '%s\n' "$env" | sed -n 's/^PORT=//p' | head -n1)"
    [ -n "$port" ] || port=4719
    [ "$port" = "$want_port" ] || continue
    printf '%s\n' "$pid"
  done
}

# "up" means: our pad server from this exact checkout is answering.
is_up() {
  local info app
  info="$(pad_info)"
  [ -n "$info" ] || return 1
  printf '%s' "$info" | grep -qE '"name"[[:space:]]*:[[:space:]]*"opencode-mobile"' || return 1
  app="$(json_field "$info" app)"
  [ -n "$app" ] && [ "$app" = "$DIR" ]
}

doctor() {
  local ok=0 v st other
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
  if is_up; then
    echo "✓ Pad-сервер работает: $URL"
  elif pad_alive; then
    other="$(json_field "$(pad_info)" dir)"
    echo "⚠ На порту ${PORT} отвечает другой pad-сервер (папка: ${other:-неизвестно})"
    echo "  Запусти ./start.sh --stop или ./start.sh — он будет заменён на этот экземпляр."
    ok=1
  else
    echo "• Pad-сервер не запущен"
  fi
  if bin_exists && cli_compatible; then
    st="$("$BIN" service status 2>&1 | head -n1 || true)"
    case "$st" in
      *http*|*running*|*pid*) echo "✓ Сервис OpenCode: $st" ;;
      *) echo "• Сервис OpenCode не запущен${st:+ ($st)}" ;;
    esac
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

wait_up() {
  for _ in $(seq 1 60); do
    is_up && return 0
    sleep 0.25
  done
  return 1
}

wait_down() {
  for _ in $(seq 1 40); do
    pad_alive || return 0
    sleep 0.1
  done
  return 1
}

stop_pad() {
  local pid other
  pid="$(pad_pid || true)"
  if [ -z "$pid" ]; then
    other="$(json_field "$(pad_info)" dir)"
    pid="$(find_pad_pid_by_dir "$other" || true)"
  fi
  if [ -n "$pid" ] && [ "$pid" != "$$" ]; then
    kill "$pid" 2>/dev/null || true
    for _ in $(seq 1 20); do
      kill -0 "$pid" 2>/dev/null || break
      sleep 0.1
    done
    if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null || true; fi
  fi
  if [ -f "$PIDFILE" ]; then
    pid="$(cat "$PIDFILE" 2>/dev/null || true)"
    if [ -n "$pid" ] && [ "$pid" != "$$" ]; then kill "$pid" 2>/dev/null || true; fi
    rm -f "$PIDFILE"
  fi
  local leftover
  for leftover in $(find_pad_pids_on_port "$DIR" "$PORT"); do
    [ -n "$leftover" ] && [ "$leftover" != "$$" ] || continue
    kill "$leftover" 2>/dev/null || true
  done
  wait_down || true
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
    if pad_alive; then
      echo "Pad работает: $URL"
      pad_info; echo
      if ! is_up; then
        echo "⚠ Это другой экземпляр pad-сервера (папка: $(json_field "$(pad_info)" dir))." >&2
        echo "  Запусти ./start.sh --stop или ./start.sh, чтобы заменить его." >&2
      fi
    else
      echo "Pad не запущен."
      exit 1
    fi
    exit 0
    ;;
  --foreground)
    if pad_alive && ! is_up; then
      echo "На порту ${PORT} работает другой pad-сервер — заменяю его."
      stop_pad
    fi
    cd "$DIR" || exit 1
    exec env PAD_PORT="$PORT" PAD_HOST="$HOST" OPENCODE_BIN="$BIN" node "$DIR/server.mjs"
    ;;
esac

if is_up; then
  open_url "$URL"
  echo "Pad уже работает: $URL"
  exit 0
fi

if pad_alive; then
  echo "На порту ${PORT} работает другой pad-сервер ($(json_field "$(pad_info)" dir)) — перезапускаю."
  stop_pad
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
nohup env PAD_PORT="$PORT" PAD_HOST="$HOST" OPENCODE_BIN="$BIN" node "$DIR/server.mjs" >>"$LOG" 2>&1 </dev/null &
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
