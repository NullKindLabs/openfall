# v0.0.5 Transport Investigation & Implementation

Date: 2026-12-26
Scope: ChatGPT subscription (`Sign in with ChatGPT` / `chatgpt.tokens.use.direct`) Responses transport (`POST https://api.openai.com/v1/responses`), live video vs. still image input support, documented alternatives, latency/cancellation/streaming hardening, and explicit gaps.

## Summary

- **Live video input is NOT supported** on Windwake's existing ChatGPT subscription Responses transport (`POST https://api.openai.com/v1/responses` with OAuth scope `chatgpt.tokens.use.direct`). Official Sign in with ChatGPT (SIWC) preview documentation explicitly states that audio/video input, the Files upload API, and the transcription API are unsupported on this route.
- **Still image input (`input_image`) IS supported** on the existing ChatGPT subscription Responses transport when the selected model accepts image input (SIWC preview limitations state text, images, and files are supported when the selected model accepts them; model catalog capabilities remain the per-model gate, and Windwake keeps remote image uploads strictly gated behind `VisualConsent.swift` / `VisualUploadGate`).
- **No undocumented endpoints or credential changes** are introduced. Windwake keeps using `POST https://api.openai.com/v1/responses` with `store: false`, `stream: true`, array `input`, top-level `instructions`, strict SSE framing, and validated `response.completed` before any side effects.
- **Alternatives that support video input or WebRTC live streams require separate API-key credentials and billing** (not ChatGPT subscription OAuth tokens), and OpenCode's Videos API is asynchronous video *generation*, not live video input.

## Capability Matrix (Official Sources)

| Transport / Route | Auth & Billing | Video Input | Image Input | Transport Protocol | Status in Windwake |
| --- | --- | --- | --- | --- | --- |
| OpenAI Responses HTTP (SIWC ChatGPT plan) `POST https://api.openai.com/v1/responses` | ChatGPT OAuth (`chatgpt.tokens.use.direct` + `resource.invoke`) | **No** (explicitly unsupported) | **Yes** (`input_image`, model-dependent) | HTTP/1.1 or HTTP/2 + SSE (`store: false`, `stream: true`) | **Active & hardened** (still images remain gated in `VisualConsent.swift`) |
| OpenAI Responses WebSocket `wss://api.openai.com/v1/responses` | API key documented; SIWC preview mentions connection-local continuation only, Codex app-server sets `supports_websockets=false` | **No** on SIWC | Yes (model-dependent) | Persistent WebSocket (60-min limit, max 32 `stream_id`s) | **Not adopted** (no standalone SIWC OSS WebSocket auth/framing contract; Linux/Darwin parity unverified) |
| OpenAI Responses `video_read` tool (`gpt-6.3-astra` only) | OpenAI project API key (`OPENAI_API_KEY`) | **File-based only** (`input_video_reference` + Files API or client `video_read` handler; not live stream) | Yes | HTTP Responses | **Not adopted** (requires API key & Files API; SIWC forbids audio/video input and Files upload API) |
| OpenAI GPT-Live (`gpt-live-1.2`, `POST /v1/live/sessions`) | Project API key on trusted backend server ($0.05/min audio, $0.07/min active with video, $0.02/min standby; backend billed separately) | **Yes** (live camera/video track over WebRTC) | Via media track | WebRTC + `oai-events` data channel | **Not adopted** (requires server-side project API key; incompatible with local-only ChatGPT subscription auth) |
| OpenAI Realtime API (`POST /v1/realtime/client_secrets`) | Ephemeral client secret (`ek_...`) minted by backend using project API key | Live WebRTC tracks on Realtime models | Yes | WebRTC / WebSocket | **Not adopted** (requires backend API key; incompatible with local-only ChatGPT subscription auth) |
| OpenCode Responses WebSocket `wss://opencode.ai/inference/openai/v1/responses` and `.../go/openai/v1/responses` | OpenCode Bearer API key + `x-opencode-session` | Not documented for live video input | Text/Responses turns | Persistent WebSocket | **Not adopted** (separate provider path; out of scope for ChatGPT subscription transport) |
| OpenCode Videos API (`minimax`, `xai`, `openrouter`, `google`) | OpenCode workspace balance (not free/Go) | **No** (async video *generation* jobs returning task/request IDs to poll) | N/A | HTTP POST create + GET poll | **Not applicable** |

## Evidence URLs (Official Sources, Checked 2026-12-26)

1. **SIWC Open-Source Preview Limitations** — <https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations>
   - HTTP requests must set `store: false` and `stream: true`, send `input` as an array, and use `instructions` or developer messages (explicit `{type: "message", role: "system"}` items are rejected).
   - Must omit `background`, `conversation`, `max_output_tokens`, `max_tool_calls`, `metadata`, `moderation`, `multi_agent`, `prompt`, `prompt_cache_retention`, `safety_identifier`, `temperature`, `top_logprobs`, `top_p`, `truncation`, and `user`.
   - Must omit `previous_response_id` over HTTP and send required history in `input`.
   - WebSocket continuation can reference only responses from the same authenticated connection; it does not provide persistent conversation storage.
   - Inputs: "Text, images, and files are supported when the selected model accepts them. Audio/video input, the Files upload API, and the transcription API are not supported by this flow." Live checks of this page on 2026-12-26 confirm the same wording; `input_image` remains the documented still-image input block and live audio/video is explicitly unsupported on this subscription flow.
   - Unsupported tools include image generation, file search, Code Interpreter, native computer use, hosted MCP/connectors, Responses `tool_search`, and top-level `programmatic_tool_calling`.
   - Codex app-server sets `supports_websockets=false` to select HTTP/SSE for this configuration.
2. **SIWC Open-Source Models and Inference** — <https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference>
   - Supported endpoint is `POST https://api.openai.com/v1/responses` (do not use ChatGPT internal `backend-api` endpoints).
   - List models via `GET https://api.openai.com/v1/models` with the same Bearer OAuth token and filter `visibility == "list"`.
   - Examples use `maxRetries: 0`, `store: false`, `stream: true`, 2-minute timeout (Go/Java), and require seeing `response.completed` (failing on `response.failed`, `response.incomplete`, `error`, or missing completion).
3. **SIWC Full Documentation Index & Overview** — <https://developers.openai.com/siwc/llms.txt> and <https://developers.openai.com/siwc/token-sharing-open-source>
   - The SIWC documentation index lists no standalone WebSocket, Realtime, GPT-Live, or live-video-input contract for this flow; the preview-limitations page explicitly excludes audio/video input and notes `supports_websockets=false` for Codex app-server.
4. **OpenAI Responses WebSocket Mode** — <https://developers.openai.com/api/docs/guides/websocket-mode>
   - Documents `wss://api.openai.com/v1/responses` for multi-turn tool-heavy loops (compatible with ZDR / `store: false`, connection-local `previous_response_id`, `stream_id` multiplexing up to 32 distinct streams, 60-minute max connection lifetime).
   - Explicitly notes `stream_id` is WebSocket-only and must not be sent on HTTP `POST /v1/responses`.
5. **OpenAI Video Understanding (`video_read`)** — <https://developers.openai.com/api/docs/guides/tools-video-understanding>
   - Only `gpt-6.3-astra` supports native video understanding via `video_read` (file-based via Files API `execution: "server"` or client-handled `execution: "client"`). Not live streaming and unavailable on SIWC.
6. **OpenAI GPT-Live-1.2** — <https://developers.openai.com/api/docs/models/gpt-live-1.2>
   - Full-duplex audio + live video model on `POST /v1/live/sessions` over WebRTC; billed per minute ($0.05 audio, $0.07 active with video, $0.02 standby) plus backend usage.
7. **OpenAI WebRTC for GPT-Live and Realtime** — <https://developers.openai.com/api/docs/guides/voice-webrtc>
   - Requires a project API key on a trusted server exchanging SDP offers at `POST /v1/live/sessions`.
8. **OpenAI Realtime Ephemeral Client Secrets** — <https://developers.openai.com/api/reference/resources/realtime/subresources/client_secrets/methods/create/>
   - Mints short-lived `ek_...` secrets from a backend-held API key for client Realtime connections.
9. **OpenAI Images and Vision** — <https://developers.openai.com/api/docs/guides/images-vision>
   - Documents `input_image` content blocks with `detail` (`low`, `high`, `auto`). Still image frames are the supported visual path on SIWC when verified in model capabilities.
10. **OpenAI Latency Optimization** — <https://developers.openai.com/api/docs/guides/latency-optimization>
    - Defines **TTFT** for Responses streaming as elapsed time from request send until the first nonempty `response.output_text.delta`.
    - Recommends measuring p50/p95 end-to-end latency alongside input, cached input, output, and reasoning token usage.
11. **OpenAI Prompt Caching Diagnostics** — <https://developers.openai.com/api/docs/guides/prompt-caching/diagnostics>
    - Prefix reuse depends on keeping static instructions first and matching parameters. Note that `prompt_cache_retention` is explicitly disallowed on SIWC Responses HTTP.
12. **OpenCode Responses WebSocket** — <https://opencode.ai/docs/console/api/responses-websocket/>
    - Documents persistent WebSocket endpoints for paid OpenCode Models and Go subscriptions using OpenCode Bearer tokens + `x-opencode-session`.
13. **OpenCode Videos API** — <https://opencode.ai/docs/console/api/videos/>
    - Documents asynchronous video *generation* jobs (not live video input), billed against workspace balance.

## Why Certain Optimizations Were Intentionally Skipped

- **No `wss://api.openai.com/v1/responses` switch:** SIWC open-source docs specify HTTP/SSE (`store: false`, `stream: true`) and Codex app-server explicitly configures `supports_websockets=false`. Switching without a published SIWC WebSocket contract risks auth/protocol breakage and breaks offline parity without real live validation.
- **No `previous_response_id`, `max_output_tokens`, `prompt_cache_retention`, or `safety_identifier` on HTTP:** Explicitly listed as unsupported/omitted on SIWC preview HTTP.
- **No `service_tier` (Fast/Ultrafast) or unverified `reasoning.effort`:** Not documented for SIWC ChatGPT subscription tokens (and Fast/Ultrafast charge API premiums).
- **No `Content-Encoding: zstd` request body compression:** Not documented for SIWC Responses HTTP and not natively bundled in Swift Foundation.
- **No manual `Connection: keep-alive` header:** Forbidden by HTTP/2 (RFC 9113 §8.2.2); `URLSession` manages HTTP/1.1 keep-alive and HTTP/2 multiplexing automatically.
- **No speculative actions or POST retries:** Responses requests execute exactly once (`maxRetries: 0` equivalent); output is buffered strictly until validated `response.completed`.

## Transport Improvements Implemented (v0.0.5)

Implemented solely in `Sources/OpenfallCore/HTTPTransport.swift` and `Sources/OpenfallCore/ResponsesClient.swift` (zero edits to `VisualConsent.swift`, agent loop, or UI):

1. **Safe connection reuse (`EphemeralHTTPTransport`):**
   - Single shared ephemeral `URLSession` with `httpShouldSetCookies = false`, `httpCookieAcceptPolicy = .never`, `httpCookieStorage = nil`, `urlCache = nil`, `urlCredentialStorage = nil`, `requestCachePolicy = .reloadIgnoringLocalCacheData`, `httpShouldUsePipelining = false`, `waitsForConnectivity = false`, `httpMaximumConnectionsPerHost = 4`, and explicit request/resource timeouts (60s / 120s defaults).
   - No ambient cookies, cache entries, or auth credentials are shared across accounts; each request sends its explicit `Authorization: Bearer <token>` header.
   - `EphemeralHTTPTransport.makeConfiguration(protocolClasses:limits:)` builds this configuration once for the shared session (including explicit request/resource timeouts and `httpMaximumConnectionsPerHost = 4`); on Darwin it also sets `waitsForConnectivity = false`, while non-Darwin platforms mark that property unavailable and do not wait for connectivity.
   - `head(url:userAgent:timeout:)` validates trusted endpoints, checks cancellation, clamps timeout (1–30s), and warms TCP/TLS/ALPN without carrying credentials or task data.
   - Non-idempotent requests (POST) are never retried on `.networkConnectionLost`.
   - `data(for:)` checks cancellation before retrying idempotent GET/HEAD requests and caps buffered response bytes.

2. **True incremental streaming on both Darwin and Linux (`URLSessionDataDelegate`):**
   - Replaces the previous Linux `data(for:)` full-body buffering fallback with a shared `URLSessionDataDelegate` streaming bridge delivering raw byte chunks into `SSELineDecoder` as they arrive.
   - Preserves strict ASCII LF/CR/CRLF framing, blank-line event delimiters, single leading UTF-8 BOM stripping, and split multi-byte UTF-8 handling.
   - Same-origin redirect policy (`TrustedEndpointPolicy.isSameTrustedOrigin`) runs inside the same delegate.

3. **Fast cancellation:**
   - `withTaskCancellationHandler` cancels the underlying `URLSessionDataTask` immediately whether waiting for headers or streaming body bytes.
   - Early consumer exit (e.g., `response.completed`, refusal, malformed event, error, or breaking out of `for try await`) cancels the task immediately via stream termination disposal.
   - Cancellation that races task creation is fail-closed: a pre-cancelled request never resumes a `URLSessionDataTask`; `cancelAll()` cancels registered in-flight tasks synchronously and does not invalidate the reusable shared session; `invalidate()` allows clean teardown in short-lived/test transports.

4. **Bounded streaming (fail closed, never drop SSE delimiters):**
   - `HTTPStreamLimits` and `ResponsesStreamLimits` bound:
     - `maxLineBytes` (16 MiB default)
     - `maxEventBytes` (16 MiB default)
     - `maxEventNameBytes` (128 bytes default; oversized names cannot allocate unbounded state or match valid event types)
     - `maxDataLinesPerEvent` (4,096 default)
     - `maxLines` (65,536 default)
     - `maxEvents` (32,768 default)
     - `maxTotalBytes` (32 MiB default)
     - `maxQueuedLines` (4,096 default) and `maxQueuedBytes` (16 MiB default) — fails closed with cancellation instead of silently dropping SSE delimiter lines (also enforced for direct waiter handoff when a single line exceeds the byte cap)
     - `maxErrorBodyBytes` (8,192 bytes default) — slices lines before appending so an oversized first error line cannot spike memory
     - `requestTimeout` (60s) and `resourceTimeout` (120s); `resourceTimeout` is applied to the shared session configuration, while each request receives its own clamped `URLRequest.timeoutInterval`
   - `SSELineDecoder.feed<S: Sequence>` batches contiguous non-CR/LF byte runs for lower per-byte overhead while preserving exact byte-level framing semantics; `finishChecked()` enforces the line-count bound on a trailing unterminated line while `finish()` stays source-compatible and fail-closed.

5. **Privacy-safe timing & connection diagnostics:**
   - `HTTPConnectionMetrics` and `HTTPTransportEvent` capture optional `reusedConnection`, allowlisted `networkProtocol` (`h3`, `h2`, `http/1.1`, `http/1.0`, `spdy/3.1`), DNS/connect/TLS/TTFB timings from `URLSessionTaskMetrics` when available, header arrival latency, bytes received, and line counts.
   - `ResponsesStreamDiagnostics` and `ResponsesTokenUsage` (exposed via `ResponsesClient.completeWithDiagnostics` and optional `onDiagnostics` callback; existing `ResponsesClient.complete` and `ResponsesCompletion` stay source-compatible and `Equatable`) record monotonic `ContinuousClock` durations for `headersMs`, `firstEventMs`, `firstTextDeltaMs` (TTFT per OpenAI latency guide), and `completedMs`, plus connection `fetchMs`/`requestStartToResponseStartMs` (TTFB), non-negative sanitized token counts (`input`, `cachedInput`, `output`, `reasoning`, `total`), and a typed `ResponsesStreamOutcome`.
   - Diagnostics contain **no** tokens, secrets, prompts, output text, raw error messages, URLs, query strings, IP addresses, or hostnames.

6. **Validated completion before side effects:**
   - `ResponsesSSEParser` continues buffering until validated `response.completed`.
   - Fails closed on non-null non-dictionary `error` / `incomplete_details` inside `response.completed`, any output item (not only `message`) with status `incomplete` or `failed`, and item-level `type == "refusal"`.

## Dedicated Offline Tests

New regression coverage lives in `Tests/OpenfallCoreTests/TransportTests.swift` (`TransportTests().all()`), separate from the pre-existing `ChatGPTTests.swift` suites. It exercises:

- ephemeral configuration invariants and exact Responses request contract / trusted-origin checks
- byte-level SSE CR/LF/CRLF/BOM/split-chunk decoding, line/total/line-count bounds (including trailing `finishChecked()`), and `lineStream` behavior
- privacy-safe sanitization of connection metrics, timing diagnostics, and token usage
- real `URLSession` streaming through an offline `URLProtocol`: header/finished/metrics events, metrics allowlist, bytes and line counts
- completion-returning `completeWithDiagnostics` with privacy-safe callback and typed failure outcomes (malformed, incomplete, refused, HTTP quota, stream quota)
- fast cancellation before start, while awaiting headers, while iterating, on early consumer exit, during buffered `data(for:)`, and synchronous `cancelAll()` followed by reuse
- idempotent-only GET retry vs no POST retry on `.networkConnectionLost`
- bounded queue line/byte overflow, real streaming line/total/line-count limits, buffered body cap, and bounded/redacted HTTP error bodies
- trusted-only `HEAD` warmup carrying no `Authorization` header or body

## Known Gaps & Follow-Up Verification

1. **No live video input on ChatGPT subscription:** If Windwake ever needs live continuous video streaming (rather than opt-in still frames), a separate API-key-backed backend architecture would be required (e.g., GPT-Live `POST /v1/live/sessions` over WebRTC) with explicit user billing/privacy consent.
2. **Offline verification only:** All checks in this branch run offline on Linux (`x86_64-unknown-linux-gnu`, Swift 6.1.2). The dedicated transport tests plus the existing 70 offline groups pass in the offline Swift harness; no live OpenAI/OpenCode calls were made. The shared `Tests/OpenfallCoreTests/main.swift` harness was concurrently owned by another workstream during this change, so transport coverage is isolated in `Tests/OpenfallCoreTests/TransportTests.swift` (invoke `TransportTests().all()` when wiring the final combined runner).
3. **macOS Darwin verification pending:** HTTP/2 multiplexing, `URLSessionTaskMetrics` field population (`isReusedConnection`, `networkProtocolName`, DNS/connect/TLS timings), and real-socket cancellation latency must be measured on macOS Darwin before making latency-improvement claims in release notes.
4. **SIWC WebSocket monitoring:** Re-evaluate `wss://api.openai.com/v1/responses` only if OpenAI publishes an official SIWC open-source WebSocket auth/framing contract and supports it across platforms without weakening `store: false` or cancellation invariants.
5. **Visual/agent integration:** `VisualConsent.swift`, agent loop, and UI callers were intentionally left untouched; they automatically inherit `EphemeralHTTPTransport` streaming/cancellation/reuse improvements and `ResponsesSSEParser` bounds. Wiring `ResponsesClient.completeWithDiagnostics` into UI/telemetry surfaces is deferred to the owning agents.
