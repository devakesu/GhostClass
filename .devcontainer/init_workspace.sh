#!/usr/bin/env bash
set -e

# shellcheck source=/dev/null
source /usr/local/bin/dev-init-common.sh
echo "🚀 Running GhostClass Dev Workspace Initialization..."

TARGET_DIR="${WORKSPACE_DIR:-${containerWorkspaceFolder:-/workspaces/GhostClass}}"
[ ! -d "$TARGET_DIR" ] && [ -d "/workspaces/GhostClass" ] && TARGET_DIR="/workspaces/GhostClass"

dev_init_common "$TARGET_DIR" \
    "/home/vscode/.pub-cache" \
    "/home/vscode/.gradle" \
    "/home/vscode/.npm" \
    "/home/vscode/.cache/pip" \
    "/home/vscode/.cache/uv" \
    "/home/vscode/.cache/ms-playwright" \
    "/home/vscode/.android" \
    "$TARGET_DIR/mobile/.dart_tool" \
    "$TARGET_DIR/mobile/build"

# --- 5. GIT SAFE DIRECTORY & PUSH/FETCH DEFAULTS ---
git config --global --add safe.directory "$TARGET_DIR" 2>/dev/null || true
git config --global --add safe.directory /workspaces/GhostClass 2>/dev/null || true
git config --global push.autoSetupRemote true 2>/dev/null || true
git config --global fetch.prune true 2>/dev/null || true

if [ -f "$TARGET_DIR/package.json" ] && [ -f "$TARGET_DIR/package-lock.json" ]; then
    echo "📦 Synchronizing Node/NPM dependencies..."
    (cd "$TARGET_DIR" && npm ci --legacy-peer-deps)
fi

if [ -f "$TARGET_DIR/workers/package.json" ] && [ -f "$TARGET_DIR/workers/package-lock.json" ]; then
    echo "📦 Synchronizing Workers dependencies..."
    (cd "$TARGET_DIR/workers" && npm ci) 2>/dev/null || true
fi

if [ -d "$TARGET_DIR/mobile" ] && command -v flutter >/dev/null 2>&1; then
    echo "🐦 Synchronizing Flutter packages..."
    (cd "$TARGET_DIR/mobile" && flutter pub get)
fi

dev_sync_extensions \
    "dbaeumer.vscode-eslint" \
    "esbenp.prettier-vscode" \
    "bradlc.vscode-tailwindcss" \
    "dsznajder.es7-react-js-snippets" \
    "formulahendry.auto-rename-tag" \
    "christian-kohler.path-intellisense" \
    "christian-kohler.npm-intellisense" \
    "davidanson.vscode-markdownlint" \
    "oderwat.indent-rainbow" \
    "usernamehw.errorlens" \
    "meezilla.json" \
    "ms-vscode.vscode-typescript-next" \
    "Dart-Code.flutter" \
    "Dart-Code.dart-code" \
    "vscjava.vscode-gradle" \
    "cweijan.vscode-database-client2" \
    "ms-playwright.playwright" \
    "google.google-antigravity" \
    "github.vscode-github-actions" \
    "openai.chatgpt" \
    "Anthropic.claude-code" \
    "mkhl.direnv"

dev_write_mcp_configs '{
  "supabase": {"serverUrl": "https://mcp.supabase.com/mcp", "url": "https://mcp.supabase.com/mcp", "type": "http"},
  "dart": {"command": "dart", "args": ["mcp-server"]}
}'

if ! grep -q 'adb_forward_bridge.py' "$HOME/.bashrc" 2>/dev/null; then
    cat << 'EOF' >> "$HOME/.bashrc"
if [[ -n "${ADB_SERVER_SOCKET:-}" ]] && [ -f /workspaces/GhostClass/scripts/adb_forward_bridge.py ] && ! pgrep -f "adb_forward_bridge.py" >/dev/null 2>&1; then
    nohup python3 /workspaces/GhostClass/scripts/adb_forward_bridge.py >/tmp/adb_forward_bridge.log 2>&1 &
fi
EOF
fi

if [[ -n "${ADB_SERVER_SOCKET:-}" ]] && [ -f "$TARGET_DIR/scripts/adb_forward_bridge.py" ] && ! pgrep -f "adb_forward_bridge.py" >/dev/null 2>&1; then
    nohup python3 "$TARGET_DIR/scripts/adb_forward_bridge.py" >/tmp/adb_forward_bridge.log 2>&1 &
fi

echo "🎯 GhostClass Dev Workspace Setup Complete!"
