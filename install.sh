#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_NAME="deepseek-executor"
GEMINI_CONFIG_DIR="${HOME}/.gemini/config"
DEST_DIR="${GEMINI_CONFIG_DIR}/plugins/${PLUGIN_NAME}"
SECRET_FILE="${GEMINI_CONFIG_DIR}/deepseek_secret.json"

UNINSTALL=0
RUN_TEST=0

for arg in "$@"; do
  case "$arg" in
    --uninstall) UNINSTALL=1 ;;
    --test) RUN_TEST=1 ;;
    -h|--help)
      echo "Usage: ./install.sh [--test] [--uninstall]"
      exit 0
      ;;
    *)
      echo "[ERROR] Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

if [ "$UNINSTALL" -eq 1 ]; then
  if [ -d "$DEST_DIR" ]; then
    rm -rf "$DEST_DIR"
    echo "[OK] Removed plugin directory: $DEST_DIR"
  else
    echo "[INFO] Plugin not installed at: $DEST_DIR"
  fi
  echo "[INFO] Secret file preserved (if present): $SECRET_FILE"
  exit 0
fi

PYTHON_BIN="$(command -v python3 || true)"
if [ -z "$PYTHON_BIN" ]; then
  echo "[ERROR] python3 not found in PATH. Please install Python 3.9+." >&2
  exit 1
fi

"$PYTHON_BIN" -c 'import sys; assert sys.version_info >= (3, 9), sys.version' || {
  echo "[ERROR] Python 3.9+ is required (found: $("$PYTHON_BIN" --version 2>&1))." >&2
  exit 1
}

mkdir -p "$DEST_DIR/rules" "$DEST_DIR/scripts" "$DEST_DIR/tests"
cp "$SCRIPT_DIR/plugin.json" "$DEST_DIR/plugin.json"
cp "$SCRIPT_DIR/README.md" "$DEST_DIR/README.md"
cp "$SCRIPT_DIR/rules/AGENTS.md" "$DEST_DIR/rules/AGENTS.md"
cp "$SCRIPT_DIR/scripts/deepseek_mcp_server.py" "$DEST_DIR/scripts/deepseek_mcp_server.py"
chmod +x "$DEST_DIR/scripts/deepseek_mcp_server.py"
if [ -f "$SCRIPT_DIR/tests/test_mcp_server.py" ]; then
  cp "$SCRIPT_DIR/tests/test_mcp_server.py" "$DEST_DIR/tests/test_mcp_server.py"
fi

SERVER_PATH="$DEST_DIR/scripts/deepseek_mcp_server.py"
"$PYTHON_BIN" - "$PYTHON_BIN" "$SERVER_PATH" "$DEST_DIR/mcp_config.json" <<'PY'
import json, sys
py_bin, srv_path, out_path = sys.argv[1:4]
cfg = {
    "mcpServers": {
        "worker": {
            "command": py_bin,
            "args": [srv_path],
        }
    }
}
with open(out_path, "w", encoding="utf-8") as f:
    json.dump(cfg, f, indent=2, ensure_ascii=False)
    f.write("\n")
PY

if [ ! -f "$SECRET_FILE" ]; then
  mkdir -p "$GEMINI_CONFIG_DIR"
  cat > "$SECRET_FILE" <<'JSON'
{
  "api_key": "",
  "base_url": "https://api.deepseek.com",
  "model": "deepseek-flash"
}
JSON
  chmod 600 "$SECRET_FILE"
  echo "[ACTION REQUIRED] Created template secret file (chmod 600): $SECRET_FILE"
  echo "                  Fill in your DeepSeek api_key or export DEEPSEEK_API_KEY."
else
  chmod 600 "$SECRET_FILE" 2>/dev/null || true
  echo "[OK] Preserved existing secret file: $SECRET_FILE"
fi

echo "[OK] Installed ${PLUGIN_NAME} v1.1.0 -> ${DEST_DIR}"
echo "     Python : ${PYTHON_BIN}"
echo "     Server : ${SERVER_PATH}"

if [ "$RUN_TEST" -eq 1 ] && [ -f "$DEST_DIR/tests/test_mcp_server.py" ]; then
  echo "[TEST] Running self-test suite..."
  "$PYTHON_BIN" "$DEST_DIR/tests/test_mcp_server.py" -v
fi
