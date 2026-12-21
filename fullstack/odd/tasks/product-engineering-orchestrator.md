# Product Engineering Orchestrator: Milestone 1 (local)

Objective: turn WhatsApp voice notes into approved, versioned requirement specifications inside this app. Work starts with the durable-jobs foundation (D1), then the 🔧 upgrades from [the assessment](../../product-engineering-orchestrator-gap-analysis.md).
Branch: a chain starting from `whatsapp-twilio-channel` (`a2a2424`, PR #15). The first branch is `feat/oban-foundation`, in worktree `/home/phonnz/Code/phx/fullstack-orchestrator`. Delivery: `feature-branch-chain` (stacked PRs). Test runner: `mix test` (ExUnit), with `MIX_TEST_PARTITION=_orch` in the worktree.

## Specs

- **S1 — Telegram is out of scope.** "Ok, add TElegram as non-existent feature and not into this plan."
  - Acceptance: the assessment marks Telegram ⛔, and no task here builds it.
- **S2 — Transcription model.** "MiMo subscriotiop has models like" MiMo-V2.6-Pro, MiMo-V2.6-Flash, MiMo-V2.6-Pro-UltraSpeed, MiMo-V2.5-ASR, MiMo-V2.5-TTS, MiMo-V2.5-TTS-VoiceClone, MiMo-V2.5-TTS-VoiceDesign, "so include into the plan the right model to get the voice note and get the text to be reorganized."
  - Acceptance: `mimo-v2.5-asr` does speech-to-text. A MiMo-V2.6 text role (default MiMo-V2.6-Flash) reorganizes the text. Both models are chosen in config.
- **S3 — Local only.** "We can run the webser locally for testing purposes and take the prod changes for a future plan."
  - Acceptance: no changes to `fly.toml`, `Dockerfile`, `rel/` or production-only runtime config.
- **S4 — Assessment document.** "Place the table updated in a .md doc in the root of the project."
  - Acceptance: `product-engineering-orchestrator-gap-analysis.md` at the app root.
- **S5 — D1 (Oban).** "Go ahead with D1 but before write an overview of the tasks." The master prompt adds: "Use Oban for durable asynchronous workflows, retries and job scheduling if compatible with the current architecture." and "Persist workflow states and intermediate results. Jobs must be resumable and idempotent."
  - Acceptance (derived from the architecture opinion, L5):
    - Oban `~> 2.24` with the standard migration.
    - `config :fullstack, Oban` with `repo: Fullstack.Repo` and a `default` queue. Later units add their own queues (U1: `whatsapp_inbound`).
    - `Oban.Plugins.Pruner`: keep jobs for 7 days.
    - `Oban.Plugins.Lifeline`: rescue stuck jobs after 30 minutes.
    - Supervised right after Repo and PubSub, in every environment.
    - Tests use `testing: :manual`, and DataCase/ConnCase include `use Oban.Testing`.
    - Tests prove that a job inserted in the same `Ecto.Multi` as a row commits with that row and disappears on rollback.
- **S6 — Agent collaboration.** "For all the work ask @/home/phonnz/.claude/agents/elixir-expert-developer.md or @/home/phonnz/.claude/agents/phoenix-liveview-expert.md for architecture opinion or properly writing the implmementation."
  - Acceptance: every task records which agent gave the opinion or wrote the code.
- **S7 — Delivery.** "When finished commit PR."
  - Acceptance: T1 is committed and a pull request is opened. The base is `whatsapp-twilio-channel`, because every unit depends on code that is only in PR #15.
- **S8 — Upgrades.** "Then go ahead with all the Upgrades coolaborating with the agents I mentioned previously."
  - Acceptance: each 🔧 row in the assessment is either delivered (U1–U4) or listed below with its blocker. See assumption A1.
- **S9 — Environment file.** "Update the .env.example to list all the required tokens or keys."
  - Acceptance: `.env.example` lists every environment variable the code reads, with placeholders only.
- **S10 — Engineering constraints** (master prompt §15, verbatim):
  - "Do not rewrite working infrastructure without justification."
  - "Do not introduce unnecessary dependencies."
  - "Do not hardcode LLM providers."
  - "Use configuration and environment variables for integrations and secrets."
  - "Use structured outputs and validate all LLM-generated data before persistence."
  - "Implement tests alongside features."
  - "Report actual implementation status, not intended status."
- **S11 — Voice workflow scenarios** (master prompt §11, verbatim; case 2 is Telegram and is dropped by S1):
  - "1. Valid WhatsApp voice note."
  - "3. Unsupported audio format."
  - "4. Corrupted audio."
  - "5. Empty transcription."
  - "6. Duplicate webhook."
  - "7. Long recording."
  - "8. Multiple speakers."
  - "9. LLM timeout."
  - "10. Transcription retry."
- **S12 — Privacy and security** (master prompt §12 and §11, verbatim):
  - "Never send raw transcripts, credentials, secrets or sensitive user content to analytics."
  - "Unauthorized webhook requests."
  - "Invalid signatures."
  - "Secret leakage."
  - "Prompt injection in transcripts and issue descriptions."
  - "Sensitive information in logs and analytics."
- **S13 — Milestone 1** (master prompt §14 and §17, verbatim):
  - "Implement: WhatsApp or Telegram ingestion. Audio transcription. Requirements Agent. Codebase knowledge retrieval. Clarification conversation. Product Owner approval. Specification generation. Test scenario generation. This is the first end-to-end success criterion."
  - "Do not begin with a large refactor. First establish the smallest viable end-to-end workflow: Voice Note → Requirements Agent → Clarification → Product Owner Approval → Implementation Specification + Test Scenarios."

**Assumptions**

- **A1:** "all the Upgrades" means the 🔧 rows that can be built now without New components, without the uncommitted work in the main working tree, and without production changes: rows 3, 8 (with row 14), 10, 31 (partial), 38 and 39 (partial). Every other 🔧 row stays listed with its blocker.
- **A2:** the 34 modified and 54 untracked files in the main working tree (`/home/phonnz/Code/phx/fullstack/fullstack`) are not part of this feature. Work happens in the worktree, starting from `whatsapp-twilio-channel` (`a2a2424`).
- **A3:** until Product Owner routing exists (row 9), a transcribed voice note enters the existing Business Discovery conversation as if the sender had typed it.
- **A4:** MiMo-V2.5-ASR documents only `auto`, `zh` and `en`. The language is configurable, but Spanish support is unverified.

## Tasks

Each line gives the ID, its specs, the route and status, and the commit.

**Delivered or in progress**

- **T0 — Assessment + this document.** Specs S4, S5. Inline (parent). Done (`09d43ce`).
- **T1 — Oban foundation.** Specs S5, S10. Delegated: elixir-expert-developer wrote it, and a separate elixir-expert-developer verified it (S6). Done (`ab735da`); evidence in L8.
- **U1 — Durable WhatsApp intake (row 3).** Specs S8, S10, S11-6. Delegated: elixir-expert-developer wrote it, and a separate elixir-expert-developer verified it (S6). Done (`2578fd9`); evidence in L9.
  - Record the inbound message and enqueue the processing job in one transaction, so processing failures retry.
  - System replies (commands, cap) stay immediate TwiML.
- **U2 — Durable WhatsApp outbound (row 10).** Specs S8, S10, S12. Delegated: elixir-expert-developer wrote it, and a separate elixir-expert-developer verified it (S6). Done (`713b13b`); design in L11, evidence in L12 and L13.
  - Every REST send of the channel goes through an Oban job with retry and backoff: assistant replies, stage notices, the rate-limited notice and U1's resend notice. TwiML replies stay immediate.
  - A ledger records each reply chunk once (unique per recipient, source message and chunk). A chunk recorded as sent is never sent again. A crash between Twilio accepting a chunk and the ledger update can resend it once (documented window; Twilio's Messages API takes no idempotency key).
  - Chunks go out in conversation order.
  - No reply is lost when no relay process is running: the relay catches up from the ledger when it starts, and a periodic sweep enqueues committed replies no relay saw.
  - Job args carry ids only, and the login link is built at send time. Logs carry ids, statuses and Twilio error codes, never message text or phone numbers.
  - The 1,600-character chunks and the notice texts are unchanged.
  - Out of U2: the 45 s reply wait. It is the message buffer's `debounce_ms: 45_000` (config.exs:42), which the web UI shares.
- **U4 — Privacy and telemetry guardrails (rows 31 partial, 38, 39 partial).** Specs S8, S12. Delegated: elixir-expert-developer wrote it, and a separate elixir-expert-developer verified it (S6). Done (`a1c9670`); evidence in L14 and L15.
  - Telemetry metadata and logs carry ids only.
  - `filter_parameters` covers webhook fields.
  - Job logging never includes job arguments.
  - Untrusted text enters prompts as delimited data.
- **U3 — WhatsApp voice notes (rows 8, 14).** Specs S2, S8, S10, S11, S12. Delegated: elixir-expert-developer wrote it, and a separate elixir-expert-developer verified it (S6). Done (`aea9070`); design in L16, evidence in L17 and L18.
  - The webhook reads `NumMedia`, `MediaUrl0` and `MediaContentType0`. An audio note is recorded and enqueued in U1's intake transaction, so a duplicate `MessageSid` is still a no-op (S11-6). Non-audio media gets an immediate reply.
  - A transcription job downloads the media with Twilio authentication and enforces size and content-type limits. ffmpeg converts it to MP3 (mono, 16 kHz). WAV would pass MiMo's 10 MB base64 limit after about 3.9 minutes. A configurable maximum duration (default 5 minutes) rejects long recordings with a clear reply (S11-7).
  - A `Transcriber` behaviour has a MiMo-V2.5-ASR adapter that is separate from `mimo_client.ex`. Model, language (default `auto`) and limits come from config; the key and base URL come from `MIMO_API_KEY` and `MIMO_BASE_URL`.
  - The transcript is validated (non-empty text within a length limit) before it is used (S10). An empty transcript gets a reply (S11-5).
  - The job retries temporary errors (timeouts, 5xx) and snoozes on 429 (S11-9, S11-10). It cancels permanent ones with a reply to the sender through U2's outbound queue: unsupported format (S11-3), corrupted audio (S11-4), empty transcript, too long.
  - The transcript enters the conversation through U1's `InboundWorker`, exactly once per `MessageSid` (A3).
  - Audio is never stored: temporary files are deleted. Logs carry ids only.
  - Multiple speakers (S11-8): the documented API returns plain text without speakers, and it is used as is.
- **U5 — `.env.example`.** Spec S9. Inline (parent). Content ready at `/tmp/claude-1000/s/696480656074/scratchpad/env.example`. It waits for the user to copy it in, because `Edit(.env.*)` is denied; the parent commits it on `feat/whatsapp-voice-notes` afterwards.
  - The user copies the generated file, because `Edit(.env.*)` is denied.

**Blocked 🔧 rows (S8)**

| Row | Blocker |
|---|---|
| 9 | Needs row 16 and decisions D3/D12 |
| 19 | Needs row 18 |
| 21 | Needs row 20 |
| 24 | D10, Milestone 3 |
| 29/30/33/34, and the PostHog part of 39 | Sentry/PostHog work is uncommitted in the main working tree |
| 35 | Needs the workflow entities |
| 36 | The Sentry webhook, Milestone 2 |
| 6 | Production changes are a future plan (S3) |

**Remaining Milestone 1 work (new components; not authorized yet, decisions pending)**

| ID | Work | Decisions |
|---|---|---|
| N1 | Product Owner identity + routing | D3, D12 |
| N2 | Source events + workflow state machine | D2, D7 |
| N3 | Transcript reorganization role (MiMo-V2.6-Flash) | (S2) |
| N4 | CODEBASE_KNOWLEDGE.md + loader | D8 |
| N5 | Requirements Agent + the 4 states | — |
| N6 | Clarification loop | — |
| N7 | Specification versions + Markdown export | D9 |
| N8 | Approval gate | D12 |
| N9 | Retention for audio and transcripts | — |
| N10 | Local end-to-end checklist | — |

**Forecast:** authored lines per unit: T1 ~150, U1 ~250, U2 ~300, U4 ~200, U3 ~500. Each unit is its own PR, stacked on the previous one.

**Pull requests (stacked, each on the previous branch)**

| PR | Branch ← base | Commits |
|---|---|---|
| #16 | `docs/orchestrator-assessment` ← `whatsapp-twilio-channel` | `09d43ce` |
| #17 | `feat/oban-foundation` ← `docs/orchestrator-assessment` | `ab735da`, `41c3b5a` |
| #18 | `feat/whatsapp-durable-intake` ← `feat/oban-foundation` | `2578fd9`, `90e37c8` (1,042 changed lines: code 458, tests 499, docs 85; `size:exception`) |
| #19 | `feat/whatsapp-durable-outbound` ← `feat/whatsapp-durable-intake` | `713b13b`, `a0a67a4` (2,120 changed lines: code 988, tests 1,006, docs 126; `size:exception`) |
| #20 | `feat/privacy-telemetry-guardrails` ← `feat/whatsapp-durable-outbound` | `a1c9670`, `77aff26` (1,239 changed lines: code 349, tests 830, docs 60; `size:exception`) |
| #21 | `feat/whatsapp-voice-notes` ← `feat/privacy-telemetry-guardrails` | `aea9070`, `79a13b4` and this record (2,269 changed lines: code 946, tests 1,188, docs 135; `size:exception`). U5 joins this branch. |

## Log

- **L1 (2026-12-07) — user's original request, verbatim:**

~~~text
Analize the next prompt to verify step by step on the codebase and build a table as componenet ready, component to be upgraded or new entire implementation, so then we can work in plan for implementation and evaluate piece by piece the components to take decisions. ```
# MASTER PROMPT — Product Engineering Orchestrator

## 1. Mission

Act as a coordinated AI software engineering team responsible for implementing a **Product Engineering Orchestrator** inside the existing Elixir webserver.

The system must transform unstructured product inputs (voice notes, meeting notes and production errors) into comprehensive, validated and approved requirements documents that can be consumed by an army of AI coding agents.

The ultimate lifecycle is:

**Listen → Understand → Analyze → Clarify → Approve → Design → Implement → Test → Measure → Iterate.**

Do not build a separate platform. Extend the existing application and reuse its infrastructure and integrations wherever possible.

## 2. Existing infrastructure

The following tools and services are already available:

- WhatsApp
- Telegram
- Elixir webserver
- Twilio account
- Sentry
- Google Meet with AI meeting notes
- Microsoft Teams with AI meeting notes
- LLM API keys
- LLM subscription plan available inside the webserver

Preferred implementation technologies:

- Elixir for orchestration and backend services.
- Oban for asynchronous jobs, retries and scheduling.
- Existing application database for persistence.
- Existing LLM integrations for transcription, reasoning and structured generation.
- pgvector for semantic retrieval only if justified by the size of the knowledge base.
- PostHog for product analytics.
- OpenTelemetry for distributed tracing.

Before implementing anything, inspect the existing repository, dependencies, architecture, integrations, database schema, deployment configuration and testing conventions.

Do not assume these components are absent or introduce duplicates.

## 3. Agent responsibilities

Organize implementation into the following responsibilities.

### Agent 1 — Software Architect

- Inspect the existing codebase.
- Document the current architecture.
- Identify integration points.
- Define module boundaries and data contracts.
- Design the orchestration workflow.
- Identify security and scalability constraints.
- Review implementation plans from other agents.

### Agent 2 — Backend / Integration Engineer

Implement:

- Webhook endpoints.
- WhatsApp and Telegram ingestion.
- Twilio integration where applicable.
- Sentry webhook ingestion.
- Meet and Teams notes ingestion.
- Audio processing.
- Database persistence.
- Oban jobs.
- Workflow state management.

### Agent 3 — Requirements Intelligence Engineer

Implement the Requirements Agent.

Responsibilities:

- Extract product requirements from transcripts and issue descriptions.
- Generate product overviews.
- Identify actors, goals, constraints and business rules.
- Compare requirements with existing codebase knowledge.
- Identify missing definitions and contradictions.
- Generate clarification questions.
- Incorporate Product Owner answers.
- Generate complete requirements documents.
- Produce acceptance criteria and testing scenarios.

### Agent 4 — Coding Agent Orchestrator

Implement the interface that converts approved requirements into coding-agent tasks.

Responsibilities:

- Generate implementation plans.
- Identify dependencies.
- Split work into independently executable tasks.
- Define contracts between agents.
- Assign backend, frontend, architecture and QA responsibilities.
- Track agent execution status.
- Preserve traceability to the originating requirement.
- Prevent implementation of unapproved product decisions.

Do not assume a particular coding-agent execution framework exists. Inspect the repository and propose an adapter interface if necessary.

### Agent 5 — QA and Testing Engineer

Implement:

- Unit tests.
- Integration tests.
- Workflow tests.
- Acceptance tests.
- Regression scenarios.
- Validation of generated requirements.
- Validation of coding-agent output.

QA must validate actual implementation behavior, not merely trust agent completion reports.

### Agent 6 — Observability and Product Analytics Engineer

Implement pipeline monitoring and Product Owner analytics.

Responsibilities:

- Sentry integration.
- PostHog event instrumentation.
- OpenTelemetry tracing where appropriate.
- Pipeline performance metrics.
- LLM usage and cost tracking.
- Product usage metrics.
- Agent execution analytics.
- Product feedback and iteration dashboards.

## 4. Core architecture

Implement the following logical components:

1. Input Ingestion Layer
2. Audio Transcription and Normalization
3. Requirements Orchestrator
4. Codebase Knowledge Retrieval
5. Requirements Agent
6. Product Owner Clarification Interface
7. Specification Generator
8. Approval Gate
9. Coding Agent Dispatcher
10. QA and Validation
11. Monitoring and Product Analytics

The existing Elixir webserver must be the central orchestrator.

Use Oban for durable asynchronous workflows, retries and job scheduling if compatible with the current architecture.

Persist workflow states and intermediate results. Jobs must be resumable and idempotent.

## 5. Workflow A — Voice and meeting notes to requirements

### Input sources

Support:

- WhatsApp voice notes.
- Telegram voice notes.
- Audio received through Twilio where applicable.
- Google Meet AI meeting notes.
- Microsoft Teams AI meeting notes.

### Processing sequence

1. Receive the incoming event.
2. Store the original payload and source metadata.
3. Download audio securely when necessary.
4. Transcribe audio using the existing LLM audio API.
5. Preserve timestamps and speaker information when available.
6. Normalize all content into a common input format.
7. Generate an executive overview.
8. Extract detailed product requirements.
9. Retrieve relevant codebase knowledge.
10. Compare requested behavior with existing implementation.
11. Identify missing definitions, contradictions and assumptions.
12. Generate clarification questions.
13. Send questions through the original communication channel.
14. Persist Product Owner answers and decisions.
15. Repeat gap analysis when necessary.
16. Generate the comprehensive specification.
17. Request explicit Product Owner approval.
18. Generate implementation tasks and testing scenarios.
19. Dispatch approved tasks to coding agents.

### Required output

Generate:

- Product overview.
- Problem statement.
- Functional requirements.
- Non-functional requirements.
- Actors and user journeys.
- Business rules.
- Technical context.
- Dependencies.
- Assumptions.
- Open questions.
- Product Owner decisions.
- Acceptance criteria.
- Test scenarios.
- Implementation task breakdown.

## 6. Workflow B — Sentry issue to approved implementation

### Input

Receive Sentry issue webhooks containing relevant information such as:

- Issue ID.
- Error title.
- Exception details.
- Stack trace.
- Environment.
- Release.
- Affected transaction or feature.
- Occurrence information.

Respect Sentry permissions and avoid unnecessarily persisting sensitive payload data.

### Processing sequence

1. Receive Sentry webhook.
2. Deduplicate using the external issue identifier.
3. Persist issue metadata and source reference.
4. Classify the problem:
   - Bug.
   - Regression.
   - Performance.
   - Infrastructure.
   - Usability.
   - Other.
5. Retrieve relevant codebase knowledge.
6. Identify the affected modules and functionality.
7. Analyze possible causes.
8. Generate a proposed problem statement.
9. Identify expected behavior and missing definitions.
10. Ask the Product Owner for clarification when necessary.
11. Record decisions and priority.
12. Generate bug requirements.
13. Generate reproduction steps.
14. Generate acceptance criteria and regression tests.
15. Request approval.
16. Dispatch implementation tasks.
17. Validate the fix.
18. Monitor subsequent releases for recurrence.

IMPORTANT: A Sentry exception is evidence of a technical failure, not automatically a confirmed product requirement. The Requirements Agent must establish expected behavior before implementation.

## 7. Codebase Knowledge Document

Create or improve:

`CODEBASE_KNOWLEDGE.md`

It must document:

- Product architecture.
- Domain concepts.
- Modules and responsibilities.
- API contracts.
- Database entities and relationships.
- Authentication and authorization.
- Business rules.
- External integrations.
- Background jobs.
- Technical constraints.
- Testing conventions.
- Deployment architecture.
- Known technical debt.
- Existing limitations.

Treat this document as a version-controlled technical knowledge source.

The Requirements Agent must consult it before asking questions or proposing implementation.

If information is missing from this document, distinguish between:

- Missing technical documentation.
- Missing product definition.
- Existing functionality that can be reused.
- Technical conflicts with requested behavior.

Do not invent codebase capabilities.

Propose a mechanism to keep the document synchronized with significant architectural changes.

## 8. Requirements Agent — Mandatory behavior

The Requirements Agent must distinguish four requirement states:

- CONFIRMED: explicitly validated by the Product Owner.
- INFERRED: proposed by the agent but not confirmed.
- UNKNOWN: missing information requiring clarification.
- REJECTED: explicitly rejected by the Product Owner.

It must never silently convert inferred or unknown requirements into approved specifications.

### Gap analysis

Evaluate:

- Missing business rules.
- Undefined actors and permissions.
- Undefined input and output formats.
- Missing validation rules.
- Ambiguous user journeys.
- Error and recovery behavior.
- Performance constraints.
- Security requirements.
- Data retention requirements.
- Integration dependencies.
- Conflicts with existing architecture.
- Missing acceptance criteria.

### Clarification behavior

Ask concise, specific and actionable questions.

Questions should be prioritized by their impact on implementation.

Avoid asking the Product Owner for information that can be reliably retrieved from the codebase.

Group related questions when useful.

Persist every answer with:

- Requirement ID.
- Question.
- Answer.
- Timestamp.
- Source channel.
- Decision status.

Continue until the specification satisfies the required completeness criteria or the Product Owner explicitly accepts outstanding documented risks.

## 9. Product specification format

Every approved requirement must generate a versioned package.

Suggested structure:

`/product-specs/REQ-001/`

- `overview.md`
- `problem-statement.md`
- `requirements.md`
- `business-rules.md`
- `architecture.md`
- `acceptance-criteria.md`
- `implementation-tasks.md`
- `test-scenarios.md`
- `decisions.md`
- `traceability.md`

For Sentry issues use:

`/product-specs/BUG-001/`

Apply the same structure with appropriate bug-specific context.

### Required traceability

Every requirement must reference:

- Original source event.
- Transcript or Sentry issue.
- Relevant codebase documentation.
- Product Owner decisions.
- Acceptance criteria.
- Implementation tasks.
- Test scenarios.
- Resulting release or pull request where available.

Preserve specification versions and approval history.

## 10. Coding Agent Army

The orchestrator must transform approved specifications into executable work packages.

Define these logical agent roles:

### Architect Agent
Validates technical feasibility, boundaries and dependencies.

### Backend Agent
Implements backend modules, database changes, integrations and business logic.

### Frontend Agent
Implements user-facing interfaces and interactions when applicable.

### QA Agent
Creates and executes tests against acceptance criteria.

### Reviewer Agent
Reviews implementation quality, security, maintainability and specification compliance.

Agents must receive:

- Approved specification.
- Relevant codebase context.
- Assigned task.
- Explicit dependencies.
- Expected output.
- Acceptance criteria.
- Required tests.

Do not dispatch tasks with unresolved critical product decisions.

Prevent conflicting modifications by coordinating file ownership, dependencies and shared contracts.

Require code review and automated validation before considering work complete.

## 11. Testing scenarios

Implement automated tests for the following cases.

### Voice workflow

1. Valid WhatsApp voice note.
2. Valid Telegram voice note.
3. Unsupported audio format.
4. Corrupted audio.
5. Empty transcription.
6. Duplicate webhook.
7. Long recording.
8. Multiple speakers.
9. LLM timeout.
10. Transcription retry.

### Requirements workflow

1. Complete request with no missing definitions.
2. Request with multiple ambiguous requirements.
3. Request conflicting with existing business rules.
4. Request involving an existing feature.
5. Missing technical documentation.
6. Missing product definition.
7. Product Owner answers all questions.
8. Product Owner answers only some questions.
9. Product Owner rejects a proposed requirement.
10. Product Owner changes a previously approved decision.
11. Specification approval.
12. Attempt to dispatch an unapproved specification.

### Sentry workflow

1. New Sentry issue.
2. Duplicate Sentry issue.
3. Regression in a new release.
4. Issue with incomplete stack trace.
5. Infrastructure issue.
6. Bug requiring Product Owner clarification.
7. Issue already resolved.
8. Fix followed by successful release.
9. Regression after release.

### Coding agent workflow

1. Valid approved specification.
2. Missing dependency.
3. Conflicting agent tasks.
4. Agent execution timeout.
5. Agent failure and retry.
6. QA rejection.
7. Successful implementation.
8. Pull request linked to original requirement.
9. Attempted implementation of rejected requirements.

### Security tests

- Unauthorized webhook requests.
- Invalid signatures.
- Secret leakage.
- Prompt injection in transcripts and issue descriptions.
- Cross-user data access.
- Unauthorized Product Owner approval.
- Sensitive information in logs and analytics.

## 12. Monitoring and Product Owner Analytics

Implement two separate analytical perspectives.

### A. Engineering Pipeline Dashboard

Track:

- Requests received by source.
- Transcription success rate.
- Requirements processing time.
- Number of missing definitions.
- Average clarification rounds.
- Time waiting for Product Owner approval.
- Specification approval rate.
- LLM token usage and cost.
- Cost per requirement.
- Agent execution duration.
- Agent success and failure rate.
- QA pass rate.
- Deployment success rate.
- Post-release regressions.

### B. Product Owner Dashboard

Use PostHog to measure:

- Daily, weekly and monthly active users.
- Feature adoption.
- User activation.
- Conversion funnels.
- Retention.
- Churn.
- Feature usage frequency.
- User journey drop-offs.
- Feedback and recurring requests.
- Error rates by feature.
- Impact of releases.

Connect product changes to their original requirements wherever possible.

### Event taxonomy

Instrument events including:

`requirement.received`

`requirement.transcribed`

`requirement.analyzed`

`requirement.gaps_detected`

`requirement.clarification_requested`

`requirement.clarification_answered`

`requirement.approved`

`agent.execution_started`

`agent.execution_completed`

`agent.execution_failed`

`test.execution_completed`

`release.deployed`

`feature.first_used`

`feature.used`

`user.retained`

Use consistent identifiers and event properties.

Never send raw transcripts, credentials, secrets or sensitive user content to analytics.

### Observability

Use:

- Sentry for exceptions and release health.
- Oban monitoring for background jobs.
- OpenTelemetry for distributed traces.
- PostHog for product analytics.
- An internal administration interface for workflow state and agent costs.

## 13. Database and workflow requirements

Inspect the existing database before proposing migrations.

At minimum, model the following logical entities:

- SourceEvents.
- Transcriptions.
- Requirements.
- RequirementDecisions.
- ClarificationQuestions.
- Specifications.
- SpecificationVersions.
- ApprovalRecords.
- AgentTasks.
- AgentExecutions.
- TestExecutions.
- Releases.
- UsageMetrics.

Implement:

- Idempotency.
- Durable state transitions.
- Retry policies.
- Audit history.
- Correlation IDs.
- Workflow cancellation.
- Failure recovery.
- Access control.
- Data retention policies.

Avoid storing duplicate source payloads unnecessarily.

## 14. Implementation strategy

Do not attempt to implement everything simultaneously.

Use these milestones:

### Milestone 1 — Voice to approved specification

Implement:

- WhatsApp or Telegram ingestion.
- Audio transcription.
- Requirements Agent.
- Codebase knowledge retrieval.
- Clarification conversation.
- Product Owner approval.
- Specification generation.
- Test scenario generation.

This is the first end-to-end success criterion.

### Milestone 2 — Sentry to approved bug specification

Implement:

- Sentry webhooks.
- Issue classification.
- Codebase analysis.
- Product Owner clarification.
- Bug specification.
- Regression scenarios.

### Milestone 3 — Coding agent orchestration

Implement:

- Task generation.
- Dependency management.
- Agent dispatch.
- Execution tracking.
- QA validation.
- Pull request traceability.

### Milestone 4 — Analytics and continuous iteration

Implement:

- PostHog.
- Pipeline dashboards.
- Usage analytics.
- Agent cost analytics.
- Release impact measurement.
- Feedback-driven prioritization.

## 15. Execution instructions

Before writing code:

1. Inspect the repository.
2. Produce a concise architecture assessment.
3. Identify existing reusable integrations.
4. Identify missing infrastructure.
5. Produce an implementation plan with dependencies.
6. Identify risks and unresolved decisions.
7. Propose database changes.
8. Define the first milestone's acceptance criteria.

Then implement incrementally.

Do not rewrite working infrastructure without justification.

Do not introduce unnecessary dependencies.

Do not hardcode LLM providers.

Use configuration and environment variables for integrations and secrets.

Use structured outputs and validate all LLM-generated data before persistence.

Implement tests alongside features.

Update technical documentation as implementation progresses.

Report actual implementation status, not intended status.

If an architectural decision is ambiguous, present the options and recommendation rather than silently making a high-impact product decision.

## 16. Definition of Done

The project is considered successful when:

1. A Product Owner can send a WhatsApp or Telegram voice note.
2. The system transcribes and understands the request.
3. The Requirements Agent generates an overview and detailed requirements.
4. The agent consults the codebase knowledge document.
5. Missing definitions are detected.
6. The system asks clarification questions through the original channel.
7. Product Owner answers are persisted.
8. The system generates a comprehensive requirements specification.
9. The Product Owner explicitly approves it.
10. The system generates implementation tasks and testing scenarios.
11. Coding agents can consume the approved package.
12. QA can validate implementation against acceptance criteria.
13. Sentry issues can enter the same requirements process.
14. Pipeline health and agent execution are measurable.
15. Product usage and feature adoption are measurable through PostHog.
16. Requirements, implementation, tests and releases remain traceable.

## 17. First task to execute

Start with repository inspection.

Return:

1. Current architecture overview.
2. Existing integrations that can be reused.
3. Missing components.
4. Proposed module structure.
5. Proposed database changes.
6. Proposed event contracts.
7. Milestone 1 implementation plan.
8. Security and operational risks.
9. Testing strategy.
10. Estimated implementation effort and dependencies.

**Do not begin with a large refactor. First establish the smallest viable end-to-end workflow: Voice Note → Requirements Agent → Clarification → Product Owner Approval → Implementation Specification + Test Scenarios.**

The Product Owner is the final authority on product behavior. The Architect is responsible for technical coherence. Coding agents are responsible for implementation. QA is responsible for independent validation.
```
~~~

- **L2 (2026-12-07) — user, verbatim:**

~~~text
Ok, add TElegram as non-existent feature and not into this plan. MiMo subscriotiop has models like ```
MiMo-V2.6-Pro
NEW
MiMo-V2.6-Flash
NEW
MiMo-V2.6-Pro-UltraSpeed
NEW
Voice Models

MiMo-V2.5-ASR
MiMo-V2.5-TTS
MiMo-V2.5-TTS-VoiceClone
MiMo-V2.5-TTS-VoiceDesign
``` so include into the plan the right model to get the voice note and get the text to be reorganized. We can run the webser locally for testing purposes and take the prod changes for a future plan. Place the table updated in a .md doc in the root of the project. Go ahead with D1 but before write an overview of the tasks. For all the work ask @/home/phonnz/.claude/agents/elixir-expert-developer.md or @/home/phonnz/.claude/agents/phoenix-liveview-expert.md for architecture opinion or properly writing the implmementation.
~~~

- **L3 (2026-12-07) — user, verbatim:**

~~~text
When finished commit PR. Then go ahead with all the Upgrades coolaborating with the agents I mentioned previously. Update the .env.example to list all the required tokens or keys.
~~~

- **L4 (2026-12-07) — evidence.**
  - A read-only mapping plus a parent spot check classified 40 components (see the assessment). Verified directly:
    - The webhook reads only From/Body/MessageSid (twilio_webhook_controller.ex:27).
    - The only LLM keys are `MIMO_*`.
    - The runtime image has no claude/codex/ffmpeg.
    - `fly.toml` scales to zero.
    - CI (`.github/workflows/fly.yml`) never runs `mix test`.
  - On this branch, Sentry and PostHog exist only as uncommitted changes in the main working tree. Sentry was merged to main in PR #13.
- **L5 (2026-12-07) — architecture opinion (elixir-expert-developer, read-only), adopted:**
  - **Version and engine:** Oban `~> 2.24` (Hex latest is 2.24.2). Basic engine, Postgres notifier.
  - **Queues:** each is added with its first worker (intake, transcription, llm, outbound).
  - **Plugins:** Pruner keeps jobs 7 days. Lifeline uses `rescue_after` 30 min, which must exceed the longest worker timeout.
  - **Tests:** `testing: :manual` plus `use Oban.Testing` in DataCase/ConnCase.
  - **Supervision:** right after Repo and PubSub, never inside `prod_child()`.
  - **Idempotency:** a DB unique constraint plus `Oban.insert` in the same `Ecto.Multi`. Oban's `unique:` is only a secondary guard.
  - **Job args:** ids only.
  - **Workers:** define `timeout/1`, `max_attempts` 3–5, backoff with jitter, `{:cancel, _}` for permanent errors and `{:snooze, _}` for 429.
  - **D7:** recommended a new Oban-driven `Fullstack.ProductEngineering` context.
  - **ASR adapter:** a separate `Transcriber` behaviour, because `LLM.Backend.chat_completion/2` takes chat messages, not audio.
  - **Anti-patterns not to copy:**
    - bare `spawn` (agent_server.ex:25)
    - insert-before-process dedupe (channels.ex:25-41)
    - `Task.async` inside a GenServer with lazy resume (conversation.ex:979-983)
    - `String.to_atom` on dynamic input (home_live/index.ex:52)
    - scattered `Application.get_env` reads
    - silent config fallbacks (conversation.ex:982-983)
    - `Process.sleep` in production code (transactions.ex:24, financial.ex:150)
- **L6 (2026-12-07) — MiMo-V2.5-ASR documentation:**
  - **Request:** `POST {base}/chat/completions` with model `mimo-v2.5-asr`. Audio is a base64 data URL in `input_audio.data`, or plain base64 plus `format`. Options go in `asr_options.language`, which accepts `auto`, `zh` or `en`. Auth uses the `api-key` header.
  - **Formats:** only wav and mp3 are accepted.
  - **Limits:** the base64 string can be at most 10 MB. 8K context, 2K output tokens.
  - **Pricing:** $0.074 per audio hour; 100 RPM.
  - **Not documented:** the response shape, timestamps and speakers.
  - Sources: https://mimo.mi.com/docs/en-US/quick-start/usage-guide/audio/Speech-Recognition, https://mimo.mi.com/models/zh-CN/mimo-v2.5-asr
- **L7 (2026-12-07) — decisions:**
  - **Worktree (A2):** work happens in a separate worktree so the main tree's uncommitted changes stay untouched.
  - **Delivery:** stacked PRs on PR #15, since every unit needs its code.
  - **`.env.example`:** the deny rules `Read(.env.*)`/`Edit(.env.*)` block the tools, so the parent writes the content to a scratch file and the user copies it.
  - **Commits:** they follow the user rule of no AI attribution.
- **L8 (2026-12-07) — T1 evidence (`ab735da`).**
  - **Baseline at `09d43ce`:** 877 tests, 1 failure: the `conversation_pipeline_test.exs` "five adopted events" test. It is flaky: it failed in 2 of 3 runs before any change.
  - **RED:** the new test file failed to compile (`Oban.Worker is not loaded`).
  - **GREEN:** 6 tests, 0 failures. Full suite, writer: 883 tests with only that flake failing. Full suite, verifier: 883 tests, 0 failures.
  - **Verifier, read-only, on a scratch database:**
    - All 18 migrations apply from zero, installing Oban schema 14.
    - Rolling back the Oban migration removes `oban_jobs`, `oban_peers` and `oban_job_state`, and re-applying restores them.
    - A real queue outside manual mode drives jobs to `completed`, `retryable` (on `{:error, _}`) and `cancelled` (on `{:cancel, _}`).
    - Boot fails with `ArgumentError` when the Oban config is missing.
    - Verdict: S3, S5 and S10 pass, no blockers.
  - **Advisories adopted:** the migration is pinned to `Oban.Migration.up(version: 14)`, and `use Oban.Testing` moved above the ConnCase import comment. Rechecked: formatting, rollback and re-migrate, and 17 tests pass.
  - **Advisory for the production plan:** the Oban migration must run before Oban boots in a deployed environment. Fly's release command already runs migrations.
  - **Risk:** item 1 (new reversible migration), item 5 (new dependency; Oban starts in every environment).
- **L9 (2026-12-08) — U1 evidence (`2578fd9`).**
  - **RED, written first:** the webhook tests failed 5 of 14:
    - no job was enqueued;
    - a crash left the inbound row;
    - an error tuple left the inbound row;
    - the bare-command and duplicate cases had no job.
    The worker tests failed 12 of 12 at compile time; the retry, cancel and final-failure cases have no per-test behavioral RED.
  - **GREEN, writer:** 56 channel and webhook tests passed, with these behaviors:
    - a retry after `{:error, :exit}` forwards exactly once;
    - a second run after success sends nothing;
    - the final failure sends the resend text with no message text in the log.
  - **Parent corrections:**
    - the T1 queue test now asserts `queues[:default] == 5`;
    - the login URL builder is a config MFA (`config :fullstack, Fullstack.Channels.WhatsApp, login_url: {FullstackWeb.WhatsAppLoginController, :login_url}`), removing the lib→web dependency.
  - **Verifier, first round:** three blockers.
    - **M3:** moving the job insert after the commit broke no test.
    - **M6:** the raise log printed frame arguments, which held the message text.
    - **Race:** two first messages of one new sender produced a 500.
  - **Correction batch:**
    - a NUL-byte body makes `Oban.insert` raise and pins the full rollback;
    - raise-path frames keep arity only;
    - `resolve_identity/3` takes `pg_advisory_xact_lock` per sender, replacing the unique-violation recovery that could not work once Postgres aborts the outer transaction;
    - new test `whatsapp_race_test.exs`: 15 senders, each sending two concurrent first messages.
  - **Recheck (verifier):** all three FIXED.
    - Re-applying M3 fails 1 of 4 tests.
    - Re-applying M6 fails 1 of 15.
    - Removing the lock fails the race test in 7 of 9 runs; it passed 3 of 3 with the lock.
    - Tracked tables are at 0 rows after every run.
  - **Parent re-run:** 67 channel, webhook and Oban tests, 0 failures. Compile warnings: 4, all in files U1 does not touch (`llms/client.ex`, two storybook files, `async_result`).
  - **Full suite (writer, after the batch):** 906 tests, 0 failures.
  - **Advisory:** the race test is a probabilistic guard (about 7 in 9 detections).
  - **Accepted window:** a crash between `start_or_resume/3` and `forwarded_at` re-enqueues the text once (at-least-once). Closing it needs an idempotency key inside `Fullstack.JidoMarketAgents`.
  - **Risk:** item 1 (nullable `forwarded_at` column, reversible), item 3 (`receive_message/1` lost its `login_url:` option; the webhook controller is the only caller), item 4 (one transaction, the advisory lock, queue concurrency).
- **L10 (2026-12-08) — user, verbatim:**

~~~text
go ahead with U2 when U1 is done
~~~

- **L11 (2026-12-08) — U2 design (parent, from reading the code; the writer may deviate if it records why).**
  - **Evidence:**
    - Replies are broadcast only after they commit (the commit gate, conversation.ex:1114).
    - The broadcast carries in-memory maps without database ids (conversation.ex:318, 1645). So the relay treats a broadcast as a wake-up only, reads the persisted messages through `Conversations.list_messages/1` (which owns the ordering, conversations.ex:605), and keys the ledger on the message id.
    - One reply is never persisted: the provider-free fallback whose commit failed (conversation.ex:1512). WhatsApp will not get it (accepted).
  - **What to send:**
    - Intake creates every WhatsApp conversation (whatsapp.ex:122), so every assistant message in one is a reply for WhatsApp. The web UI mirrors the same conversation, as the relay already does.
    - The migration gives existing history `skipped` ledger rows, so nothing from before U2 is resent.
  - **Mechanism:** a ledger row per chunk (and per notice). One flush job per conversation sends the pending rows in order on queue `whatsapp_outbound` with concurrency 1. The relay enqueues on every broadcast and once when it starts. A one-minute cron sweep covers replies no relay saw.
  - **Bound:** the sweep expires pending rows older than 24 h (WhatsApp's free-form window) instead of retrying them forever.
  - **Production plan (S3):** ordering across several nodes needs a per-conversation lock.
  - **Rejected:**
    - **An outbox inside `Fullstack.JidoMarketAgents`:** the dependency points the wrong way, and conversation.ex has uncommitted work in the main tree.
    - **An always-on relay per conversation:** it needs a boot task and crash handling for the same guarantee.
    - **The sweep alone:** at least a minute of extra latency.
- **L12 (2026-12-08) — U2 writer evidence (elixir-expert-developer; uncommitted, verification pending).**
  - **Deviations from L11:**
    - **Flush job:** inserted whenever any row is pending, so a lost job is replaced.
    - **Notices:** take the same per-conversation lock.
    - **Old messages:** a message already older than 24 h with no row gets an `expired` row.
    - **Job bound:** a job sends at most 20 rows, then queues a follow-up. `timeout/1` is 10 min.
    - **Error labels:** 5xx → `{:error, :twilio_unavailable}`; transport error → `{:error, :twilio_unreachable}`; 429 → snooze 30 s; any other 4xx → the row is `failed` with `twilio_<code>` or `http_<status>`.
  - **RED, then GREEN:**
    - `outbound_test`: 13/13 RED, then GREEN.
    - `outbound_worker_test`: 16/16 RED against a stub worker, then GREEN.
    - `relay_test`: 11/11 RED (old options), then GREEN.
    - `inbound_worker_test`: 6/14 RED, then 14/14 GREEN.
    - `outbound_sweep_worker_test`: 8/8 RED, then GREEN.
  - **Differential against `2578fd9`:** the chunker is identical on 19 inputs (1600/1601/5000 characters, no whitespace, multi-byte), and every notice text is identical.
  - **Parent:**
    - The webhook controller test was outside the writer's surfaces. I applied the writer's patch: drain `whatsapp_outbound` before asserting the reply.
    - Channel, webhook and Oban tests: 105, 0 failures.
  - **Full suite (944 tests):** the async phase hits DB pool queue timeouts under machine load (load average ~14 on 16 cores). The baseline `2578fd9` does it too: 0, 0, 1, 1, 11 and 23 failures in 6 runs.
  - **Size:** 2,073 changed lines (code 988, tests 1,006, docs 79), so `size:exception`. Splitting out the sweep would still leave a core slice well over 400.
  - **Risk:**
    - item 1: new table plus a backfill into it only; `down` drops it;
    - item 3: `Relay.ensure_started/2` options changed (InboundWorker is the only caller), and `Relay.chunk/1` moved to `Outbound.chunk/1`;
    - item 4: per-conversation advisory lock, queue concurrency 1, job uniqueness, the at-least-once send window;
    - item 5: Cron plugin and a new queue in the base config.
- **L13 (2026-12-08) — U2 independent verification (elixir-expert-developer, scratch copy and DB): no blockers.**
  - **Migration:** the backfill wrote `skipped` rows only for the active WhatsApp conversation's assistant messages. `down` drops the table and a re-migrate is clean. Nothing from history was sent.
  - **At most once:** 12 concurrent enqueue, sweep and relay catch-up callers produced one row per chunk, in order, and one flush job (6 of 6 runs). Sequential flushes never resend.
  - **Order:** a 4000-character reply goes out as 3 chunks, then the next reply. That holds across a 5xx retry.
  - **Errors:**
    - 5xx: the retry sends only the remaining rows;
    - 429: snoozes 30 s;
    - 400 with code 63016: the row is marked `twilio_63016` and the next row is still sent;
    - transport error: `:twilio_unreachable`;
    - missing identity: cancelled.
  - **No reply lost:** the sweep sends a reply committed with no relay. A relay started later sends nothing more, and a discarded job is re-queued.
  - **Privacy:** a secret text and a phone number never reached logs, job args, ledger rows or Oban's `errors`. The stage-notice link appears only in the sent body.
  - **Preserved:** the chunker matches the base over 405 inputs, and every text is identical.
  - **Expiry and sweep:** rows older than 24 h expire. The sweep makes 2 queries whatever the number of senders.
  - **Suites:** focused run 105/0; full suite 944/0; U1 race test 3 of 3 passed.
  - **Advisories:**
    - **A1:** two parallel flushes send twice. That is the documented multi-node case; queue concurrency 1 is the only guard today.
    - **A2:** replies to messages typed on the web UI now always reach WhatsApp (within 24 h). The base relay did this only while running. This was accepted in L11.
    - **A3:** a rolling deploy could resend replies sent by old-code relays (production plan, S3).
    - **A4:** 401, 403 and `not_configured` mark rows failed for good; the base also dropped them.
    - **A5:** concurrency 1 serializes sends globally.
    - **A6:** a test-harness ownership error in a parallel relay test.
    - For the production plan: A1, A3 and A5 need a per-conversation lock; A4 could re-queue on credential errors.
- **L14 (2026-12-08) — U4 writer evidence (elixir-expert-developer; uncommitted, verification pending).**
  - **Built:**
    - `message_buffer.ex` emits `bytes`/`map_keys` instead of the raw message.
    - `AgentTelemetry.emit/3` drops content keys centrally, which also covers `evaluate.ex:210-217`, a file I may not edit. Spans log `reason_label/1` and arity-only stacktraces.
    - `filter_parameters`: Phoenix matches by case-sensitive substring and its default is `["password", "token"]`. Both are kept, and secrets plus Twilio PII fields are added.
    - `Fullstack.ObanLogger` logs ids, state, duration and an error label only. Oban's default logger is not attached.
    - `UntrustedText.wrap/1` (`<untrusted_data>`, with `<` neutralized inside) and `instruction/0` are used by all five agent prompt builders. Parsing is unchanged.
  - **Opinion:** central redaction in `emit/3` (a denylist, so unknown keys stay visible). Delimiters are a mitigation; output schema validation is the real guard.
  - **RED, then GREEN:**
    - telemetry: 9 RED, 28 GREEN;
    - the `filter_parameters` webhook test failed on `"Body" => "I sell…"`, then passed;
    - ObanLogger: 6/7 RED, then 7/7;
    - UntrustedText: 8/8 RED, then GREEN;
    - agent prompt tests: 12 RED, then 90 GREEN.
  - **Differential against `a0a67a4`:** the prompts are identical apart from the delimiters and the instruction sentence. 12 of 13 reporter lines are byte-identical; the 13th is the intended payload removal.
  - **Parent:** three test files outside the writer's surfaces now key their stubs on `UntrustedText.wrap(message)`: `facade_send_message_test.exs`, `conversation_persistence_test.exs`, `jido_market_agents_test.exs`. Full suite: 987 tests, 1 failure: a `ConversationPipelineTest` 100 ms `refute_receive` window that passes 3 of 3 alone and 40/40 as a file (a load flake).
  - **Gaps:** these files have uncommitted work in the main tree, so U4 cannot edit them:
    - `conversation.ex:1474,1477` (debug log of the extraction summary);
    - `conversation.ex:909-911,1721-1728` (`inspect(reason)`);
    - `mimo_client.ex:49-52,56` (provider error-body excerpt);
    - `llms/agent_server.ex:26` (logs the question).
  - **Open decision:** the endpoint's info log prints `/whatsapp/login/:token`, so the single-use 15-minute token reaches logs. Either keep it, or move the token out of the URL.
  - **Risk:** item 2 (security guards), item 3 (LLM request framing and telemetry metadata shape), item 5 (boot-time handler and config).
- **L15 (2026-12-08) — U4 independent verification (elixir-expert-developer, scratch copy and DB): no blockers.**
  - **Telemetry:** a marker in the user text never reached any event, across a provider exit, a function-clause raise, error tuples and a researcher crash. Every event kept `:conversation_id`. The baseline leaked in all 5 scenarios.
  - **Reporter:** 8 of 53 lines differ, all intended removals.
  - **`filter_parameters`:** a real signed webhook at debug level shows `[FILTERED]` for all 11 PII fields. The sids stay readable, the webhook returns 200, and a forged signature still returns 403.
  - **ObanLogger:** 15 failure modes, none leaked the marker. It is the only Oban handler, and `attach/0` is idempotent.
  - **UntrustedText:** a 40-input fuzz always kept exactly one outer pair of delimiters. The only prompt builders left unwrapped are in files with main-tree work: `llms/client.ex:5-8` (Ollama) and `llms/agent_server.ex:26`.
  - **Differential:** the model-facing messages match the base apart from the framing; message counts are 3, 2, 2, 2 and 2.
  - **Suites:** focused 624 tests, 0 failures; full 987 tests, 0 failures, at load average ~1.
  - **Advisories:**
    - Ecto debug logs show the phone number.
    - Elixir's `Task` crash report prints stacktrace args, as at the base.
    - Unicode confusables and zero-width characters inside the tag are not neutralized (hygiene, not a guarantee).
    - Oban logs invalid worker return shapes itself.
    - `To` and `Address` over-filter by substring.
- **L16 (2026-12-08) — U3 design (parent; the writer may deviate if it records why).**
  - **Webhook:** the controller (twilio_webhook_controller.ex:30) passes only From, Body and MessageSid today. It adds the media fields, and `receive_message/1` takes an optional media map.
  - **Intake:** an audio note follows U1's transaction (dedupe row, identity, commands, active conversation) and inserts a `TranscriptionWorker` job. The job args are ids plus the media URL and content type, with no credentials.
  - **Handoff to the conversation:**
    - On success, one transaction sets a new `transcribed_at` marker on the inbound row (only when it is null) and inserts U1's `InboundWorker` job with the transcript as its text.
    - A retried transcription job therefore never enqueues the text twice, and the existing `forwarded_at` marker keeps the forward idempotent.
  - **Audio:**
    - The download uses Req with basic auth. Req drops the auth header on a redirect to another host, which is how Twilio media redirects to storage.
    - ffprobe reads the duration and ffmpeg converts to MP3 at 64 kbps; 5 minutes is about 3.2 MB as base64. Both work on temp files deleted in `after`.
    - The local ffmpeg has libmp3lame and libopus. The production image has no ffmpeg (L4); that belongs to the production plan.
    - Tests can generate a short OGG/Opus fixture with ffmpeg, so no binary fixtures need committing.
  - **ASR:**
    - The request follows L6 (`input_audio` data URL, `asr_options.language`, `api-key` header). The response is assumed to be OpenAI-compatible (`choices[0].message.content`), since it is undocumented (L6).
    - Anything else is `:invalid_response`. 2K output tokens is roughly 10 minutes of speech, so a 5-minute limit leaves margin.
  - **Replies:** new notice keys in U2's ledger (voice failed, voice too long, unsupported media), sent through the outbound queue. The text-only reply changes to mention voice notes.
  - **Risk A4:** Spanish is unverified for MiMo ASR, and checking it live needs the user's API key. That is the user's decision (no live calls without authorization).
- **L17 (2026-12-08) — U3 writer evidence (elixir-expert-developer; uncommitted, verification pending).**
  - **Deviations from L16:**
    1. Text sent with media stays text. That keeps captions working as before.
    2. A fourth notice, `voice_empty`.
    3. `Twilio.download_media` sends credentials only to https `api.twilio.com` (`:media_hosts`), because the URL comes from a webhook parameter.
    4. ffprobe must find an allow-listed container with an audio stream. Both tools run with `-protocol_whitelist file`.
    5. The default base URL is the subscription endpoint `MimoClient` already uses; the ASR docs show `api.xiaomimimo.com/v1`.
    6. Control characters are dropped from transcripts; a NUL breaks `Oban.insert`.
    7. A missing identity is cancelled downstream by `InboundWorker`.
  - **Opinion:**
    - The `transcribed_at` + `InboundWorker` handoff is the right seam.
    - The transcript stays in the job args for 7 days (Pruner). N9 should move it to a column.
    - ffmpeg has no OS-level kill. It is bounded by the 16 MB cap and the 3-minute job timeout.
  - **RED then GREEN:**
    - `Audio`: 12/12 RED, then GREEN.
    - `MimoASR`: 11/11 RED, then GREEN.
    - `Transcription`: 11/11 RED, then GREEN.
    - `download_media`: 5/11 RED, then GREEN.
    - Voice notices: 1/3 RED, then GREEN.
    - `receive_message` with media: 6/11 RED, then GREEN.
    - The worker and the controller were written with the intake, so they have no RED of their own. Mutation checks stand in for it: ignoring media fails 2 tests, a handoff without the marker 3, disabled notices 11, a kept tmp dir 4, any media host allowed 1, ASR timeout not retried 3, voice ignored at intake 4.
  - **Tests:**
    - Channels, transcription and webhook: 184 tests, 0 failures. The parent re-ran them with the same result.
    - Full suite: 1069 tests, 0 failures.
    - Warnings: 4, the baseline.
    - The migration rolls back and re-applies.
  - **Differential against `77aff26`:** signed text, duplicate, command, empty, image, unsigned, missing-`From` and cap requests give the same TwiML, jobs and rows. The only difference is the intended text-only wording: "For now I can only read text messages and voice notes. Please send your answer as text or as a voice note."
  - **Config:**
    - `config :fullstack, Fullstack.Transcription`: adapter, model `mimo-v2.5-asr`, language `auto`, 300 s, 16 MB, 8000 characters.
    - Queue `whatsapp_transcription: 2`.
    - Env: `MIMO_API_KEY` and `MIMO_BASE_URL`, read in `runtime.exs` outside prod. No new variables.
    - The host needs `ffmpeg` and `ffprobe`.
  - **Gaps for the user:**
    - The wording of the replies.
    - An image sent with a caption is still forwarded as text, without telling the sender the image was ignored.
    - Spanish is unverified (A4).
    - The ASR response shape is assumed.
  - **Risk:**
    - item 1: a nullable column;
    - item 2: credentials go to a URL from the webhook; untrusted media goes through ffmpeg;
    - item 3: the `receive_message/1` input and the reply wording;
    - item 4: the conditional marker in the handoff;
    - item 5: a new queue and a host dependency on ffmpeg.
- **L18 (2026-12-08) — U3 independent verification (elixir-expert-developer, scratch copy and DB): no blockers.**
  - **Credentials:** 17 hostile media URLs were rejected with no request made. On a redirect to another host, port or scheme, Req sends no `Authorization` header. The 16 MB cap halts a real Finch download with or without `content-length`.
  - **ffmpeg:** hostile inputs (HLS or concat playlists pointing at `file:///etc/passwd` or http, SDP, DASH, 0 bytes, random bytes, a PNG sent as `audio/ogg`, truncated Opus) are all classified `corrupted` or `unsupported`. A canary listener got 0 hits, and no temp dir was left behind.
  - **S11:** cases 1 and 3–10 pass end to end through the signed webhook. Three concurrent performs of one job hand off exactly once.
  - **ASR contract:** the request matches the official doc. The 10,000,000-byte base64 cap is enforced. Malformed responses map to `:invalid_response`.
  - **Preserved:** 16 signed text and media steps match the base, apart from the intended wording.
  - **Suites:** focused 184 tests, 0 failures. Full 1,069 tests, 1 failure: the known `ConversationRehydrationTest` flake, which passed 2 of 2 alone.
  - **Advisories:**
    - Oban's job-timeout exit skips the `after` cleanup and leaves the ffmpeg OS process running (bounded by the 300 s check). Fix: a Task with a timeout and kill.
    - Oban's raw job telemetry carries `InboundWorker` args, which hold the transcript or text (since U1). `ObanLogger` does not log them, and they stay in `oban_jobs` for 7 days (N9).
    - A Twilio redirect to `file://` raises and retries 5 times. A redirect to http is followed without credentials; following https only would close that.
    - The MiMo block in `runtime.exs` sits under `config_env() != :test`, like the Twilio block above it.
    - A malformed-JSON error body is retried instead of cancelled.
- **L19 (2026-12-08) — status.**
  - T1, U1, U2, U4 and U3 are delivered in stacked PRs #17–#21 on top of #16 and #15.
  - U5 waits for the user to copy `.env.example`.
  - **Open decisions for the user:**
    - commit the Sentry/PostHog work in the main checkout, which unblocks rows 29, 30, 33, 34 and 39;
    - the login token in the URL path, which the endpoint's info log prints (L14);
    - a live check of Spanish against MiMo ASR with the user's key (A4);
    - the reply wording (L17).
  - N1–N10 are not authorized yet.
