#!/bin/zsh
set -euo pipefail

HOST_NAME="com.mdbd.collector"
EXTENSION_ID="hbhgmhmnecoamddfbodjcehohbocaalb"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
HOST_SOURCE="$SCRIPT_DIR/mdbd_native_host.py"
CONFIG_DIR="$HOME/Library/Application Support/MdbdCollector"
HOST_PATH="$CONFIG_DIR/mdbd_native_host.py"
DEFAULT_ROOT="$CONFIG_DIR/Instagram Posts/instagram-collection"
LEGACY_ROOT="$HOME/Documents/Mdbd-Xcode/Instagram Posts/instagram-collection"

mkdir -p "$CONFIG_DIR" "$(dirname "$DEFAULT_ROOT")" "$(dirname "$LEGACY_ROOT")"
install -m 755 "$HOST_SOURCE" "$HOST_PATH"
xattr -c "$HOST_PATH" 2>/dev/null || true

if [[ -d "$LEGACY_ROOT" && ! -L "$LEGACY_ROOT" && ! -e "$DEFAULT_ROOT" ]]; then
  mv "$LEGACY_ROOT" "$DEFAULT_ROOT"
fi
mkdir -p "$DEFAULT_ROOT"
if [[ ! -e "$LEGACY_ROOT" && ! -L "$LEGACY_ROOT" ]]; then
  ln -s "$DEFAULT_ROOT" "$LEGACY_ROOT"
fi

/usr/bin/python3 - "$CONFIG_DIR/native-helper.json" "$DEFAULT_ROOT" <<'PY'
import json, pathlib, sys
pathlib.Path(sys.argv[1]).write_text(json.dumps({"root": sys.argv[2]}, indent=2) + "\n")
PY

manifest="$(mktemp)"
trap 'rm -f "$manifest"' EXIT
/usr/bin/python3 - "$manifest" "$HOST_NAME" "$HOST_PATH" "$EXTENSION_ID" <<'PY'
import json, pathlib, sys
path, name, host_path, extension_id = sys.argv[1:]
pathlib.Path(path).write_text(json.dumps({
    "name": name,
    "description": "Prompt-free local writer for Mdbd Instagram Collector",
    "path": host_path,
    "type": "stdio",
    "allowed_origins": [f"chrome-extension://{extension_id}/"],
}, indent=2) + "\n")
PY

targets=(
  "$HOME/Library/Application Support/Google/Chrome/NativeMessagingHosts"
  "$HOME/Library/Application Support/Dia/NativeMessagingHosts"
)
for target in "${targets[@]}"; do
  mkdir -p "$target"
  cp "$manifest" "$target/$HOST_NAME.json"
  chmod 644 "$target/$HOST_NAME.json"
done

echo "Installed $HOST_NAME for Chrome and Dia."
echo "Extension ID: $EXTENSION_ID"
echo "Storage root: $(/usr/bin/python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["root"])' "$CONFIG_DIR/native-helper.json")"
echo "Documents shortcut: $LEGACY_ROOT"
