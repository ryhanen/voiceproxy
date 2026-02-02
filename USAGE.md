# PAI Voice Proxy

A configurable proxy that sits on port 8888 (where all PAI callers point) and forwards voice notifications to your TTS service. Zero upstream PAI files modified.

```
PAI hooks/agents → localhost:8888 → Voice Proxy → Your TTS service
```

## Quick Start

```bash
# Start the proxy
bash ~/.claude/VoiceProxy/start-proxy.sh

# Verify it's running
curl http://localhost:8888/health

# Send a test notification
curl -X POST http://localhost:8888/notify \
  -H "Content-Type: application/json" \
  -d '{"message": "Hello from PAI"}'
```

## Scripts

| Script | Purpose |
|--------|---------|
| `start-proxy.sh` | Start the proxy server (kills existing port 8888 process) |
| `stop-proxy.sh` | Stop the proxy server |
| `switch-server.sh proxy` | Switch to proxy mode |
| `switch-server.sh original` | Switch to original ElevenLabs VoiceServer |

## Endpoints

| Method | Path | Description |
|--------|------|-------------|
| POST | `/notify` | Forward notification to TTS |
| POST | `/pai` | Same as /notify (compatibility) |
| POST | `/notify/personality` | Same as /notify (used by pai.ts) |
| GET | `/health` | Proxy status, stats, last forward result |
| GET | `/config` | Current config (secrets redacted) |
| POST | `/config/reload` | Hot-reload config without restart |

## Configuration

Edit `proxy-config.json`:

| Field | Description |
|-------|-------------|
| `target_url` | URL of your TTS service |
| `target_method` | HTTP method (default: POST) |
| `target_headers` | Extra headers to send to target |
| `default_language` | Language code (e.g., "en-US", "fi-FI") |
| `default_source` | Source identifier sent to TTS |
| `mode` | Translation mode (see below) |
| `timeout_ms` | Target request timeout |
| `local_logging` | Log forwards to `logs/forwards.jsonl` |
| `port` | Listen port (default: 8888) |

### Translation Modes

**`default`** — Standard PAI preset:
```json
{ "message": "<message>", "language": "en-US", "source": "PAI" }
```

**`mapped`** — Custom field mappings with transforms:
```json
{
  "mode": "mapped",
  "field_mappings": [
    { "from": "message", "to": "text", "transform": "passthrough" },
    { "from": "", "to": "source", "transform": "static:PAI" },
    { "from": "", "to": "desc", "transform": "template:{title} - {message}" }
  ]
}
```

**`passthrough`** — Forward the PAI payload as-is.

### Language Override

Priority (highest to lowest):
1. Query parameter: `POST /notify?language=en-US`
2. Payload field: `{ "message": "...", "language": "sv-SE" }`
3. Config default: `default_language` in proxy-config.json

### Hot Reload

Change config without restarting:
```bash
# Edit config
vim ~/.claude/VoiceProxy/proxy-config.json

# Reload
curl -X POST http://localhost:8888/config/reload
```

## Logs

When `local_logging` is enabled, all forwards are logged to `logs/forwards.jsonl` (one JSON object per line):

```bash
# Recent forwards
tail -5 ~/.claude/VoiceProxy/logs/forwards.jsonl | jq .

# Errors only
cat ~/.claude/VoiceProxy/logs/forwards.jsonl | jq 'select(.error != null)'
```

## Incoming Payload

What PAI hooks send (all fields optional except `message`):

```json
{
  "message": "Entering the Observe phase",
  "title": "Phase Announcement",
  "voice_enabled": true,
  "voice_id": "...",
  "volume": 0.8,
  "language": "en-US"
}
```

If `voice_enabled` is `false`, the proxy skips forwarding and returns 200.

## For Other PAI Users

1. Copy `proxy-config.example.json` to `proxy-config.json`
2. Set your `target_url` to your TTS endpoint
3. Choose a `mode` (`passthrough` is simplest to start)
4. Run `start-proxy.sh`
