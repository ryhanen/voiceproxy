#!/usr/bin/env bash
# Start the PAI Voice Proxy Server
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PID_FILE="$DIR/.proxy.pid"
LOG_FILE="$DIR/logs/proxy.log"

mkdir -p "$DIR/logs"

# Kill anything on port 8888
if lsof -ti:8888 &>/dev/null; then
  echo "[VoiceProxy] Killing existing process on port 8888..."
  kill $(lsof -ti:8888) 2>/dev/null || true
  sleep 1
fi

# Clean stale PID file
if [ -f "$PID_FILE" ]; then
  OLD_PID=$(cat "$PID_FILE")
  if kill -0 "$OLD_PID" 2>/dev/null; then
    echo "[VoiceProxy] Stopping old proxy (PID $OLD_PID)..."
    kill "$OLD_PID" 2>/dev/null || true
    sleep 1
  fi
  rm -f "$PID_FILE"
fi

echo "[VoiceProxy] Starting proxy server..."
nohup bun run "$DIR/server-proxy.ts" >> "$LOG_FILE" 2>&1 &
echo $! > "$PID_FILE"

# Wait and health check
sleep 2
if curl -sf http://localhost:8888/health > /dev/null 2>&1; then
  PID=$(cat "$PID_FILE")
  echo "[VoiceProxy] ✓ Proxy running (PID $PID, port 8888)"
  curl -s http://localhost:8888/health | jq . 2>/dev/null || curl -s http://localhost:8888/health
else
  echo "[VoiceProxy] ✗ Failed to start — check $LOG_FILE"
  [ -f "$LOG_FILE" ] && tail -20 "$LOG_FILE"
  exit 1
fi
