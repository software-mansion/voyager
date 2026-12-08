import Config

# Disable node info auto-refresh in tests so LiveViews don't schedule timers.
config :voyager, :node_info_refresh_interval_ms, nil

config :voyager, :vault_key, <<0::256>>

config :voyager, Voyager.Repo,
  database: Path.expand("../priv/db/voyager_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

config :voyager, Voyager.MCP, enabled: false

config :voyager, :coding_agents_home, Path.expand("../tmp/coding_agents_home", __DIR__)

config :voyager, :global_known_hosts_path, Path.expand("../tmp/ssh_known_hosts", __DIR__)

config :voyager, VoyagerWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "xadc/ex/aZLzBKM3evVVaZqtQyL16e/3cb8k81ThIB0OcCuTx0wQifiVdQFuGk6E",
  server: false

config :voyager, :telemetry_handler, :noop

# Skip the first-launch onboarding modal so unrelated LiveView tests are not blocked.
config :voyager, :terms_accepted, true

config :logger, level: :error

config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view, enable_expensive_runtime_checks: true

config :phoenix, sort_verified_routes_query_params: true

# The limiter is a global bucket; the suite's many fast fetches must not drain
# it and fail unrelated tests. Refills match the capacities, so a test that
# empties the bucket on purpose gets it back on the next tick rather than
# trickling five tokens a second toward a huge ceiling.
config :voyager, :rate_limiter_config, %{
  high_capacity: 1_000_000,
  high_refill: 1_000_000,
  low_capacity: 1_000_000,
  low_refill: 1_000_000
}

config :voyager, :min_fetch_ms, 0

config :voyager, :survey_req_options, plug: {Req.Test, Voyager.Services.Survey}, retry: false
