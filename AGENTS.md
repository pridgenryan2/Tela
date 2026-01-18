# Agents.md — Surge v5-equivalent Android App Technical Plan

> Placement: repository root (same level as `settings.gradle(.kts)`), intended for Android Studio.
> Purpose: single source of truth for architecture, modules, build, conventions, and phased delivery.

---

## 0. Goals & Non-Goals

### Goals (feature parity targets)
Build an Android application providing “Surge v5-equivalent” capabilities in the Android ecosystem:
- System-wide traffic capture via VPN (TUN) using `VpnService`
- Rule-based routing (domain/IP/CIDR/GeoIP) to DIRECT / REJECT / proxy / proxy-groups
- DNS interception + DoH/DoT upstreams, host overrides, caching
- Multiple outbound proxy protocols: HTTP CONNECT, SOCKS5, SOCKS5-TLS, Shadowsocks (AEAD)
- HTTP tooling: rewrite, header/body transforms, local mapping, request/response scripting (JS)
- Optional MITM for HTTPS inspection with local CA generation & install workflow (best-effort; subject to Android trust/pinning limits)
- Inspector UI: session log, per-request details, export

### Non-Goals (explicit)
- Root-only features (iptables-based capture) are not required.
- Guaranteed MITM on all apps is not feasible (pinning + user CA restrictions). Provide best-effort + clear UX.
- Full compatibility with Surge’s exact config syntax is not required; we provide a **Surge-inspired** config model with migration aids.

---

## 1. Architecture Overview

### 1.1 Two-plane architecture
**Data Plane (VPN core):**
- Captures packets from TUN (IPv4/IPv6), manages flows, applies rules, forwards via outbound connectors.
- Must be low-latency, memory-safe, and resilient under load.
- Implemented primarily in native (Rust recommended) for performance.

**Control Plane (Android app):**
- UI, config management, subscription updates, cert workflows, logs visualization, and runtime control.
- Implemented in Kotlin + Jetpack Compose + MVVM.

### 1.2 Primary components
- `VpnService` entrypoint (Android): sets up TUN, starts foreground service, communicates with native core.
- Native core:
  - Packet I/O loop (TUN read/write)
  - Flow/session manager (TCP + UDP)
  - DNS interceptor
  - Rule engine (domain trie + CIDR radix + GeoIP)
  - Proxy connectors + health checks
  - HTTP L7 processing (rewrite/map/script)
  - (Optional) MITM TLS termination

---

## 2. Repository & Module Layout

### 2.1 Gradle modules
```
:app                          # Android UI + service orchestration
:core-api                      # Kotlin interfaces + DTOs shared across app/services
:core-config                   # Config parsing/validation, model, migration helpers
:core-observability            # Logging schema, exporters (HAR-like), redaction
:core-ui                       # Compose components, inspector screens
:core-vpn                      # Kotlin wrapper around native core, VpnService plumbing
:native-core                   # Rust/C++ source, built via CMake/NDK + JNI
:test-fixtures                 # Sample configs, pcaps, golden logs
```

### 2.2 Native build strategy
Preferred: **Rust** (cargo) + `cbindgen`/JNI + NDK toolchain
- Build outputs per ABI: `arm64-v8a`, `armeabi-v7a`, `x86_64` (optional)
- Gradle task integrates `cargo ndk` (or equivalent) and copies `.so` into `jniLibs/`

Fallback: C++ (NDK) with CMake if Rust integration is blocked.

---

## 3. Data Plane Design (VPN Core)

### 3.1 VpnService & TUN
- Use `VpnService.Builder()`:
  - Set MTU (start 1500; tune later)
  - Add routes `0.0.0.0/0` and `::/0` for full tunnel
  - Configure DNS servers to local DNS interceptor
  - Per-app include/exclude rules via `addAllowedApplication` / `addDisallowedApplication`
- Run as **Foreground Service** with persistent notification.
- Support Always-on VPN and “Block without VPN” where user enables.

### 3.2 Packet processing pipeline
**Input:** raw IP packets from TUN  
**Steps:**
1. Parse IPv4/IPv6 header; extract 5-tuple and protocol.
2. Lookup or create flow in `FlowTable`.
3. For TCP:
   - Use a userspace approach:
     - Option A: embed `lwIP`/smoltcp-like TCP stack (complex)
     - Option B (recommended): **tun2socks architecture**:
       - Convert TUN packets into socket-level streams.
       - Implement “socksifier” that creates local TCP sockets to upstream connectors.
4. For UDP:
   - Special-case DNS (53) → DNS module.
   - For other UDP, support:
     - Direct UDP relay (best-effort)
     - Proxy UDP if connector supports (SOCKS5 UDP associate; Shadowsocks UDP)
     - QUIC handling controls: allow / block UDP/443 to force TCP fallback (configurable)

### 3.3 Flow/session model
- `FlowKey = (src_ip, src_port, dst_ip, dst_port, proto, uid/appId)`
- State:
  - `created_at`, `last_activity`, `bytes_in/out`, `policy_id`, `tags`
- Timeouts:
  - TCP idle timeout default 5m; UDP 30s; configurable.
- Limits:
  - Max concurrent flows; LRU eviction policy with metrics.

---

## 4. Rule Engine

### 4.1 Rule types (MVP)
- DOMAIN / DOMAIN-SUFFIX / DOMAIN-KEYWORD / DOMAIN-REGEX
- IP-CIDR / IP-CIDR6
- GEOIP (MMDB)
- DST-PORT / SRC-PORT (optional)
- PROCESS-NAME / APP-ID (Android UID mapping) (optional)
- MATCH (default)

### 4.2 Precedence
1. Explicit reject rules (fast path)
2. App-scoped rules (if enabled)
3. Domain rules (hostname from SNI/HTTP Host/DNS mapping)
4. IP/CIDR rules
5. GEOIP
6. MATCH

### 4.3 Data structures
- Domain:
  - suffix trie for DOMAIN-SUFFIX
  - keyword scan (Aho–Corasick optional)
  - regex compiled with limits (avoid catastrophic backtracking)
- CIDR:
  - radix tree / Patricia trie for v4/v6
- GEOIP:
  - memory-mapped MMDB reader (native) with caching

### 4.4 Outputs
Rule evaluation returns:
- `Action`: DIRECT | PROXY | PROXY_GROUP | REJECT | DNS_ONLY | MITM_ONLY
- `PolicyRef`: proxy id or group id
- `Flags`: `log_level`, `mitm`, `rewrite_profile`, `script_profile`

---

## 5. DNS Subsystem

### 5.1 Interception
- Intercept UDP/53 (and optionally TCP/53).
- Provide local resolver with:
  - Cache (positive + negative TTL)
  - Host overrides
  - Split DNS per rules or per domain sets

### 5.2 Upstreams
- Plain DNS (UDP/TCP)
- DoH (HTTP/2 preferred; fallback HTTP/1.1)
- DoT (TLS)
- Parallel query strategy (optional): query multiple upstreams, take first valid.

### 5.3 “Fake-IP” mode (optional)
- Maintain fake-IP pool (e.g., 198.18.0.0/16) and map domain → fake IP.
- Enables IP-based routing for domain-only rules when apps bypass DNS inspection.
- Requires consistent mapping and cleanup TTLs.

---

## 6. Proxy & Outbound Connectors

### 6.1 Supported connector types
- DIRECT: raw socket connect using `java.net.Socket` or native sockets with Android network binding
- HTTP CONNECT:
  - Basic auth, proxy TLS, SNI, ALPN
- SOCKS5:
  - TCP and UDP associate where possible
- SOCKS5-TLS:
  - Wrap SOCKS handshake in TLS to proxy
- Shadowsocks:
  - AEAD ciphers; TCP and UDP

### 6.2 Proxy groups (policy groups)
- Types:
  - `select` (manual)
  - `url-test` (latency test URL)
  - `fallback` (first alive)
  - `load-balance` (consistent hash/sticky)
- Health checks:
  - Periodic probe jobs (native timers)
  - Track failure rate, RTT, last success
- Circuit breaker:
  - Mark endpoint unhealthy after N failures; cool-down.

---

## 7. HTTP Processing Layer (Rewrite / Map / Script)

### 7.1 HTTP parsing
- Streaming parser to avoid buffering large bodies by default.
- Body buffering is opt-in based on rule/script needs.
- Enforce:
  - Max header size (e.g., 64KB)
  - Max body buffered (configurable; default 1MB)
  - Timeouts for upstream read/write

### 7.2 Rewrite & Map
- URL rewrite: regex on full URL; replace; redirect; reject
- Header rewrite: add/set/remove
- Local mapping:
  - map URL → local asset/file content (with mime type)
- Response filtering: status codes, mime filters

### 7.3 Scripting
- Embed JS runtime (QuickJS preferred).
- Hooks:
  - `onRequest(ctx)` → can modify method/url/headers/body
  - `onResponse(ctx)` → can modify headers/body/status
- APIs exposed:
  - `ctx.fetch(url, opts)` for upstream fetch (rate-limited)
  - `ctx.log()`
  - `ctx.storage.get/set` (scoped key-value)
- Security limits:
  - Execution timeout (e.g., 50ms default; configurable)
  - Memory cap
  - Restricted networking unless allowed
- Deterministic behavior:
  - Scripts run with explicit profiles, not globally.

---

## 8. MITM (TLS Decryption) — Optional & Best-Effort

### 8.1 CA generation & storage
- Generate local root CA (RSA/ECDSA).
- Store CA private key securely:
  - Prefer Android Keystore-backed key material where possible.
  - Else encrypt-at-rest with user-provided passphrase (optional).

### 8.2 Installation flow
- UI wizard:
  - Generate CA
  - Export/install user certificate via system intent
  - Verify by hitting a known test endpoint in app
- Clear warnings:
  - Some apps ignore user-installed CAs.
  - Certificate pinning may break interception.
  - Provide per-domain allowlist to reduce risk.

### 8.3 TLS termination
- On CONNECT/HTTPS flows:
  - Detect SNI
  - Generate leaf cert signed by root
  - Terminate TLS locally; re-initiate TLS upstream
- Protocol support:
  - HTTP/1.1 and HTTP/2 ALPN (as feasible)
  - No guaranteed HTTP/3 decryption; offer QUIC block toggle.

---

## 9. Control Plane (Android App)

### 9.1 UI (Compose)
Screens:
- Home: VPN toggle, active policy, quick actions (pause, global modes)
- Policies: proxy list, groups, selection, health
- Rules: enabled profiles, rule search, counters
- DNS: upstreams, cache, host overrides
- Scripts/Rewrites: enable/disable, per-profile
- MITM: CA status, allowlist, test
- Inspector:
  - Live sessions list with filters
  - Detail view: request/response headers, body viewer, timing, policy chosen
- Settings: battery mode, app include/exclude, export/import, diagnostics

### 9.2 Service orchestration
- `VpnForegroundService` controls lifecycle.
- `CoreController` (Kotlin) sends commands to native core:
  - start/stop
  - load config
  - update policy selection
  - toggle MITM/scripts
  - query stats

### 9.3 IPC pattern
- In-process JNI calls for performance.
- Expose an event stream:
  - Native → Kotlin via callback + ring buffer
  - Use Kotlin `Flow` to drive UI
- Ensure backpressure:
  - Cap event queue; drop low-priority logs when overloaded.

---

## 10. Config System

### 10.1 Config model
Canonical internal representation:
- `General`: mode, log level, mtu, ipv6, quic policy, etc.
- `DNS`: upstreams, doh/dot, hosts, fake-ip, cache settings
- `Proxies`: typed endpoints
- `Groups`: policy groups
- `Rules`: ordered ruleset with actions
- `Rewrite`: rewrite profiles
- `Script`: script profiles
- `MITM`: allowlist/denylist, enabled flag

### 10.2 Parsing & validation
- Parse text config into AST → validate → compile.
- Produce actionable errors with line/column pointers.
- Support remote profiles:
  - HTTP(S) fetch with ETag/If-Modified-Since
  - Optional signature verification (ed25519) (later phase)

### 10.3 Migration aids
- Provide import tool for Surge-like formats:
  - best-effort mapping with warnings
  - report unsupported directives

---

## 11. Observability, Export, and Privacy

### 11.1 Logging schema
- `SessionEvent`: created/closed/error
- `HttpEvent`: request/response metadata
- `DnsEvent`: query/answer, upstream used
- Redaction:
  - Default redact Authorization/Cookie/Set-Cookie
  - Optional full body logging toggle per rule/profile

### 11.2 Export formats
- JSONL event stream export
- HAR-like export for HTTP sessions (best-effort)
- Diagnostics bundle (config + stats + recent errors) with sensitive data removed by default

### 11.3 Metrics
- Packets/s, flows count, RTT distributions, CPU/memory
- Drop counters: queue drops, parse failures, connector failures

---

## 12. Performance & Reliability Requirements

### 12.1 Targets
- Sustained throughput: 50–200 Mbps (device dependent)
- UI responsiveness: inspector should not block core
- Battery modes:
  - Performance mode: higher logging, frequent health checks
  - Balanced: defaults
  - Battery saver: minimal logs, reduced probes

### 12.2 Techniques
- Native ring buffers, lock-free queues where appropriate
- Avoid full-body buffering; stream transforms
- Use coroutines only on control plane; avoid excessive context switching in data plane
- Strict caps:
  - events queue size
  - flow table size
  - script runtime time/memory

### 12.3 Failure behavior
- If core crashes:
  - app restarts service with exponential backoff
  - capture crash dump + last N events
- Config invalid:
  - keep last known good config loaded; show errors

---

## 13. Security Model

- Foreground service required; show persistent notification.
- No remote admin by default.
- Protect private keys (MITM) and proxy credentials:
  - Android Keystore + encrypted preferences
- Explicit user consent for:
  - MITM enabling
  - body logging
  - script network access
- Threat model includes:
  - malicious configs/scripts
  - log exfiltration
  - insecure proxy endpoints

---

## 14. Build, CI, and Quality Gates

### 14.1 Gradle & tooling
- Kotlin 2.x (or stable version aligned with AGP)
- Compose BOM
- Spotless (Kotlin formatting)
- Detekt
- Unit tests + instrumentation tests

### 14.2 CI pipeline (GitHub Actions / similar)
- `./gradlew lint test`
- Build APK for debug and release signing (if secrets exist)
- Native build for all ABIs
- Run golden tests for config parsing and rule engine
- Optional: benchmark suite on emulator

### 14.3 Testing strategy
- Unit tests:
  - rule matching precedence
  - domain trie correctness
  - CIDR/GeoIP matching
  - config parser error reporting
- Integration tests:
  - local mock proxy server
  - DoH/DoT mock endpoints
  - HTTP rewrite/script correctness
- Performance tests:
  - synthetic packet replay (pcap) into core (native test harness)
- Security tests:
  - script sandbox escapes (negative tests)
  - redact verification

---

## 15. Delivery Phases (Milestones)

### Phase 0 — Skeleton
- Repo structure, build wiring, JNI stub, UI skeleton, foreground service boilerplate.

### Phase 1 — MVP Routing
- VPN capture + flow table
- DNS intercept (basic)
- DIRECT + HTTP CONNECT + SOCKS5
- Rule engine (domain + CIDR + MATCH)
- Basic logs

### Phase 2 — DNS & Proxy Groups
- DoH/DoT, cache, hosts
- Proxy health checks + groups (select/fallback/url-test)
- Inspector UI v1

### Phase 3 — HTTP Tooling
- Rewrite & local mapping
- HTTP request/response viewer with export
- Performance hardening (caps, drop behavior)

### Phase 4 — Scripting
- JS runtime integration
- Request/response hooks
- Script profiles + permissions + limits

### Phase 5 — MITM (Optional)
- CA generation, install wizard, per-domain allowlist
- TLS termination and HTTP inspection for eligible apps
- QUIC controls

### Phase 6 — Polish
- Per-app routing UI
- Subscriptions & remote profiles with integrity checks
- Diagnostics bundle + crash recovery improvements

---

## 16. Developer Workflow

### 16.1 Running
- Open in Android Studio
- Run `:app` on device/emulator
- First-run: request VPN permission, start service, load sample config

### 16.2 Debugging the core
- Enable native logging via config `log.level=debug`
- Use Inspector filters to reduce noise
- For deep debugging:
  - enable “core trace mode” (writes ring buffer to file with sampling)

### 16.3 Conventions
- Kotlin:
  - `internal` by default, explicit APIs in `core-api`
  - no blocking I/O on main thread
- Native:
  - no allocation in hot loops unless pooled
  - explicit bounds checking
- Config:
  - all new directives must update schema + docs + tests

---

## 17. ADRs (Architecture Decision Records)
All significant decisions require an ADR in `/docs/adr/`:
- 0001: Rust vs C++ native core
- 0002: tun2socks-style vs full TCP stack
- 0003: JS runtime choice (QuickJS vs V8)
- 0004: MITM storage model (Keystore vs encrypted file)
- 0005: Event pipeline/backpressure strategy

ADR template:
- Context
- Decision
- Consequences
- Alternatives considered

---

## 18. Open Issues / Risks

- Android CA trust restrictions and pinning reduce MITM parity.
- QUIC handling and UDP proxy support varies by protocol and server.
- Throughput and battery constraints require careful native optimization.
- Config ecosystem compatibility: decide how close to Surge syntax we aim.

---

## 19. Appendix — Suggested Public API (Kotlin ↔ Native)

### Control commands
- `nativeStart(configBytes)`
- `nativeStop()`
- `nativeUpdateConfig(configBytes)`
- `nativeSelectPolicy(groupId, proxyId)`
- `nativeSetFlag(flag, enabled)`
- `nativeGetStats()`

### Event stream
- `onEvent(EventBytes)` callback
- Events are protobuf/flatbuffers/CBOR to minimize overhead.

---

## 20. Appendix — Data Structures (Canonical)

### Policy decision
```
PolicyDecision {
  action: DIRECT | PROXY | GROUP | REJECT
  policyRef: String?        // proxyId or groupId
  flags: Bitset             // log, mitm, rewrite, script
}
```

### Http context (for scripts)
```
HttpContext {
  request: { method, url, headers, body? }
  response: { status, headers, body? }?
  meta: { uid, appId, policy, timings }
}
```

---

End of Agents.md

