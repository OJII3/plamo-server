usage() {
  cat <<'EOF'
Usage: install-systemd-user-unit [OPTIONS]

Options:
  --model <id>          Model id from models.json
  --host <host>         Listen host (default: 127.0.0.1)
  --port <port>         Listen port (default: 8080)
  --threads <n>         CPU threads (default: 3)
  --ctx-size <n>        Context window size
  --parallel <n>        Server slots / parallel requests (default: 1)
  --alias <name>        Reported OpenAI model id
  --model-dir <dir>     Model cache directory
  --memory-high <size>  systemd MemoryHigh (default: 1500M)
  --memory-max <size>   systemd MemoryMax (default: 2G)
  --unit-name <name>    systemd user unit base name (default: plamo-translate)
  --bin-link <path>     Stable symlink (also a GC root) to the package
                        (default: $XDG_DATA_HOME/plamo-server/current)
  --no-start            Write unit and reload daemon without enabling/starting
  -h, --help            Show this help message
EOF
}

main() {
  local default_model
  default_model="$(jq -r '.defaultModel' "$PLAMO_MODELS_JSON")"

  local model="$default_model"
  local host="127.0.0.1"
  local port="8080"
  local threads="3"
  local ctx_size=""
  local parallel="1"
  local alias_name=""
  local model_dir=""
  local memory_high="1500M"
  local memory_max="2G"
  local unit_name="plamo-translate"
  local bin_link="${XDG_DATA_HOME:-$HOME/.local/share}/plamo-server/current"
  local start_service=1

  while [[ $# -gt 0 ]]; do
    case "$1" in
      --model)
        [[ $# -ge 2 ]] || { echo "Missing value for --model" >&2; exit 2; }
        model="$2"
        shift 2
        ;;
      --host)
        [[ $# -ge 2 ]] || { echo "Missing value for --host" >&2; exit 2; }
        host="$2"
        shift 2
        ;;
      --port)
        [[ $# -ge 2 ]] || { echo "Missing value for --port" >&2; exit 2; }
        port="$2"
        shift 2
        ;;
      --threads)
        [[ $# -ge 2 ]] || { echo "Missing value for --threads" >&2; exit 2; }
        threads="$2"
        shift 2
        ;;
      --ctx-size)
        [[ $# -ge 2 ]] || { echo "Missing value for --ctx-size" >&2; exit 2; }
        ctx_size="$2"
        shift 2
        ;;
      --parallel)
        [[ $# -ge 2 ]] || { echo "Missing value for --parallel" >&2; exit 2; }
        parallel="$2"
        shift 2
        ;;
      --alias)
        [[ $# -ge 2 ]] || { echo "Missing value for --alias" >&2; exit 2; }
        alias_name="$2"
        shift 2
        ;;
      --model-dir)
        [[ $# -ge 2 ]] || { echo "Missing value for --model-dir" >&2; exit 2; }
        model_dir="$2"
        shift 2
        ;;
      --memory-high)
        [[ $# -ge 2 ]] || { echo "Missing value for --memory-high" >&2; exit 2; }
        memory_high="$2"
        shift 2
        ;;
      --memory-max)
        [[ $# -ge 2 ]] || { echo "Missing value for --memory-max" >&2; exit 2; }
        memory_max="$2"
        shift 2
        ;;
      --unit-name)
        [[ $# -ge 2 ]] || { echo "Missing value for --unit-name" >&2; exit 2; }
        unit_name="$2"
        shift 2
        ;;
      --bin-link)
        [[ $# -ge 2 ]] || { echo "Missing value for --bin-link" >&2; exit 2; }
        bin_link="$2"
        shift 2
        ;;
      --no-start)
        start_service=0
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
  done

  local fetch_args=(--model "$model" --fetch-only)
  if [[ -n "$model_dir" ]]; then
    fetch_args+=(--model-dir "$model_dir")
  fi
  "$PLAMO_SERVER_BIN" "${fetch_args[@]}" >/dev/null

  # systemd の ExecStart に /nix/store の生パスを書くと、そのパスが GC された
  # 時点で 203/EXEC になり二度と起動しなくなる。GC ルートも兼ねる安定パスを
  # 作ってそこ経由で起動する。
  mkdir -p "$(dirname "$bin_link")"
  if command -v nix-store >/dev/null 2>&1; then
    nix-store --add-root "$bin_link" --indirect --realise "$PLAMO_SERVER_BIN" >/dev/null
  else
    ln -sfn "$PLAMO_SERVER_BIN" "$bin_link"
  fi
  local server_bin="$bin_link/bin/plamo-translate-server"

  local exec_cmd
  exec_cmd="$server_bin --model $(printf '%q' "$model") --host $(printf '%q' "$host") --port $(printf '%q' "$port") --threads $(printf '%q' "$threads") --parallel $(printf '%q' "$parallel")"
  if [[ -n "$ctx_size" ]]; then
    exec_cmd="$exec_cmd --ctx-size $(printf '%q' "$ctx_size")"
  fi
  if [[ -n "$alias_name" ]]; then
    exec_cmd="$exec_cmd --alias $(printf '%q' "$alias_name")"
  fi
  if [[ -n "$model_dir" ]]; then
    exec_cmd="$exec_cmd --model-dir $(printf '%q' "$model_dir")"
  fi

  local unit_dir="${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user"
  local unit_path="$unit_dir/${unit_name}.service"
  mkdir -p "$unit_dir"

  cat > "$unit_path" <<EOF
[Unit]
Description=PLaMo 3 Translate local OpenAI-compatible server
Wants=network-online.target
After=network-online.target
StartLimitIntervalSec=60
StartLimitBurst=5

[Service]
Type=simple
ExecStart=${exec_cmd}
Nice=10
MemoryHigh=${memory_high}
MemoryMax=${memory_max}
Restart=on-failure
RestartSec=5s
KillSignal=SIGTERM
TimeoutStopSec=30s

[Install]
WantedBy=default.target
EOF

  systemctl --user daemon-reload
  if [[ "$start_service" -eq 1 ]]; then
    systemctl --user enable "$unit_name.service"
    systemctl --user restart "$unit_name.service"
  fi
  printf 'Installed %s\n' "$unit_path"
}

main "$@"
