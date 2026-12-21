# WhatsApp channel (Twilio)

WhatsApp users talk to the same JidoMarketAgents conversation pipeline as the
Business Discovery web UI (`/business-discovery/evaluate`).

## How a message flows

1. Twilio posts the inbound message to `POST /webhooks/twilio/whatsapp`.
2. `FullstackWeb.TwilioWebhookController` rejects the request with 403 unless
   `X-Twilio-Signature` is valid, then answers right away with TwiML.
3. `Fullstack.Channels.WhatsApp` runs the synchronous phase in **one database
   transaction**:
   - records the `MessageSid`; a `MessageSid` it has already recorded gets
     empty TwiML and no side effect;
   - finds the sender, or creates a user for a new number
     (`wa-<digits>@whatsapp.invalid` with a random password), up to
     `max_new_per_hour` new senders per hour;
   - handles `/start`, `/nuevo` and `/new`: alone they clear the active
     conversation, followed by text they start a new conversation with that text;
   - creates the active conversation when the sender has none;
   - inserts a `Fullstack.Channels.WhatsApp.InboundWorker` Oban job (queue
     `whatsapp_inbound`) carrying the ids and the text.

   Everything commits together or not at all. An error tuple rolls the
   transaction back and replies with "Something went wrong on our side.
   Please send your message again."; an exception rolls it back and answers
   500. Either way Twilio's retry of the same `MessageSid` is processed as
   new. The new-sender cap, the "text and voice notes only" notice (a message
   with no text and no audio, such as an image) and the bare-command
   acknowledgement are immediate TwiML and enqueue nothing.
4. `InboundWorker` forwards the text: it starts the conversation's `Relay`
   first (so it listens before any reply is broadcast) and then enqueues the
   text through `Conversations.start_or_resume/3`. Transient errors retry
   with exponential backoff (5 attempts, 30 s timeout); permanent ones (the
   message, identity or conversation no longer exists) are cancelled. A
   `forwarded_at` marker on the inbound row stops a retried job from
   enqueueing the text twice. When the last attempt fails, the sender gets
   the "please send your message again" text. Neither job args nor message
   text are logged.
5. Replies go out through a durable queue, never directly from a process:
   - `Fullstack.Channels.WhatsApp.Relay` listens on the conversation topic.
     A broadcast is only a wake-up: the relay calls
     `Outbound.enqueue_pending/2`, which reads the persisted messages and
     records one `channel_outbound_messages` row (the ledger) for every
     assistant message chunk that has none. A stage result (market research,
     business analysis, systems or technology strategy) becomes one notice
     row instead of its JSON. The rate-limited notice and the "please send
     your message again" notice are ledger rows too.
   - The ledger has one row per recipient, message and chunk (unique index),
     so recording the same reply twice adds nothing. Rows hold ids, a kind,
     a status and a short error label; never message text, phone numbers or
     login links.
   - `OutboundWorker` (queue `whatsapp_outbound`, concurrency 1) sends the
     pending rows in order through the Twilio Messages API, in chunks of at
     most 1600 characters, and marks each `sent` with the Twilio sid. The
     text is built when the row is sent; a stage notice gets its one-time
     login link then. A 5xx or network error retries with backoff and a
     retry sends only the rows not yet sent; a 429 snoozes the job; any
     other 4xx marks that row `failed` (label: HTTP status or Twilio error
     code) and the next row goes out.
   - Replies are not lost when no relay runs: a new relay catches up from the
     ledger when it starts, and `OutboundSweepWorker` (cron, every minute)
     records replies no relay saw and re-queues pending rows whose job was
     discarded. Rows still pending after 24 hours (WhatsApp's free-form
     window) become `expired` and are not sent.
6. The link (`/whatsapp/login/:token`, valid 15 minutes, single use) shows a
   "Continue" button. The POST logs the user in and opens the conversation.

Each sender has one active conversation: the one used last over WhatsApp.

## Voice notes

A message with no text and an `audio/*` attachment (`NumMedia`, `MediaUrl0`,
`MediaContentType0`) takes the same transaction as a text, but inserts a
`TranscriptionWorker` job (queue `whatsapp_transcription`, concurrency 2)
instead of an `InboundWorker` job. Text always wins: a message with text is
handled as text even when media comes with it. A duplicate `MessageSid` is a
no-op, as for text.

The job:

1. downloads the media with the Twilio credentials, only from an `https` URL
   on `api.twilio.com` (`:media_hosts`), up to `max_media_bytes` (16 MB);
2. `Fullstack.Transcription` converts it with `ffmpeg` to mono 16 kHz MP3
   (`ffprobe` first rejects non-audio, corrupted files and recordings over
   `max_duration_seconds`, 300 by default), sends it to MiMo-V2.5-ASR, and
   validates the text (UTF-8, control characters dropped, trimmed, not empty,
   at most `max_transcript_chars`);
3. in one transaction sets `transcribed_at` on the inbound row and inserts the
   `InboundWorker` job with the transcript. A retried job never enqueues the
   transcript twice, and `forwarded_at` keeps the forward itself once-only.

Timeouts, 5xx and transport errors retry with backoff (5 attempts); 429
snoozes. Permanent failures cancel the job and tell the sender through the
outbound ledger: `voice_unsupported`, `voice_failed` (corrupted audio, a bad
URL, a provider rejection), `voice_too_long` and `voice_empty`. The last
failed attempt sends `voice_failed`.

Audio is never stored: it lives in memory and in a private temporary directory
that is removed before the job returns. Logs carry the message id and an error
label, never the transcript, the media URL or the phone number. The
transcript is stored in the `InboundWorker` job args like any message text,
until the Oban pruner removes the job after 7 days.

Requirements: `ffmpeg` and `ffprobe` on the host (the production image has
neither yet), `MIMO_API_KEY`, and optionally `MIMO_BASE_URL` (default: the
subscription endpoint `MimoClient` uses). Speaker labels are not requested:
the provider's plain text is used as is. MiMo-V2.5-ASR documents the
languages `auto`, `zh` and `en`; Spanish is unverified.

## Privacy

- **Request logs.** `config :phoenix, :filter_parameters` (config/config.exs)
  hides the webhook's `Body`, `From`, `To`, `WaId`, `ProfileName`, `MediaUrl*`
  and location fields, and any `password`, `token` or `secret` parameter, as
  `[FILTERED]`. Names match as case-sensitive substrings.
- **Job logs.** Oban's default logger is never attached, because it prints job
  args. `Fullstack.ObanLogger` logs worker, queue, job id, attempt, state and
  duration, and for a failure only an error label.
- **Telemetry.** Events carry ids, counts and byte sizes, never message text.
  `Fullstack.JidoMarketAgents.Telemetry.emit/3` drops content-bearing keys.
- **Prompts.** User text and the facts extracted from it reach the model only
  inside `<untrusted_data>` delimiters (`Fullstack.JidoMarketAgents.UntrustedText`),
  with a system sentence saying that delimited content is data.
- **Not covered by `filter_parameters`.** The endpoint logs the request path, so
  `/whatsapp/login/:token` appears in the `[info]` line. Ecto query logs
  (`:debug`, off in production) show bound values such as the sender's number.

## Configuration

| Variable | Purpose |
|---|---|
| `TWILIO_ACCOUNT_SID` | Account SID for the Messages API |
| `TWILIO_AUTH_TOKEN` | API auth token; also verifies webhook signatures |
| `TWILIO_WHATSAPP_FROM` | Sender address, for example `whatsapp:+14155238886` (sandbox) |
| `TWILIO_WEBHOOK_BASE_URL` | Public base URL Twilio calls, when it differs from the endpoint URL (tunnel or proxy) |

Without `TWILIO_AUTH_TOKEN` every webhook request is rejected; without the
other variables replies are not sent (errors are logged).

The cap on new senders defaults to 50 per hour:

```elixir
config :fullstack, Fullstack.Channels, max_new_per_hour: 50
```

## Local testing with the Twilio sandbox

1. Join the WhatsApp sandbox in the Twilio console (Messaging > Try it out).
2. Expose the app, for example `cloudflared tunnel --url http://localhost:4000`.
3. Set the sandbox "When a message comes in" URL to
   `https://<tunnel-host>/webhooks/twilio/whatsapp` (HTTP POST).
4. Start the app with the variables above, with
   `TWILIO_WEBHOOK_BASE_URL=https://<tunnel-host>`.
5. Send a message from the joined phone.

## Known limits

- Single node: relays are registered in the local conversation registry.
- Replies are at-least-once: a crash between Twilio accepting a chunk and the
  ledger update sends that chunk again once (Twilio's Messages API takes no
  idempotency key). A chunk marked `sent` is never sent again.
- Order is kept per node (queue concurrency 1); several nodes would need a
  per-conversation lock around the flush.
- The 45 second wait before a reply is the message buffer's `debounce_ms`,
  shared with the web UI.
- A reply that is never persisted (the provider-free fallback whose commit
  failed) is not sent to WhatsApp.
- History from before the ledger existed is marked `skipped` by the
  migration and never sent.
- Only text messages are read; media gets a "text only" reply.
- The forward is at-least-once: if the node dies between handing the text to
  the conversation and setting `forwarded_at`, the retry enqueues it again
  (the message buffer joins it with the first copy). Closing that window
  needs an idempotency key inside `Fullstack.JidoMarketAgents`.
- A forward job killed by its timeout on the last attempt, or lost with its
  node, is discarded without the "please send your message again" text.
- Two jobs of the same sender can run out of order.
- Concurrent first messages of one new sender are serialized by a
  transaction-scoped advisory lock on the sender, so only one creates the user.
