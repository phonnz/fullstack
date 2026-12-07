# Product Engineering Orchestrator: component assessment

This compares the "Product Engineering Orchestrator" master prompt with this codebase:
branch `whatsapp-twilio-channel` at `a2a2424`, checked on 2026-12-07.
The task plan and progress are in
[odd/tasks/product-engineering-orchestrator.md](odd/tasks/product-engineering-orchestrator.md).

## Scope decisions (2026-12-07)

- **Telegram:** not in the codebase, and out of this plan.
- **Transcription:** voice notes are transcribed with MiMo-V2.5-ASR, then reorganized with a MiMo-V2.6 text model.
- **Runtime:** local runs only for now. Production changes are a future plan.
- **D1:** Oban is the job runner (task T1).

**Legend:**

- ✅ Ready: reuse as is.
- 🔧 Upgrade: exists but needs extending.
- 🆕 New: build from scratch.
- ⏸ Future plan: deliberately postponed.
- ⛔ Out of scope: not part of this plan.

`Dn` marks a decision. `M` is the master prompt's milestone. `→ T1/Un` names the task that covers the row.

**Totals:** 6 ✅ · 15 🔧 · 17 🆕 · 1 ⏸ · 1 ⛔

### Foundation

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 1 | Phoenix app + configuration from env vars | ✅ Ready | config/runtime.exs | Reuse it; every variable is listed in `.env.example` (U5) | M1 |
| 2 | Background jobs that survive restarts | 🆕 New → T1 | lib/fullstack/application.ex:13 | All background work runs in memory. **D1 decided:** Oban ~> 2.24, Postgres engine, Pruner + Lifeline plugins, `testing: :manual` in tests | M1 |
| 3 | Duplicate-message protection | 🔧 Upgrade → U1 | lib/fullstack/channels.ex:37 | The message is marked as seen *before* it's processed, so a failure swallows Twilio's retry. Record + enqueue must be one transaction | M1 |
| 4 | Data model (13 entities) | 🆕 New | priv/repo/migrations/ | Only users, channel_identities, channel_inbound_messages and jido_conversations exist. **D2** | M1 |
| 5 | Audit history, correlation IDs, cancellation, retention | 🆕 New | — | Logs carry only `request_id`; no audit tables or cleanup jobs | M1 |
| 6 | Deployment (Fly) | ⏸ Future plan | fly.toml:22, Dockerfile:77 | Scales to zero, one region, nodes never cluster, the image lacks ffmpeg/claude/codex. Production changes are deferred | — |

### Input

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 7 | WhatsApp transport (signed webhook, sender→user mapping, replies) | ✅ Ready | lib/fullstack_web/controllers/twilio_webhook_controller.ex:16 | Reuse as is | M1 |
| 8 | WhatsApp voice notes | 🔧 Upgrade → U3 | lib/fullstack_web/controllers/twilio_webhook_controller.ex:27 | Only From/Body/MessageSid are read; audio gets a "text only" reply. Needs: media fields → authenticated download → transcription job | M1 |
| 9 | Routing a message to the right workflow | 🔧 Upgrade (blocked) | lib/fullstack/channels/whatsapp.ex:38 | Needs the new requirements workflow (row 16) and **D3**/**D12** | M1 |
| 10 | Sending questions and approval requests | 🔧 Upgrade → U2 | lib/fullstack/channels/whatsapp/relay.ex:16 | Replies wait ≥ 45 s, are never retried, and are lost when no relay process runs. WhatsApp allows free-form messages only within 24 h of the user's last message | M1 |
| 11 | Telegram | ⛔ Out of scope | — | Does not exist; removed from this plan | — |
| 12 | Meet / Teams AI notes | 🆕 New | config/config.exs:78 | Nothing exists; the mailer only sends. **D5** | — |
| 13 | Sentry issue webhook | 🆕 New | lib/fullstack_web/router.ex:20 | No receiver. Checking Sentry's signature needs the raw request body | M2 |

### Transcription

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 14 | Audio transcription | 🆕 New → U3 | lib/fullstack/jido_market_agents/llm/backend.ex:28 | **D6 decided:** MiMo-V2.5-ASR behind a `Transcriber` behaviour, configured, not hardcoded. Accepts WAV/MP3 only, so OGG/Opus is converted with ffmpeg | M1 |
| 15 | Common input format + transcript reorganization | 🆕 New | — | A MiMo-V2.6-Flash role (configurable) turns the transcript into a validated structure | M1 |

### Requirements core

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 16 | Requirements orchestrator | 🆕 New | lib/fullstack/jido_market_agents/conversations.ex:355 | Reuse the locked, versioned transaction patterns, not the GenServer. **D7** | M1 |
| 17 | LLM layer (per-role backends, structured output) | ✅ Ready | config/config.exs:45 | New roles are added in config; providers aren't hardcoded | M1 |
| 18 | CODEBASE_KNOWLEDGE.md + keeping it in sync | 🆕 New | — | No such file. **D8** | M1 |
| 19 | Feeding knowledge into prompts | 🔧 Upgrade (blocked) | lib/fullstack/jido_market_agents/knowledge.ex:4 | Needs CODEBASE_KNOWLEDGE.md (row 18) | M1 |
| 20 | Requirements Agent + the 4 states | 🆕 New | lib/fullstack/jido_market_agents/agents/market_validator.ex:66 | New output schemas; reuse the strict output validation | M1 |
| 21 | PO clarification loop | 🔧 Upgrade (blocked) | lib/fullstack/jido_market_agents/agents/market_validator.ex:253 | Needs the Requirements Agent (row 20) | M1 |
| 22 | Spec generator + versioned packages | 🆕 New | lib/fullstack/jido_market_agents/llm/cli/runner.ex:500 | Nothing generates documents; the app can't run git. **D9** | M1 |
| 23 | Approval gate + dispatch block | 🆕 New | — | No approval concept anywhere | M1 |

### Coding agents and QA

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 24 | Agent runner (Claude Code / Codex CLIs) | 🔧 Upgrade (blocked) | lib/fullstack/jido_market_agents/llm/cli/runner.ex:138 | Read-only, no repo access, unused. Needs **D10** | M3 |
| 25 | Task graph, dispatch, tracking, PR links | 🆕 New | — | Nothing exists | M3 |
| 26 | QA validation + CI test gate | 🆕 New | ../.github/workflows/fly.yml | CI only deploys; it never runs `mix test` | M3 |
| 27 | Test setup | ✅ Ready | config/test.exs:161 | Reuse; T1 adds `Oban.Testing` | M1 |
| 28 | The test scenarios in §11 | 🆕 New | — | Built alongside each task | all |

### Observability

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 29 | Sentry error capture | ✅ Ready (on main) | PR #13 | Merged to main, but not on this branch. The main working tree re-adds it as uncommitted changes | M1 |
| 30 | Sentry releases and recurrence | 🔧 Upgrade (blocked) | — | Needs Sentry on this branch and the requirements entities | M2 |
| 31 | Pipeline telemetry | 🔧 Upgrade → U4 (partial) | lib/fullstack/jido_market_agents/telemetry.ex:58 | Channel and job events carrying ids only; production reporting is a future plan | M4 |
| 32 | OpenTelemetry | 🆕 New | mix.exs | Not a dependency. **D11** | M4 |
| 33 | LLM usage and cost | 🔧 Upgrade (blocked) | uncommitted | Exists only as uncommitted work (`llm_observability.ex`) | M4 |
| 34 | PostHog event names + PO dashboard | 🔧 Upgrade (blocked) | uncommitted | PostHog exists only as uncommitted work | M4 |
| 35 | Admin UI for workflows and costs | 🔧 Upgrade (blocked) | lib/fullstack_web/live/evaluation_live/show.ex:72 | Needs the new workflow entities | M4 |

### Security

| # | Component | Status | Evidence | What's missing → decision | M |
|---|---|---|---|---|---|
| 36 | Webhook authentication | 🔧 Upgrade (blocked) | lib/fullstack_web/controllers/twilio_webhook_controller.ex:16 | Twilio is done and Telegram is out of scope; Sentry's signature check arrives with row 13 | M2 |
| 37 | Who can approve as PO | 🆕 New | lib/fullstack/channels.ex:114 | Any phone number that writes in becomes a user. **D12** | M1 |
| 38 | Prompt injection | 🔧 Upgrade → U4 | — | Transcripts and user text enter prompts only as delimited data | M1 |
| 39 | Sensitive data in analytics and logs | 🔧 Upgrade → U4 (partial) | lib/fullstack/jido_market_agents/message_buffer.ex:114 | Raw text in telemetry metadata, no `filter_parameters`. The PostHog parts are blocked by uncommitted work | M1 |
| 40 | Users only see their own data | ✅ Ready | lib/fullstack/jido_market_agents/conversations.ex:130 | Ownership is checked inside queries; extend it to new tables | M1 |

## Decisions

| ID | Question | Status |
|---|---|---|
| D1 | Durable jobs: Oban, or keep GenServers that reload state from the DB | **Decided:** Oban (T1) |
| D2 | SourceEvents: reuse `channel_inbound_messages` or a new table | Open. Recommended: a new `source_events` table with `UNIQUE(channel, external_id)` |
| D3 | PO routing: a dedicated number, or routing by sender on the same number | Open. Recommended: route by sender (the Twilio sandbox has one number) |
| D4 | Telegram in M1 | **Resolved:** out of scope |
| D5 | Meet/Teams notes: vendor APIs, forwarded emails or upload | Open; not in any milestone |
| D6 | Transcription provider | **Decided:** MiMo-V2.5-ASR; reorganization with MiMo-V2.6-Flash |
| D7 | Orchestrator: new Oban workflow or extend `Conversation` | Open. Recommended: a new Oban-driven `Fullstack.ProductEngineering` context |
| D8 | How the app reads CODEBASE_KNOWLEDGE.md | Open. Locally it reads from the repository; production packaging comes later |
| D9 | Specification storage | Open. Recommended: the DB as source of truth, with Markdown export |
| D10 | Coding agents on the web server or on a separate runner | Open (M3) |
| D11 | OpenTelemetry now or later | Open. Recommended: later (M4) |
| D12 | Product Owner authority | Open: an env allowlist or a Product Owner identity in the DB |

## Transcription facts: MiMo-V2.5-ASR

- **Request:** `POST {MIMO_BASE_URL}/chat/completions` with model `mimo-v2.5-asr`. The audio goes as base64 in an `input_audio` content part. The language is set in `asr_options.language`.
- **Formats:** WAV and MP3 only. WhatsApp voice notes (OGG/Opus) are converted with ffmpeg, which is installed locally but not in the production image.
- **Size and length:** the base64 payload can be at most 10 MB (about 7.5 MB of audio). The model has an 8K-token context and 2K output tokens, so long recordings must be split.
- **Languages:** `auto`, `zh` and `en`. Spanish is not documented, which is a risk if the PO records in Spanish.
- **Response:** the docs don't describe the response shape or say whether timestamps and speakers are returned. This is checked with a live call during local acceptance.
- **Pricing and limits:** $0.074 per hour of audio, 100 requests per minute.

Sources:
- [MiMo speech recognition guide](https://mimo.mi.com/docs/en-US/quick-start/usage-guide/audio/Speech-Recognition)
- [MiMo-V2.5-ASR model page](https://mimo.mi.com/models/zh-CN/mimo-v2.5-asr)

## Where the master prompt assumes things that don't exist

- **Telegram:** listed as available, but there is no Telegram code. It is now out of scope.
- **LLM audio API:** the master prompt calls it "existing", but none was integrated. U3 adds MiMo-V2.5-ASR.
- **LLM subscription plan inside the webserver:** the Claude Code/Codex adapters are read-only, no role uses them, and they aren't installed in the production image.
- **Durability:** none existed. T1 adds Oban.
- **Sentry and PostHog:** Sentry is on main (PR #13) but not on this branch. PostHog and LLM observability exist only as uncommitted changes in the main working tree.
