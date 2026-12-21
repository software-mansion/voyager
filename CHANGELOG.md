# Changelog

## 0.3.2 (2026-12-21)

#### Bug fixes

* A damaged `voyager.db` no longer makes the desktop app exit without a window or show HTTP 500 on every page: Voyager moves it aside as `voyager.db.damaged-<time>`, starts with a new data file and shows a warning with **Show in Finder** / **Show in Folder**. When Voyager still can't start, a "Voyager couldn't start" dialog offers **Show Log**, and release builds write their output to `voyager.log` in the log folder in [#436](https://github.com/software-mansion/voyager/pull/436)
* Saved tracing sessions stay within the trace storage limit; events queued for saving now count against it, where a 10 MB limit could previously store hundreds of MB. Voyager also frees the memory held after a tracing run in [#438](https://github.com/software-mansion/voyager/pull/438)
* MCP tools no longer fail on results holding Ecto schema structs (e.g. with an unloaded association) or text that is not valid UTF-8, and crash telemetry now reports only the exception's module and where it was raised, not the inspected error in [#437](https://github.com/software-mansion/voyager/pull/437)

#### Dependencies

* Erlang/OTP 29.2, Phoenix 1.8.19, Phoenix LiveView 1.2.18 (fixes GHSA-2q9v-377w-w77r, GHSA-f9gv-6744-g3xg, CVE-2026-134907), Mint 1.12.1, Tauri 2.13.1

## 0.3.1 (2026-12-14)

#### Bug fixes

* Opening or closing an event in the tracing session log no longer scrolls the log back to the top or leaves a row tooltip stuck open in [#423](https://github.com/software-mansion/voyager/pull/423)
* Backspace outside a text field no longer navigates back (and Shift+Backspace forward) in the desktop app in [#424](https://github.com/software-mansion/voyager/pull/424)

#### Dependencies

* Phoenix 1.8.18 (fixes GHSA-mp48-9ff3-7rrv), Phoenix LiveView 1.2.16 (fixes GHSA-j3px-pm98-mpw3), Bandit 1.16.0, Plug 1.20.6, Cytoscape.js 3.35.1

## 0.3.0 (2026-12-10)

#### Features

* Tracing page under Inspect, replacing its Coming Soon page: the active session pinned above saved history, a node filter, and Runs / Activity / Outcome / Top functions charts for the selected session in [#365](https://github.com/software-mansion/voyager/pull/365), [#367](https://github.com/software-mansion/voyager/pull/367), [#385](https://github.com/software-mansion/voyager/pull/385), [#300](https://github.com/software-mansion/voyager/pull/300), [#305](https://github.com/software-mansion/voyager/pull/305), [#366](https://github.com/software-mansion/voyager/pull/366)
* Save tracing sessions to the local database, with a trace storage limit in Settings (default 100 MB) in [#318](https://github.com/software-mansion/voyager/pull/318), [#379](https://github.com/software-mansion/voyager/pull/379)
* Tracing session page with Stop, Start / Resume, Load / Unload and Delete actions, and a stats bar showing events against the event limit, rate with a sparkline, dropped events, auto-stop countdown and storage in [#352](https://github.com/software-mansion/voyager/pull/352), [#353](https://github.com/software-mansion/voyager/pull/353), [#350](https://github.com/software-mansion/voyager/pull/350), [#351](https://github.com/software-mansion/voyager/pull/351)
* Live event log on the tracing session page (calls, returns and exceptions with durations, pause / resume, older pages) with search over the session's traces, focused with `/` in [#354](https://github.com/software-mansion/voyager/pull/354), [#355](https://github.com/software-mansion/voyager/pull/355)
* Click a trace event to see its call and outcome in a details panel in [#396](https://github.com/software-mansion/voyager/pull/396)
* Set and edit a tracing session's parameters in a modal, with module, function and process suggestions in [#378](https://github.com/software-mansion/voyager/pull/378), [#407](https://github.com/software-mansion/voyager/pull/407)
* Match spec input in the session parameters, in Elixir or Erlang syntax in [#410](https://github.com/software-mansion/voyager/pull/410), [#384](https://github.com/software-mansion/voyager/pull/384)
* Top bar indicator for the active tracing session in [#338](https://github.com/software-mansion/voyager/pull/338)
* "Set up with AI" and "Analyze with AI" buttons on the tracing session page copy a prompt that hands the session to an AI agent over Voyager's MCP server in [#411](https://github.com/software-mansion/voyager/pull/411)
* MCP tools for tracing: `create_trace_session`, `trace_configure`, `trace_start`, `trace_stop`, `trace_watch` and `trace_history`; the agent can propose a match spec for the user to review in the session form in [#343](https://github.com/software-mansion/voyager/pull/343), [#361](https://github.com/software-mansion/voyager/pull/361), [#363](https://github.com/software-mansion/voyager/pull/363), [#417](https://github.com/software-mansion/voyager/pull/417), [#360](https://github.com/software-mansion/voyager/pull/360)
* MCP tools to connect to a node: `list_connections`, `connect` and `disconnect`. Cookies and passwords are typed in the Voyager window, never passed through the agent in [#326](https://github.com/software-mansion/voyager/pull/326)
* MCP tool listing hosts from `~/.ssh/config` in [#348](https://github.com/software-mansion/voyager/pull/348)
* MCP tool to look up a node's modules and functions in [#323](https://github.com/software-mansion/voyager/pull/323), [#322](https://github.com/software-mansion/voyager/pull/322)
* Add Voyager's MCP server to a coding agent's config (Cursor, Claude Code, VS Code / Copilot, Copilot CLI, Zed, Antigravity, Codex, opencode) from Settings in [#375](https://github.com/software-mansion/voyager/pull/375)
* Demo node with sample ETS tables, supervision trees and a tracing workload, started from the connect page or the `start_demo` MCP tool in [#377](https://github.com/software-mansion/voyager/pull/377), [#381](https://github.com/software-mansion/voyager/pull/381), [#406](https://github.com/software-mansion/voyager/pull/406)
* Display values in Erlang syntax, with a term syntax setting (Auto, Elixir, Erlang); Auto picks Erlang for nodes without Elixir in [#308](https://github.com/software-mansion/voyager/pull/308)
* Run in the background behind a menu bar / tray icon with the node, MCP status and actions: on macOS closing the window keeps Voyager running, on Linux **Hide to Tray** does (closing the window quits) in [#288](https://github.com/software-mansion/voyager/pull/288), [#289](https://github.com/software-mansion/voyager/pull/289), [#364](https://github.com/software-mansion/voyager/pull/364)
* SSH key-file authentication with a file picker and a passphrase prompt, including passphrase-protected OpenSSH keys in [#307](https://github.com/software-mansion/voyager/pull/307), [#304](https://github.com/software-mansion/voyager/pull/304), [#331](https://github.com/software-mansion/voyager/pull/331)
* Import hosts from `~/.ssh/config` into the SSH connect form in [#344](https://github.com/software-mansion/voyager/pull/344), [#336](https://github.com/software-mansion/voyager/pull/336)
* In-app survey, opened from the Feedback button in [#405](https://github.com/software-mansion/voyager/pull/405)

#### Enhancements

* A changed SSH host key opens a modal: **Remove old key** for keys in Voyager's own `known_hosts`, or a copyable `ssh-keygen -R` command for `~/.ssh/known_hosts` and `/etc/ssh/ssh_known_hosts` in [#346](https://github.com/software-mansion/voyager/pull/346)
* Custom agent socket path for SSH agent authentication in [#330](https://github.com/software-mansion/voyager/pull/330)
* SSH keepalive in [#312](https://github.com/software-mansion/voyager/pull/312)
* Monitors and Monitored by sections in the supervision tree details panel in [#319](https://github.com/software-mansion/voyager/pull/319)
* Back arrow on the process info, ETS table and supervision tree pages in [#333](https://github.com/software-mansion/voyager/pull/333)
* Navbar label reads "Connected via SSH" or "Connected directly" in [#310](https://github.com/software-mansion/voyager/pull/310)
* ETS contents page points to the MCP search tools, with a **Copy search prompt** button in [#395](https://github.com/software-mansion/voyager/pull/395)
* The MCP `ets_search_table` tool refuses non-guard function calls and atoms the node does not have before the search runs in [#384](https://github.com/software-mansion/voyager/pull/384)
* Higher-contrast light theme in [#397](https://github.com/software-mansion/voyager/pull/397)
* Logs and Cluster View coming-soon pages in [#409](https://github.com/software-mansion/voyager/pull/409)

#### Bug fixes

* Verify SSH host keys against `/etc/ssh/ssh_known_hosts`, `~/.ssh/known_hosts` and Voyager's own `known_hosts`, and ask before trusting a new host's fingerprint; host keys were previously accepted without checking in [#332](https://github.com/software-mansion/voyager/pull/332)
* Take a process's trace label from `'$initial_call'` only when it is a `{Module, Function, Arity}` tuple, so a process cannot attach arbitrary or oversized text to its trace events in [#398](https://github.com/software-mansion/voyager/pull/398)
* Remove the Cloak dependency from saved-secret encryption, and warn on the connect page when saved secrets can't be decrypted (e.g. after the encryption key changed) in [#337](https://github.com/software-mansion/voyager/pull/337)

#### Dependencies

* Ecto 3.15.0, Ecto SQL 3.15.0, Ecto SQLite3 0.27.0, Tauri 2.13.0

## 0.3.0-rc.0 (2026-12-04)

#### Features

* Tracing: a Tracing page under Inspect listing tracing sessions, with the active session pinned, paged history, a node filter, and save, replace, stop and delete actions in [#300](https://github.com/software-mansion/voyager/pull/300), [#305](https://github.com/software-mansion/voyager/pull/305), [#318](https://github.com/software-mansion/voyager/pull/318), [#365](https://github.com/software-mansion/voyager/pull/365), [#366](https://github.com/software-mansion/voyager/pull/366), [#367](https://github.com/software-mansion/voyager/pull/367)
* Tracing session page with run controls, live stats (events, rate sparkline, dropped events, auto-stop countdown, storage) and a streamed event log, with pause and search (`/`) in [#350](https://github.com/software-mansion/voyager/pull/350), [#351](https://github.com/software-mansion/voyager/pull/351), [#352](https://github.com/software-mansion/voyager/pull/352), [#353](https://github.com/software-mansion/voyager/pull/353), [#354](https://github.com/software-mansion/voyager/pull/354), [#355](https://github.com/software-mansion/voyager/pull/355)
* Run, Activity, Outcome and Top functions charts in the tracing session overview in [#413](https://github.com/software-mansion/voyager/pull/413)
* Set and edit a tracing session's parameters, with module, function and process suggestions in [#322](https://github.com/software-mansion/voyager/pull/322), [#378](https://github.com/software-mansion/voyager/pull/378), [#407](https://github.com/software-mansion/voyager/pull/407)
* Match spec input in the tracing session parameters in [#384](https://github.com/software-mansion/voyager/pull/384), [#414](https://github.com/software-mansion/voyager/pull/414)
* Trace event details panel showing the call an event belongs to and its outcome in [#396](https://github.com/software-mansion/voyager/pull/396)
* Active tracing session indicator in the top bar in [#338](https://github.com/software-mansion/voyager/pull/338)
* Trace storage limit setting in Settings in [#379](https://github.com/software-mansion/voyager/pull/379)
* Set up with AI and Analyze with AI buttons on the tracing session page, copying a prompt for the MCP tools in [#415](https://github.com/software-mansion/voyager/pull/415)
* MCP tools for tracing: `create_trace_session`, `trace_history`, `trace_start`, `trace_stop` and `trace_watch` in [#343](https://github.com/software-mansion/voyager/pull/343), [#360](https://github.com/software-mansion/voyager/pull/360), [#361](https://github.com/software-mansion/voyager/pull/361), [#363](https://github.com/software-mansion/voyager/pull/363)
* MCP tools to list saved connections and connect to a node; secrets are never passed through the agent in [#326](https://github.com/software-mansion/voyager/pull/326)
* MCP tool to look up modules and functions on the connected node in [#323](https://github.com/software-mansion/voyager/pull/323)
* One-click MCP server setup in Settings for Cursor, Claude Code, VS Code / Copilot, Copilot CLI, Zed, Antigravity, Codex and opencode in [#375](https://github.com/software-mansion/voyager/pull/375)
* Demo node to connect to, also startable from an MCP tool, with a tracing session running on it in [#377](https://github.com/software-mansion/voyager/pull/377), [#381](https://github.com/software-mansion/voyager/pull/381), [#406](https://github.com/software-mansion/voyager/pull/406)
* Display values in Erlang syntax, with an Auto / Elixir / Erlang setting in [#308](https://github.com/software-mansion/voyager/pull/308)
* Keep running in the background after the window is closed, behind a menu bar icon on macOS and a tray icon on Linux in [#288](https://github.com/software-mansion/voyager/pull/288), [#289](https://github.com/software-mansion/voyager/pull/289)
* SSH key-file authentication with a file path picker in [#304](https://github.com/software-mansion/voyager/pull/304), [#307](https://github.com/software-mansion/voyager/pull/307)
* OpenSSH passphrase-protected keys in [#331](https://github.com/software-mansion/voyager/pull/331)
* Custom SSH agent socket path for agent authentication in [#330](https://github.com/software-mansion/voyager/pull/330)
* Import hosts from `~/.ssh/config` into the connect form, and an MCP tool to list them in [#336](https://github.com/software-mansion/voyager/pull/336), [#344](https://github.com/software-mansion/voyager/pull/344), [#348](https://github.com/software-mansion/voyager/pull/348)

#### Enhancements

* Verify SSH host keys and prompt before trusting a new host in [#332](https://github.com/software-mansion/voyager/pull/332)
* Warn about a changed SSH host key in a modal and offer to remove the old key in [#346](https://github.com/software-mansion/voyager/pull/346)
* SSH keepalive in [#312](https://github.com/software-mansion/voyager/pull/312)
* Monitors and Monitored by in the supervision tree details panel in [#319](https://github.com/software-mansion/voyager/pull/319)
* Back arrow on the process info, ETS table and supervision tree pages in [#333](https://github.com/software-mansion/voyager/pull/333)
* Point ETS search to the MCP server, with a Copy search prompt button on the ETS contents page in [#395](https://github.com/software-mansion/voyager/pull/395)
* Connected label shows the connector ("Connected via SSH" / "Connected directly") in [#310](https://github.com/software-mansion/voyager/pull/310)
* Higher-contrast light theme in [#397](https://github.com/software-mansion/voyager/pull/397)
* Logs and Cluster View coming-soon pages in [#409](https://github.com/software-mansion/voyager/pull/409)
* Menu bar tray panel animations and closing on a click outside it or on its icon in [#364](https://github.com/software-mansion/voyager/pull/364)
* Turn off browser autocomplete and spellcheck on text inputs in [#408](https://github.com/software-mansion/voyager/pull/408)

#### Bug fixes

* Accept only an MFA from `$initial_call` as a tracing process label, so a traced process can't inject arbitrary or oversized text into trace events in [#398](https://github.com/software-mansion/voyager/pull/398)
* Replace Cloak with a built-in AES-256-GCM type for saved secrets; the connect page warns when saved secrets can't be decrypted in [#337](https://github.com/software-mansion/voyager/pull/337)

#### Dependencies

* Erlang/OTP 29.1.3, Tauri 2.12.7

## 0.2.2 (2026-11-30)

#### Dependencies

* Phoenix 1.8.17, Phoenix LiveView 1.2.15, daisyUI 5.8.3

## 0.2.1 (2026-11-20)

#### Enhancements

* `.deb` Linux build alongside the AppImage (which needs `libfuse2`, missing on recent Ubuntu), with its own in-app update channel in [#311](https://github.com/software-mansion/voyager/pull/311)

#### Dependencies

* Phoenix 1.8.16, Phoenix LiveView 1.2.13, Phoenix HTML 4.4.0, Bandit 1.15.0, Ecto SQLite3 0.26.0, Anubis MCP 2.2.0, Tauri 2.12.6, Cytoscape.js 3.35.0, daisyUI 5.8.1

## 0.2.0

#### Features

* Process list page in [#208](https://github.com/software-mansion/voyager/pull/208)
* Process info page in [#233](https://github.com/software-mansion/voyager/pull/233)
* ETS table list page in [#216](https://github.com/software-mansion/voyager/pull/216)
* ETS table contents view in [#236](https://github.com/software-mansion/voyager/pull/236)
* ETS match-spec search in [#225](https://github.com/software-mansion/voyager/pull/225)
* Paged key lookup for bag and duplicate_bag ETS tables in [#239](https://github.com/software-mansion/voyager/pull/239), [#263](https://github.com/software-mansion/voyager/pull/263)
* Look up any non-truncated key from the ETS contents view in [#276](https://github.com/software-mansion/voyager/pull/276)
* Term inspector in [#221](https://github.com/software-mansion/voyager/pull/221)
* MCP tools for processes in [#230](https://github.com/software-mansion/voyager/pull/230)
* MCP tools for ETS tables in [#231](https://github.com/software-mansion/voyager/pull/231)
* In-app updates: the desktop app checks for a new release on startup and can install it, with an Updates card in Settings in [#251](https://github.com/software-mansion/voyager/pull/251)
* IPv6 support when connecting to nodes, directly and over SSH in [#159](https://github.com/software-mansion/voyager/pull/159)
* Setting to show the connected node's PIDs in local `<0.X.Y>` format in [#184](https://github.com/software-mansion/voyager/pull/184)
* Connecting-to-a-node guide in [#245](https://github.com/software-mansion/voyager/pull/245)

#### Enhancements

* Jump to linked processes from the supervision tree details panel, with a Back button through the jump history in [#277](https://github.com/software-mansion/voyager/pull/277)
* Default macOS menu (Hide, Minimize, Fullscreen), View → Zoom In (Cmd+=) / Zoom Out (Cmd+-) / Actual Size, Help → Report an Issue…, and Cmd/Ctrl+B to toggle the sidebar in [#238](https://github.com/software-mansion/voyager/pull/238), [#255](https://github.com/software-mansion/voyager/pull/255)
* Install the `voyager_agent` helper module on node connect (inspected node needs OTP 27+) in [#193](https://github.com/software-mansion/voyager/pull/193), [#223](https://github.com/software-mansion/voyager/pull/223)
* Version the remote agent so different Voyager versions can inspect the same node in [#273](https://github.com/software-mansion/voyager/pull/273)
* Rate limit remote node introspection calls in [#201](https://github.com/software-mansion/voyager/pull/201)
* Rate limit process fetches in the supervision tree details panel in [#260](https://github.com/software-mansion/voyager/pull/260)
* Show a notice instead of rendering supervision trees above 2,000 elements in [#258](https://github.com/software-mansion/voyager/pull/258)
* Start distribution without a listening port or EPMD registration in [#218](https://github.com/software-mansion/voyager/pull/218)
* More specific node connection error messages in [#177](https://github.com/software-mansion/voyager/pull/177)
* Only one app instance can run at a time in [#169](https://github.com/software-mansion/voyager/pull/169)
* Used-percentage column in System limits in [#261](https://github.com/software-mansion/voyager/pull/261)
* Remember the auto-refresh interval across reloads in [#197](https://github.com/software-mansion/voyager/pull/197)
* Keep the selected connection type (Direct / SSH) in the URL in [#183](https://github.com/software-mansion/voyager/pull/183)
* Select dropdowns styled to match the app in [#259](https://github.com/software-mansion/voyager/pull/259)
* Sidebar tooltips in compact mode in [#166](https://github.com/software-mansion/voyager/pull/166)
* Feedback link in the sidebar in [#160](https://github.com/software-mansion/voyager/pull/160)
* Copy buttons confirm with an icon change in [#161](https://github.com/software-mansion/voyager/pull/161)
* Better tooltips on the connect page in [#158](https://github.com/software-mansion/voyager/pull/158)
* Supervision tree icon rotated to match the tree's left-to-right layout in [#271](https://github.com/software-mansion/voyager/pull/271)

#### Bug fixes

* Generate a random distribution cookie per launch in [#205](https://github.com/software-mansion/voyager/pull/205)
* Bind the packaged app's endpoint to loopback instead of all interfaces in [#190](https://github.com/software-mansion/voyager/pull/190)
* Protect the MCP HTTP endpoint against DNS rebinding: reject non-loopback `Origin` and `Host` headers and always bind to `127.0.0.1` in [#247](https://github.com/software-mansion/voyager/pull/247), [#250](https://github.com/software-mansion/voyager/pull/250)
* Pin the host part of Voyager's own node name to `127.0.0.1` (long names) or `localhost` (short names) in [#149](https://github.com/software-mansion/voyager/pull/149)
* Fix SSH agent authentication option in [#222](https://github.com/software-mansion/voyager/pull/222)
* Persist the MCP enabled setting in the database in [#176](https://github.com/software-mansion/voyager/pull/176)
* Fix MCP telemetry in [#152](https://github.com/software-mansion/voyager/pull/152)
* Follow GNOME theme changes in Auto mode on Linux in [#281](https://github.com/software-mansion/voyager/pull/281)
* Fix app icon on older macOS versions in [#165](https://github.com/software-mansion/voyager/pull/165)
* Update the connection-type tooltip after disconnecting from a node in [#148](https://github.com/software-mansion/voyager/pull/148)
* Hide spinner arrows on number inputs in [#287](https://github.com/software-mansion/voyager/pull/287)
* Hide the WebKit caps lock indicator in password fields in [#265](https://github.com/software-mansion/voyager/pull/265)
* Dim the show-password toggle while connecting in [#199](https://github.com/software-mansion/voyager/pull/199)

## 0.2.0-rc.1 (2026-10-07)

#### Features

* In-app updates: the desktop app checks for a new release on startup and can install it, with an Updates card in Settings in [#251](https://github.com/software-mansion/voyager/pull/251)
* Paged key lookup for bag and duplicate_bag ETS tables in [#239](https://github.com/software-mansion/voyager/pull/239), [#263](https://github.com/software-mansion/voyager/pull/263)
* Look up any non-truncated key from the ETS contents view in [#276](https://github.com/software-mansion/voyager/pull/276)
* IPv6 support when connecting to nodes, directly and over SSH in [#159](https://github.com/software-mansion/voyager/pull/159)
* Setting to show the connected node's PIDs in local `<0.X.Y>` format in [#184](https://github.com/software-mansion/voyager/pull/184)
* Help tooltips with Erlang docs links on process and ETS panels, and a connecting-to-a-node guide in [#245](https://github.com/software-mansion/voyager/pull/245)

#### Enhancements

* Default macOS menu (Hide, Minimize, Fullscreen), View → Zoom In / Zoom Out / Actual Size, Help → Report an Issue…, and Cmd/Ctrl+B to toggle the sidebar in [#255](https://github.com/software-mansion/voyager/pull/255)
* More specific node connection error messages in [#177](https://github.com/software-mansion/voyager/pull/177)
* Version the remote agent so different Voyager versions can inspect the same node in [#273](https://github.com/software-mansion/voyager/pull/273)
* Show a notice instead of rendering supervision trees above 2,000 elements in [#258](https://github.com/software-mansion/voyager/pull/258)
* Rate limit process fetches in the supervision tree details panel in [#260](https://github.com/software-mansion/voyager/pull/260)
* Used-percentage column in System limits in [#261](https://github.com/software-mansion/voyager/pull/261)
* Remember the auto-refresh interval across reloads in [#197](https://github.com/software-mansion/voyager/pull/197)
* Keep the selected connection type (Direct / SSH) in the URL in [#183](https://github.com/software-mansion/voyager/pull/183)
* Highlight the key in ETS record rows in [#270](https://github.com/software-mansion/voyager/pull/270)
* Select dropdowns styled to match the app in [#259](https://github.com/software-mansion/voyager/pull/259)
* Supervision tree icon rotated to match the tree's left-to-right layout in [#271](https://github.com/software-mansion/voyager/pull/271)

#### Bug fixes

* Protect the MCP HTTP endpoint against DNS rebinding: reject non-loopback `Origin` and `Host` headers and always bind to `127.0.0.1` in [#247](https://github.com/software-mansion/voyager/pull/247), [#250](https://github.com/software-mansion/voyager/pull/250)
* Follow GNOME theme changes in Auto mode on Linux in [#281](https://github.com/software-mansion/voyager/pull/281)
* Fix the ETS lookup sidebar button overflowing the window in [#272](https://github.com/software-mansion/voyager/pull/272)
* Fix the multiselect dropdown covering the sidebar in [#286](https://github.com/software-mansion/voyager/pull/286)
* Hide spinner arrows on number inputs in [#287](https://github.com/software-mansion/voyager/pull/287)
* Hide the WebKit caps lock indicator in password fields in [#265](https://github.com/software-mansion/voyager/pull/265)
* Dim the show-password toggle while connecting in [#199](https://github.com/software-mansion/voyager/pull/199)

## 0.2.0-rc.0 (2026-09-10)

#### Features

* Process list page in [#208](https://github.com/software-mansion/voyager/pull/208)
* Process info page in [#233](https://github.com/software-mansion/voyager/pull/233)
* ETS table list page in [#216](https://github.com/software-mansion/voyager/pull/216)
* ETS table contents view in [#236](https://github.com/software-mansion/voyager/pull/236)
* ETS match-spec search in [#225](https://github.com/software-mansion/voyager/pull/225)
* Term inspector in [#221](https://github.com/software-mansion/voyager/pull/221)
* MCP tools for processes in [#230](https://github.com/software-mansion/voyager/pull/230)
* MCP tools for ETS tables in [#231](https://github.com/software-mansion/voyager/pull/231)

#### Enhancements

* Zoom In / Zoom Out menu actions (Cmd+= / Cmd+-) in the macOS app in [#238](https://github.com/software-mansion/voyager/pull/238)
* Install the `voyager_agent` helper module on node connect (inspected node needs OTP 27+) in [#193](https://github.com/software-mansion/voyager/pull/193), [#223](https://github.com/software-mansion/voyager/pull/223)
* Rate limit remote node introspection calls in [#201](https://github.com/software-mansion/voyager/pull/201)
* Start distribution without a listening port or EPMD registration in [#218](https://github.com/software-mansion/voyager/pull/218)
* Only one app instance can run at a time in [#169](https://github.com/software-mansion/voyager/pull/169)
* Sidebar tooltips in compact mode in [#166](https://github.com/software-mansion/voyager/pull/166)
* Feedback link in the sidebar in [#160](https://github.com/software-mansion/voyager/pull/160)
* Copy buttons confirm with an icon change in [#161](https://github.com/software-mansion/voyager/pull/161)
* Better tooltips on the connect page in [#158](https://github.com/software-mansion/voyager/pull/158)

#### Bug fixes

* Generate a random distribution cookie per launch in [#205](https://github.com/software-mansion/voyager/pull/205)
* Bind the packaged app's endpoint to loopback instead of all interfaces in [#190](https://github.com/software-mansion/voyager/pull/190)
* Fix SSH agent authentication option in [#222](https://github.com/software-mansion/voyager/pull/222)
* Persist the MCP enabled setting in the database in [#176](https://github.com/software-mansion/voyager/pull/176)
* Fix app icon on older macOS versions in [#165](https://github.com/software-mansion/voyager/pull/165)
* Fix MCP telemetry in [#152](https://github.com/software-mansion/voyager/pull/152)

## 0.1.0 (2026-08-04)

Closed Alpha release
