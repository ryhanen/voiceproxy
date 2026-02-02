#!/usr/bin/env bash
# Stop the PAI Voice Proxy Server
set -euo pipefail

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PID_FILE="$DIR/.proxy.pid"

if [ -f "$PID_FILE" ]; then
  PID=$(cat "$PID_FILE")
  if kill -0 "$PID" 2>/dev/null; then
    echo "[VoiceProxy] Stopping proxy (PID $PID)..."
    kill "$PID" 2>/dev/null
    sleep 1
    # Force kill if still alive
    if kill -0 "$PID" 2>/dev/null; then
      echo "[VoiceProxy] Force killing (PID $PID)..."
      kill -9 "$PID" 2>/dev/null || true
      sleep 1
    fi
    echo "[VoiceProxy] ✓ Stopped"
  else
    echo "[VoiceProxy] Process $PID not running (stale PID file)"
  fi
  rm -f "$PID_FILE"
else
  echo "[VoiceProxy] No PID file found"
fi

# Clean up anything still on port 8888
if lsof -ti:8888 &>/dev/null; then
  echo "[VoiceProxy] Cleaning up remaining process on port 8888..."
  kill $(lsof -ti:8888) 2>/dev/null || true
  echo "[VoiceProxy] ✓ Port 8888 freed"
fi
