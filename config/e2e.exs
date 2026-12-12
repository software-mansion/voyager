import Config

config :voyager, Voyager.Repo,
  database: Path.expand("../priv/db/voyager_e2e.db", __DIR__),
  pool_size: 5

config :voyager, VoyagerWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4001],
  secret_key_base: "e2e00000000000000000000000000000000000000000000000000000000000000000"

config :voyager, :vault_key, <<0::256>>

config :voyager, :distribution_suffix, "_e2e"

# Port 1 refuses the connection, so e2e runs never reach the live website.
config :voyager, :survey_url, "http://127.0.0.1:1/api/survey"

# Skip the first-launch onboarding modal so it doesn't block interactions.
config :voyager, :terms_accepted, true

# Parallel Playwright workers share the global bucket; the default drains and fails panel fetches.
config :voyager, :rate_limiter_config, %{
  high_capacity: 1_000_000,
  high_refill: 1_000_000,
  low_capacity: 1_000_000,
  low_refill: 1_000_000
}

config :logger, level: :warning
config :phoenix, :plug_init_mode, :runtime

config :playwright, :test,
  base_url: "http://localhost:4001",
  trace: :retain_on_failure

# CI: four workers.
if System.get_env("CI"), do: config(:playwright, :test, workers: 4)
