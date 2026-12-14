import { defineConfig, devices } from '@playwright/test';

export default defineConfig({
  testDir: './tests',
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  retries: process.env.CI ? 2 : 0,
  workers: process.env.CI ? 4 : undefined,
  maxFailures: process.env.CI ? 5 : undefined,
  reporter: 'html',
  use: {
    baseURL: 'http://localhost:4001',
    trace: 'retain-on-failure',
  },

  webServer: {
    command:
      'cd .. && MIX_ENV=e2e mix compile && ebin="$PWD/_build/e2e/lib/voyager/ebin" && ELIXIR_ERL_OPTIONS="-proto_dist dual_tcp -epmd_module Elixir.Voyager.ProxyEpmd -pa $ebin" MIX_ENV=e2e mix phx.server',
    url: 'http://localhost:4001',
    reuseExistingServer: !process.env.CI,
    stdout: 'pipe',
    stderr: 'pipe',
  },

  projects: [
    {
      name: 'connect-form chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/connect_form.spec.ts',
    },
    {
      name: 'connect-form firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/connect_form.spec.ts',
    },

    // The saved config path is global, and a session started by `connect` disables the form.
    {
      name: 'ssh-config chromium',
      use: { ...devices['Desktop Chrome'] },
      fullyParallel: false,
      workers: 1,
      testMatch: '**/ssh_config.spec.ts',
      dependencies: ['connect-form chromium', 'connect-form firefox'],
    },
    {
      name: 'ssh-config firefox',
      use: { ...devices['Desktop Firefox'] },
      fullyParallel: false,
      workers: 1,
      testMatch: '**/ssh_config.spec.ts',
      dependencies: ['ssh-config chromium'],
    },

    {
      name: 'connect',
      use: { ...devices['Desktop Chrome'] },
      workers: 1,
      testMatch: '**/connect.spec.ts',
      dependencies: ['ssh-config firefox'],
    },

    {
      name: 'unreadable-secrets',
      use: { ...devices['Desktop Chrome'] },
      workers: 1,
      testMatch: '**/unreadable_secrets.spec.ts',
      dependencies: ['connect'],
    },

    {
      name: 'recent-connections chromium',
      use: { ...devices['Desktop Chrome'] },
      workers: 1,
      testMatch: '**/recent_connections.spec.ts',
      dependencies: ['unreadable-secrets'],
    },
    {
      name: 'recent-connections firefox',
      use: { ...devices['Desktop Firefox'] },
      workers: 1,
      testMatch: '**/recent_connections.spec.ts',
      dependencies: ['recent-connections chromium'],
    },

    {
      name: 'ets chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/ets_tables.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'ets firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/ets_tables.spec.ts',
      dependencies: ['recent-connections firefox'],
    },

    {
      name: 'node chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/node_info.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'node firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/node_info.spec.ts',
      dependencies: ['recent-connections firefox'],
    },

    // The Tracer holds one active session per Voyager, so a single browser runs these in order.
    {
      name: 'tracing chromium',
      use: { ...devices['Desktop Chrome'] },
      fullyParallel: false,
      testMatch: '**/tracing.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    // The desktop app's webview on macOS is WebKit, which reports hover differently.
    {
      name: 'tracing webkit',
      use: { ...devices['Desktop Safari'] },
      fullyParallel: false,
      testMatch: '**/tracing.spec.ts',
      grep: /@webkit/,
      dependencies: ['tracing chromium'],
    },

    {
      name: 'sidebar chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/sidebar.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'sidebar firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/sidebar.spec.ts',
      dependencies: ['recent-connections firefox'],
    },

    {
      name: 'theme chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/theme.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'theme firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/theme.spec.ts',
      dependencies: ['recent-connections firefox'],
    },

    {
      name: 'backspace chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/backspace.spec.ts',
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'backspace firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/backspace.spec.ts',
      dependencies: ['recent-connections firefox'],
    },

    // Supervision Tree tests mutate shared state on the target node, so run them in order.
    {
      name: 'supervision-tree chromium',
      use: { ...devices['Desktop Chrome'] },
      fullyParallel: false,
      testMatch: ['**/supervision_tree.spec.ts', '**/details_panel.spec.ts'],
      dependencies: ['recent-connections firefox'],
    },
    {
      name: 'supervision-tree firefox',
      use: { ...devices['Desktop Firefox'] },
      fullyParallel: false,
      testMatch: ['**/supervision_tree.spec.ts', '**/details_panel.spec.ts'],
      dependencies: ['supervision-tree chromium'],
    },

    // Processes tests flip the global pid format, so run them after every other project.
    {
      name: 'processes chromium',
      use: { ...devices['Desktop Chrome'] },
      testMatch: '**/processes.spec.ts',
      dependencies: [
        'backspace chromium',
        'backspace firefox',
        'ets chromium',
        'ets firefox',
        'node chromium',
        'node firefox',
        'sidebar chromium',
        'sidebar firefox',
        'supervision-tree firefox',
        'theme chromium',
        'theme firefox',
        'tracing webkit',
      ],
    },
    {
      name: 'processes firefox',
      use: { ...devices['Desktop Firefox'] },
      testMatch: '**/processes.spec.ts',
      dependencies: ['processes chromium'],
    },
  ],
});
