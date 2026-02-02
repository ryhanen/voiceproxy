# PAI Voice Proxy — Technical Architecture

![Architecture Header](./architecture-header.png)

## System Overview

The Voice Proxy is a **translation layer** between PAI's voice notification system and any external TTS service. It occupies the same port (8888) that all PAI hooks and agents already target, requiring zero changes to upstream PAI code.

```
                          ~/.claude/VoiceProxy/
                         ┌─────────────────────┐
PAI Hooks ──┐            │                     │           ┌──────────────┐
PAI Agents ─┼─ :8888 ──►│   Voice Proxy        ├──────────►│  TTS Service │
pai.ts ─────┘   POST     │   (Bun HTTP Server)  │   POST    │  (External)  │
                         │                     │           └──────────────┘
                         └────────┬────────────┘
                                  │
                         ┌────────▼────────────┐
                         │  logs/forwards.jsonl │
                         └─────────────────────┘
```

### Design Principle: Zero Upstream Modification

The proxy exists entirely in `~/.claude/VoiceProxy/`, separate from the PAI skill tree (`~/.claude/skills/`). PAI updates never conflict because no PAI files are touched. The proxy intercepts at the network level — it simply occupies the port PAI expects.

---

## Component Architecture

```mermaid
graph TB
    subgraph "PAI System (upstream, unmodified)"
        H[Hooks<br/>FormatReminder, etc.] -->|curl POST :8888| P[Port 8888]
        A[Agents<br/>pai.ts, Algorithm] -->|curl POST :8888| P
    end

    subgraph "Voice Proxy (this system)"
        P --> R[Router]
        R -->|POST /notify<br/>POST /pai<br/>POST /notify/personality| NH[Notify Handler]
        R -->|GET /health| HH[Health Handler]
        R -->|GET /config| CH[Config Handler]
        R -->|POST /config/reload| CR[Config Reload]

        NH --> RL{Rate<br/>Limited?}
        RL -->|Yes| R429[429 Response]
        RL -->|No| VE{voice_enabled<br/>== false?}
        VE -->|Yes| SK[Skip + Log]
        VE -->|No| TP[Translation Pipeline]
        TP --> FW[Forward to Target]
        FW --> LG[Log Entry]
    end

    subgraph "External"
        FW -->|POST| TTS[TTS Service]
    end

    style P fill:#3B82F6,stroke:#1E3A8A,color:#fff
    style TP fill:#1E3A8A,stroke:#3B82F6,color:#fff
    style TTS fill:#059669,stroke:#047857,color:#fff
```

---

## Request Lifecycle

Every notification request follows this exact path through the server:

```mermaid
sequenceDiagram
    participant C as PAI Caller
    participant S as Voice Proxy
    participant T as TTS Service
    participant L as Log File

    C->>S: POST /notify {message, ...}

    Note over S: 1. CORS check
    Note over S: 2. Rate limit check (10/60s per IP)

    alt Rate limited
        S-->>C: 429 Rate Limited
    end

    Note over S: 3. Parse JSON body

    alt Invalid JSON
        S-->>C: 400 Invalid JSON
    end

    Note over S: 4. Check voice_enabled flag

    alt voice_enabled === false
        S->>L: Log (skipped: true)
        S-->>C: 200 {action: "skipped"}
    end

    Note over S: 5. Resolve language priority
    Note over S: 6. Translate payload (mode)

    S->>T: POST {message, language, source}
    T-->>S: 200 OK (or error)

    S->>L: Log (full entry)
    S-->>C: 200 {action: "forwarded", target_status: 200}

    Note over S: Always 200 to PAI caller<br/>regardless of TTS result
```

### The Always-200 Contract

The proxy **always returns HTTP 200** to PAI callers, even when:
- The TTS target returns an error (4xx, 5xx)
- The TTS target is unreachable
- The request times out

**Rationale:** PAI hooks execute as part of the Algorithm pipeline. A TTS failure should never break Algorithm execution. The response body includes `target_status` and `error` fields for observability, but the HTTP status is always 200. Errors are logged to `forwards.jsonl` for debugging.

---

## Translation Pipeline

The translation pipeline converts PAI's notification payload into the format expected by the target TTS service.

### Incoming Payload (from PAI)

```typescript
interface PAINotifyPayload {
  message: string;              // Required: the text to speak
  title?: string;               // Optional: notification title
  voice_enabled?: boolean;      // Optional: false = skip forwarding
  voice_id?: string;            // Optional: ElevenLabs voice ID (legacy)
  voice_settings?: {            // Optional: ElevenLabs settings (legacy)
    stability?: number;
    similarity_boost?: number;
    style?: number;
    speed?: number;
    use_speaker_boost?: boolean;
  };
  volume?: number;              // Optional: volume level
  language?: string;            // Optional: per-message language override
}
```

### Language Resolution

Language is resolved with a three-tier priority:

```mermaid
graph LR
    QP["Query param<br/>?language=fi-FI"] -->|highest| R[Resolved Language]
    PF["Payload field<br/>payload.language"] -->|medium| R
    CD["Config default<br/>config.default_language"] -->|lowest| R

    style QP fill:#1E3A8A,stroke:#3B82F6,color:#fff
    style PF fill:#2563EB,stroke:#3B82F6,color:#fff
    style CD fill:#3B82F6,stroke:#93C5FD,color:#fff
    style R fill:#059669,stroke:#047857,color:#fff
```

Implementation (`server-proxy.ts:198`):
```typescript
const language = languageOverride ?? payload.language ?? config.default_language;
```

### Translation Modes

```mermaid
graph TD
    M{config.mode} -->|"default"| D["Output:<br/>{message, language, source}"]
    M -->|"mapped"| MAP["Apply field_mappings[]<br/>with transforms"]
    M -->|"passthrough"| PT["Forward PAI payload as-is"]

    MAP --> T1["passthrough: copy value"]
    MAP --> T2["static:value: set constant"]
    MAP --> T3["template:{field} text: interpolate"]

    style M fill:#1E3A8A,stroke:#3B82F6,color:#fff
    style D fill:#059669,stroke:#047857,color:#fff
    style MAP fill:#2563EB,stroke:#3B82F6,color:#fff
    style PT fill:#3B82F6,stroke:#93C5FD,color:#fff
```

#### Mode: `default`

The standard PAI preset. Maps directly to the expected TTS contract:

| PAI Field | Output Field | Source |
|-----------|-------------|--------|
| `message` | `message` | Direct passthrough |
| *(resolved)* | `language` | Language priority chain |
| *(config)* | `source` | `config.default_source` |

```
Input:  { "message": "Entering the Observe phase", "voice_id": "abc" }
Output: { "message": "Entering the Observe phase", "language": "en-US", "source": "PAI" }
```

Extra fields (`voice_id`, `voice_settings`, `volume`, `title`) are intentionally dropped — they're ElevenLabs-specific artifacts from the original VoiceServer that have no meaning in the translated payload.

#### Mode: `mapped`

Configurable field-by-field mapping with three transform types:

| Transform | Syntax | Behavior |
|-----------|--------|----------|
| `passthrough` | `"passthrough"` | Copy source value to target path |
| `static` | `"static:VALUE"` | Set a constant string |
| `template` | `"template:{field} text"` | Interpolate payload fields into a template |

Field paths support dot-notation for nested objects (e.g., `voice_settings.stability`).

#### Mode: `passthrough`

Forwards the raw PAI payload with no transformation. Useful when the target service already understands PAI's format.

---

## Configuration System

### Schema

```typescript
interface ProxyConfig {
  version: number;                        // Config schema version
  target_url: string;                     // TTS service endpoint
  target_method: string;                  // HTTP method (default: POST)
  target_headers: Record<string, string>; // Extra headers (auth tokens, etc.)
  default_language: string;               // BCP 47 language code (e.g., "en-US")
  default_source: string;                 // Source identifier in outgoing payload
  mode: "default" | "mapped" | "passthrough";
  field_mappings?: FieldMapping[];        // Only used in "mapped" mode
  timeout_ms: number;                     // Target request timeout
  local_logging: boolean;                 // Enable/disable JSONL logging
  port: number;                           // Listen port (default: 8888)
}
```

### Hot Reload

Configuration can be reloaded without restarting the server via `POST /config/reload`. The server re-reads `proxy-config.json` from disk and replaces the in-memory config object. This is atomic — requests in-flight use the old config; new requests use the new config.

```mermaid
sequenceDiagram
    participant U as User
    participant S as Voice Proxy
    participant F as proxy-config.json

    U->>F: Edit config file
    U->>S: POST /config/reload
    S->>F: readFileSync()
    F-->>S: New config JSON
    S->>S: Replace config object
    S-->>U: 200 {status: ok, config: {...}}
```

### Security: Config Redaction

The `/config` endpoint and reload response redact sensitive values:
- `target_url` truncated to 30 chars + `...REDACTED`
- Headers matching `/auth|token|key|secret/i` replaced with `***REDACTED***`

---

## Rate Limiting

**Strategy:** Sliding window, 10 requests per 60 seconds per IP address.

```typescript
// In-memory Map<IP, timestamp[]>
const rateLimitMap = new Map<string, number[]>();
```

**Algorithm:**
1. Get all timestamps for the IP
2. Filter to those within the last 60 seconds
3. If count >= 10, reject with 429
4. Otherwise, add current timestamp and proceed

**IP Resolution:** `X-Forwarded-For` header (first entry) > `server.requestIP()` > `"unknown"`

**Scope:** Only POST requests are rate-limited. GET endpoints (`/health`, `/config`) are unrestricted.

**Note:** The rate limit map is in-memory and resets on server restart. This is acceptable because:
- The proxy runs locally (not internet-facing)
- The primary concern is runaway loops, not DDoS
- 10 req/60s matches the original VoiceServer's limits

---

## Logging System

### Format: JSONL

Each forward (or skip) is logged as a single JSON line to `logs/forwards.jsonl`:

```typescript
interface LogEntry {
  ts: string;                              // ISO 8601 timestamp
  endpoint: string;                        // "/notify", "/pai", "/notify/personality"
  incoming: Record<string, unknown>;       // Raw PAI payload
  outgoing: Record<string, unknown> | null; // Translated payload (null if skipped)
  target_url: string;                      // Where it was forwarded
  target_status: number | null;            // TTS response status (null if skipped/error)
  target_body: string | null;              // TTS response body
  duration_ms: number;                     // Total handling time
  error: string | null;                    // Error message if forward failed
  skipped: boolean;                        // True if voice_enabled=false
}
```

### Design Decisions

- **JSONL over SQLite**: Append-only, no dependencies, trivially parseable with `jq`
- **Sync writes** (`appendFileSync`): Guarantees log integrity. Acceptable because TTS notifications are low-frequency (max ~10/minute during active Algorithm execution)
- **Fail-silent**: Logging errors are caught and swallowed — logging must never break the proxy
- **Includes both incoming and outgoing**: Enables debugging translation issues by comparing what PAI sent vs. what TTS received

---

## Endpoint Reference

| Endpoint | Method | Purpose | Auth | Rate Limited |
|----------|--------|---------|------|-------------|
| `/notify` | POST | Primary notification endpoint | None | Yes (10/60s) |
| `/pai` | POST | Alias for /notify (compatibility) | None | Yes |
| `/notify/personality` | POST | Alias for /notify (used by pai.ts) | None | Yes |
| `/health` | GET | Server status + stats | None | No |
| `/config` | GET | Current config (redacted) | None | No |
| `/config/reload` | POST | Hot-reload from disk | None | Yes |

### Health Response Schema

```json
{
  "voice_system": "proxy",
  "status": "running",
  "version": "1.0.0",
  "mode": "default",
  "target_url_prefix": "https://example.com/api/web...",
  "stats": {
    "started_at": "2026-02-02T14:00:00.000Z",
    "requests": 42,
    "forwards": 38,
    "skipped": 3,
    "errors": 1,
    "last_forward": {
      "ts": "2026-02-02T14:05:00.000Z",
      "status": 200,
      "error": null
    }
  },
  "uptime_s": 300
}
```

The `voice_system: "proxy"` field distinguishes this server from the original ElevenLabs VoiceServer (which returns `voice_system: "elevenlabs"` or similar), enabling automated detection of which server is active.

---

## Process Management

### Lifecycle

```mermaid
stateDiagram-v2
    [*] --> Stopped
    Stopped --> Starting: start-proxy.sh
    Starting --> HealthCheck: nohup bun server-proxy.ts
    HealthCheck --> Running: /health returns 200
    HealthCheck --> Failed: /health timeout
    Running --> Stopped: stop-proxy.sh
    Running --> Stopped: switch-server.sh original
    Failed --> Stopped: Check logs/proxy.log

    state Running {
        [*] --> Serving
        Serving --> ConfigReload: POST /config/reload
        ConfigReload --> Serving
    }
```

### PID Management

- PID file: `.proxy.pid` (in VoiceProxy directory)
- `start-proxy.sh`: Kills port 8888 occupant, starts with nohup, writes PID, health checks
- `stop-proxy.sh`: Reads PID, sends SIGTERM, waits 1s, SIGKILL if needed, cleans up port
- `switch-server.sh`: Orchestrates stop + start of either proxy or original VoiceServer

### Server Switch

The `switch-server.sh` script enables toggling between the proxy and the original ElevenLabs VoiceServer:

```
switch-server.sh proxy     →  Stop all :8888 → Start Voice Proxy
switch-server.sh original  →  Stop all :8888 → Start VoiceServer/server.ts
```

Both servers occupy port 8888 — only one can run at a time.

---

## File Structure

```
~/.claude/VoiceProxy/
├── server-proxy.ts           # Bun HTTP proxy server (main)
├── proxy-config.json         # Active configuration
├── proxy-config.example.json # Template for other users
├── start-proxy.sh            # Start script (nohup + PID)
├── stop-proxy.sh             # Stop script (graceful + force)
├── switch-server.sh          # Toggle proxy ↔ original VoiceServer
├── USAGE.md                  # User-facing quick start
├── ARCHITECTURE.md           # This file
├── architecture-header.png   # Header image
├── .proxy.pid                # Runtime: PID of running server
└── logs/
    ├── proxy.log             # Server stdout/stderr
    └── forwards.jsonl        # Structured forward log
```

---

## Integration Points with PAI

The proxy receives notifications from these PAI components:

| Source | Endpoint Used | When |
|--------|--------------|------|
| Algorithm phase hooks | `/notify` | Each phase transition (OBSERVE, THINK, etc.) |
| pai.ts personality | `/notify/personality` | Session startup greeting |
| FormatReminder hook | `/notify` | Algorithm entry announcement |
| Custom agents | `/pai` or `/notify` | Agent-specific notifications |

All sources use the same `curl -s -X POST http://localhost:8888/notify` pattern defined in the Algorithm format template.

---

## Technology Stack

| Component | Technology | Why |
|-----------|-----------|-----|
| Runtime | Bun | Fast startup, native TypeScript, built-in HTTP server |
| HTTP Server | `Bun.serve()` | Zero dependencies, handles all routing inline |
| Config | JSON file + `readFileSync` | Simple, hot-reloadable, no database needed |
| Logging | JSONL + `appendFileSync` | Append-only, `jq`-compatible, no rotation needed |
| Process Mgmt | nohup + PID files | Standard Unix, no systemd dependency (WSL2 compatible) |
| HTTP Client | `fetch()` (built-in) | Standard API, AbortController for timeouts |
