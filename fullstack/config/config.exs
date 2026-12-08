# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config
config :fullstack, env: Mix.env()

config :fullstack,
  ecto_repos: [Fullstack.Repo],
  generators: [binary_id: true],
  transactions: [start: true, time_to_generate: 5 * 60_000]

# Durable background jobs. Pruner keeps finished jobs for 7 days; Lifeline
# rescues jobs orphaned by a crashed node after 30 minutes.
config :fullstack, Oban,
  repo: Fullstack.Repo,
  queues: [default: 5, whatsapp_inbound: 5, whatsapp_outbound: 1, whatsapp_transcription: 2],
  plugins: [
    {Oban.Plugins.Pruner, max_age: 7 * 24 * 60 * 60},
    {Oban.Plugins.Lifeline, rescue_after: :timer.minutes(30)},
    {Oban.Plugins.Cron, crontab: [{"* * * * *", Fullstack.Channels.WhatsApp.OutboundSweepWorker}]}
  ]

# Speech to text for WhatsApp voice notes (MiMo-V2.5-ASR). The key and base URL
# are set in runtime.exs from MIMO_API_KEY and MIMO_BASE_URL. The documented
# default base URL is the one MimoClient uses (the subscription endpoint). The
# documented languages are "auto", "zh" and "en"; Spanish support is unverified.
config :fullstack, Fullstack.Transcription,
  adapter: Fullstack.Transcription.MimoASR,
  adapter_opts: [
    model: "mimo-v2.5-asr",
    language: "auto",
    base_url: "https://token-plan-sgp.xiaomimimo.com/v1",
    receive_timeout: 60_000
  ],
  max_duration_seconds: 300,
  max_media_bytes: 16_000_000,
  max_transcript_chars: 8_000

# The web layer builds the one-time WhatsApp login links; the channel domain
# calls it as {module, function} (arity 2: user, conversation id).
config :fullstack, Fullstack.Channels.WhatsApp,
  login_url: {FullstackWeb.WhatsAppLoginController, :login_url}

# Per-host root path rewrite, see FullstackWeb.Plugs.HostRewrite.
config :fullstack, :host_roots, %{
  "chat.agentson.live" => "/chat",
  "agentson.live" => "/about",
  "discover.agentson.live" => "/business-discovery"
}

# Throttling durations for Fullstack.JidoMarketAgents.RateLimiter and MessageBuffer.
# Read at runtime via Application.get_env/3, never as module attributes, so test
# config takes effect (see config/test.exs for short deterministic values).
config :fullstack, Fullstack.JidoMarketAgents,
  debounce_ms: 45_000,
  rate_limit_count: 10,
  rate_limit_window_ms: 30 * 60 * 1000,
  cooldown_ms: 15 * 60 * 1000,
  # Approved deployment budgets; JSON completeness still requires runtime measurement.
  default_output_language: "en",
  stage_timeout_ms: 120_000,
  systems_knowledge_max_chars: 24_000,
  strategy_knowledge_max_chars: 24_000,
  validator_backend:
    {Fullstack.JidoMarketAgents.LLM.Mimo,
     model: "mimo-v2.6-pro", temperature: 0.3, max_tokens: 1024, thinking: :disabled},
  researcher_backend:
    {Fullstack.JidoMarketAgents.LLM.Mimo, model: "mimo-v2.6-pro", max_tokens: 4096},
  analyzer_backend:
    {Fullstack.JidoMarketAgents.LLM.Mimo, model: "mimo-v2.6-pro", max_tokens: 6144},
  systems_backend:
    {Fullstack.JidoMarketAgents.LLM.Mimo, model: "mimo-v2.6-pro", max_tokens: 8192},
  strategy_backend:
    {Fullstack.JidoMarketAgents.LLM.Mimo, model: "mimo-v2.6-pro", max_tokens: 8192}

# Configures the endpoint
config :fullstack, FullstackWeb.Endpoint,
  url: [host: "localhost"],
  render_errors: [
    formats: [html: FullstackWeb.ErrorHTML, json: FullstackWeb.ErrorJSON],
    layout: false
  ],
  live_reload: [
    patterns: [],
    web_console_logger: true
  ],
  pubsub_server: Fullstack.PubSub,
  live_view: [signing_salt: "c8Pq9B5y"]

# Configures the mailer
#
# By default it uses the "Local" adapter which stores the emails
# locally. You can see the emails in your browser, at "/dev/mailbox".
#
# For production it's recommended to configure a different adapter
# at the `config/runtime.exs`.
config :fullstack, Fullstack.Mailer, adapter: Swoosh.Adapters.Local

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.17.11",
  default: [
    args:
      ~w(js/app.js --bundle --target=es2017 --outdir=../priv/static/assets --external:/fonts/* --external:/images/* --external:vega-embed --external:maplibre-gl),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => Path.expand("../deps", __DIR__)}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "3.3.2",
  default: [
    args: ~w(
      --config=tailwind.config.js
      --input=css/app.css
      --output=../priv/static/assets/app.css
    ),
    cd: Path.expand("../assets", __DIR__)
  ]

# Configures Elixir's Logger
config :logger, :console,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Parameters Phoenix replaces with "[FILTERED]" in its request log. A name
# matches when it is a case-sensitive SUBSTRING of a parameter key (and a
# value is hidden when it contains "<name>="), so each entry covers its
# variants: "token" also covers "auth_token" and "_csrf_token", and
# "MediaUrl" covers Twilio's MediaUrl0..MediaUrl9.
#
#   * "password" and "token" are Phoenix's own defaults; replacing the list
#     must keep them (this also covers the WhatsApp login path param).
#   * Twilio posts the sender's number and profile, the message text, the
#     media URLs and shared locations as webhook parameters. The names are
#     capitalized, so lowercase entries would not match them. "To" is short
#     on purpose: it also hides any key containing "To", which over-filters
#     rather than leaks.
#   * "secret", "api_key" and "credential" cover provider keys and secrets.
config :phoenix, :filter_parameters, [
  "password",
  "token",
  "secret",
  "api_key",
  "apikey",
  "credential",
  "Body",
  "From",
  "To",
  "WaId",
  "ProfileName",
  "MediaUrl",
  "Latitude",
  "Longitude",
  "Address",
  "ButtonText",
  "ButtonPayload"
]

config :money,
  default_currency: :EUR

# Emails that are granted the :admin role automatically — both when the
# add_user_role migration backfills existing rows and when one of these
# addresses registers later. Empty by default; set per environment.
config :fullstack, bootstrap_admin_emails: []

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
