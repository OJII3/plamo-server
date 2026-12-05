usage() {
  cat <<'EOF'
Usage: plamo-translate-server [OPTIONS] [-- EXTRA_LLAMA_SERVER_ARGS...]

Options:
  --model <id>        Model id from models.json (env: PLAMO_MODEL)
  --host <host>       Listen host (default: 127.0.0.1, env: PLAMO_HOST)
  --port <port>       Listen port (default: 8080, env: PLAMO_PORT)
  --threads <n>       CPU threads (default: 3, env: PLAMO_THREADS)
  --ctx-size <n>      Context window size (env: PLAMO_CTX_SIZE)
  --parallel <n>      Server slots / parallel requests (default: 1, env: PLAMO_PARALLEL)
  --alias <name>      Reported OpenAI model id (default: model id, env: PLAMO_ALIAS)
  --model-dir <dir>   Model cache directory (env: PLAMO_MODEL_DIR)
  --fetch-only        Download and verify the selected model, then exit
  --list-models       List available models and exit
  -h, --help          Show this help message
EOF
}

list_models() {
  local default_model
  default_model="$(jq -r '.defaultModel' "$PLAMO_MODELS_JSON")"
  jq -r --arg def "$default_model" '
    .models | to_entries[] |
    "\(.key)\t\(.value.source)\t\((.value.sizeBytes / 1048576) | floor) MiB\t\(if .key == $def then "(default)" else "" end)"
  ' "$PLAMO_MODELS_JSON" | awk -F '\t' '{ printf "%-42s %-10s %8s %s\n", $1, $2, $3, $4 }'
}

main() {
  local default_model
  default_model="$(jq -r '.defaultModel' "$PLAMO_MODELS_JSON")"

  local model="${PLAMO_MODEL:-$default_model}"
  local host="${PLAMO_HOST:-127.0.0.1}"
  local port="${PLAMO_PORT:-8080}"
  local threads="${PLAMO_THREADS:-3}"
  local ctx_size="${PLAMO_CTX_SIZE:-}"
  local parallel="${PLAMO_PARALLEL:-1}"
  local alias_name="${PLAMO_ALIAS:-}"
  local model_dir="${PLAMO_MODEL_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/plamo-server/models}"
  local fetch_only=0
  local extra_args=()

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
      --fetch-only)
        fetch_only=1
        shift
        ;;
      --list-models)
        list_models
        exit 0
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      --)
        shift
        extra_args+=("$@")
        break
        ;;
      *)
        echo "Unknown option: $1" >&2
        usage >&2
        exit 2
        ;;
    esac
  done

  if ! jq -e --arg id "$model" '.models[$id] != null' "$PLAMO_MODELS_JSON" >/dev/null; then
    echo "Unknown model: $model" >&2
    echo "Available models:" >&2
    list_models >&2
    exit 1
  fi

  local filename repo rev sha256 size_bytes default_ctx
  filename="$(jq -r --arg id "$model" '.models[$id].filename' "$PLAMO_MODELS_JSON")"
  repo="$(jq -r --arg id "$model" '.models[$id].repo' "$PLAMO_MODELS_JSON")"
  rev="$(jq -r --arg id "$model" '.models[$id].rev' "$PLAMO_MODELS_JSON")"
  sha256="$(jq -r --arg id "$model" '.models[$id].sha256' "$PLAMO_MODELS_JSON")"
  size_bytes="$(jq -r --arg id "$model" '.models[$id].sizeBytes' "$PLAMO_MODELS_JSON")"
  default_ctx="$(jq -r --arg id "$model" '.models[$id].defaultContextWindow' "$PLAMO_MODELS_JSON")"

  ctx_size="${ctx_size:-$default_ctx}"
  alias_name="${alias_name:-$model}"

  mkdir -p "$model_dir"
  local target="$model_dir/$filename"
  local stamp="$model_dir/.$filename.verified"
  local expected_stamp="$sha256 $size_bytes"
  local needs_verify=1

  if [[ -f "$target" && -f "$stamp" ]]; then
    local current_size current_stamp
    current_size="$(wc -c < "$target" | tr -d ' ')"
    current_stamp="$(cat "$stamp")"
    if [[ "$current_size" == "$size_bytes" && "$current_stamp" == "$expected_stamp" ]]; then
      needs_verify=0
    fi
  fi

  if [[ "$needs_verify" -eq 1 ]]; then
    if [[ -f "$target" ]]; then
      local existing_size existing_sha
      existing_size="$(wc -c < "$target" | tr -d ' ')"
      if [[ "$existing_size" == "$size_bytes" ]]; then
        existing_sha="$(sha256sum "$target" | awk '{print $1}')"
        if [[ "$existing_sha" == "$sha256" ]]; then
          printf '%s\n' "$expected_stamp" > "$stamp"
          needs_verify=0
        fi
      fi
    fi
  fi

  if [[ "$needs_verify" -eq 1 ]]; then
    local url="https://huggingface.co/$repo/resolve/$rev/$filename"
    local tmp="$target.tmp.$$"
    trap 'rm -f "$tmp"' EXIT
    echo "Downloading $model from $url ..." >&2
    curl -fL --retry 3 -o "$tmp" "$url"
    local actual_sha
    actual_sha="$(sha256sum "$tmp" | awk '{print $1}')"
    if [[ "$actual_sha" != "$sha256" ]]; then
      echo "SHA-256 mismatch for $filename: expected $sha256, got $actual_sha" >&2
      rm -f "$tmp"
      exit 1
    fi
    mv -f "$tmp" "$target"
    trap - EXIT
    printf '%s\n' "$expected_stamp" > "$stamp"
  fi

  if [[ "$fetch_only" -eq 1 ]]; then
    printf '%s\n' "$target"
    exit 0
  fi

  exec llama-server \
    -m "$target" \
    --chat-template-file "$PLAMO_CHAT_TEMPLATE" \
    --jinja \
    --no-prefill-assistant \
    --host "$host" \
    --port "$port" \
    --alias "$alias_name" \
    -c "$ctx_size" \
    -np "$parallel" \
    -t "$threads" \
    "${extra_args[@]}"
}

main "$@"
