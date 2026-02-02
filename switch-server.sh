#!/usr/bin/env bash
# Switch between Voice Proxy and original ElevenLabs VoiceServer
# Usage: ./switch-server.sh proxy|original
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
VOICE_SERVER_DIR="$HOME/.claude/skills/PAI/VoiceServer"

usage() {
  echo "Usage: $0 <proxy|original>"
  echo ""
  echo "  proxy     Start the Voice Proxy (forwards to your TTS service)"
  echo "  original  Start the original ElevenLabs VoiceServer"
  echo ""
  echo "Both listen on port 8888. Switching stops the current server first."
  exit 1
}

[ $# -eq 1 ] || usage

stop_all() {
  echo "[switch] Stopping any server on port 8888..."
  # Stop proxy if running
  if [ -f "$DIR/.proxy.pid" ]; then
    bash "$DIR/stop-proxy.sh"
  fi
  # Kill anything else on port 8888
  if lsof -ti:8888 &>/dev/null; then
    kill $(lsof -ti:8888) 2>/dev/null || true
    sleep 1
  fi
}

case "$1" in
  proxy)
    stop_all
    echo "[switch] Starting Voice Proxy..."
    bash "$DIR/start-proxy.sh"
    ;;
  original)
    stop_all
    echo "[switch] Starting original VoiceServer..."
    if [ -f "$VOICE_SERVER_DIR/server.ts" ]; then
      cd "$VOICE_SERVER_DIR"
      nohup bun run server.ts >> "$DIR/logs/original-server.log" 2>&1 &
      sleep 2
      if curl -sf http://localhost:8888/health > /dev/null 2>&1; then
        echo "[switch] ✓ Original VoiceServer running on port 8888"
      else
        echo "[switch] ✗ Original VoiceServer failed to start"
        exit 1
      fi
    else
      echo "[switch] ✗ Original VoiceServer not found at $VOICE_SERVER_DIR/server.ts"
      exit 1
    fi
    ;;
  *)
    usage
    ;;
esac
