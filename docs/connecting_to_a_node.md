# Connecting to a node

Voyager talks to your node over [Erlang distribution](https://www.erlang.org/doc/system/distributed.html). That means two things must be true before the connect form can do anything:

1. the node is **distributed**: it was started with a [name](https://www.erlang.org/doc/apps/erts/erl_cmd.html#name);
2. Voyager knows its [**cookie**](https://www.erlang.org/doc/system/distributed.html#security).

On connect Voyager also compiles and loads a small helper module (`voyager_agent`) into the node's memory, so the node must run **OTP 27 or later** and have the `compiler` application available. Elixir releases always include it; for an Erlang release make sure `compiler` is part of it.

If any of this is missing the connection fails. This guide covers both connection types, what each field means and what to check when it does not work. For a node in a Kubernetes pod, see [Connecting to Kubernetes manually](connecting_to_kubernetes_manually.md).

## Demo node

To try Voyager without a node of your own, click **Start demo** on the connect page, or **Start demo node** under **Settings → Demo node**. Voyager starts a local node, `voyager_demo@127.0.0.1`, and fills in the connect form for it; press **Connect**. The demo has sample supervision trees and ETS tables, and a tracing session starts on it when you connect, unless another tracing session is already active, even a stopped one. It stops when you disconnect, connect to another node, or do not connect to it within 5 minutes.

## Direct connection

Use this when the node runs on your machine, or on a host you can reach directly on the network (same LAN, VPN).

### Start the node with a name and a cookie

[Short names](https://www.erlang.org/doc/apps/erts/erl_cmd.html#sname) work when Voyager and the node are on the same host, or on hosts that resolve each other by bare hostname:

Elixir:

```sh
iex --sname my_app --cookie my-secret-cookie -S mix phx.server
```

Erlang:

```sh
erl -sname my_app -setcookie my-secret-cookie
```

[Long names](https://www.erlang.org/doc/apps/erts/erl_cmd.html#name) are required when you connect by IP or fully qualified domain name:

Elixir:

```sh
iex --name my_app@127.0.0.1 --cookie my-secret-cookie -S mix phx.server
```

Erlang:

```sh
erl -name my_app@127.0.0.1 -setcookie my-secret-cookie
```

For a Mix release set the equivalent [environment variables](https://hexdocs.pm/mix/Mix.Tasks.Release.html#module-environment-variables) instead:

```sh
RELEASE_DISTRIBUTION=name RELEASE_NODE=my_app@10.0.0.5 RELEASE_COOKIE=my-secret-cookie bin/my_app start
```

`RELEASE_DISTRIBUTION=sname` gives you short names.

For an Erlang release put the same `erl` flags in its `vm.args`:

```sh
-name my_app@10.0.0.5
-setcookie my-secret-cookie
```

`-sname` gives you short names.

IPv6 works too: start the node with the IPv6 carrier and use an IPv6 address as the host, for example:

Elixir:

```sh
iex --name my_app@::1 --cookie my-secret-cookie --erl "-proto_dist inet6_tcp" -S mix phx.server
```

Erlang:

```sh
erl -name my_app@::1 -setcookie my-secret-cookie -proto_dist inet6_tcp
```

### Fill in the form

- **Node name**: exactly what you passed to `--sname` or `--name` (`-sname` / `-name` in `vm.args`). Short names look like `my_app@my-machine`, long names like `my_app@10.0.0.5` or `my_app@server.company.com`.
- **`--sname` / `--name` toggle** next to the node name: must match how the node was started. A short-named node and a long-named Voyager cannot see each other, even on the same machine.
- **Cookie**: the value of `--cookie` / `RELEASE_COOKIE` (Elixir) or [`-setcookie`](https://www.erlang.org/doc/apps/erts/erl_cmd.html#setcookie) (Erlang). If the node was started without an explicit cookie it uses the one in `~/.erlang.cookie` on its host.
- **Remember cookie**: stores the cookie encrypted in Voyager's local database so the next connect is one click.

## SSH tunnel

Use this for a node behind a firewall or bastion, which is the usual production setup. Voyager opens an SSH session to a host that can reach the node, forwards the distribution port through it, and connects as if the node were local.

### What the remote side needs

- An SSH login to the host: a key loaded in your local SSH agent, a private key file, or a password.
- The node must be reachable from that host: same machine, or a host that routes to it.
- [`epmd`](https://www.erlang.org/doc/apps/erts/epmd_cmd.html) running on the node's host (default port 4369). Voyager asks `epmd` which port the node listens on before opening the tunnel.

### Fill in the form

- **SSH User / SSH Host**: the login you would use with `ssh user@host`.
- **Node Name**: the node's name as seen *from the SSH host*. For a node on the same machine as the SSH server `my_app@127.0.0.1` is typical. The `--sname` / `--name` toggle next to it works as for direct connections.
- **Cookie**: same as for direct connections.
- **Authentication**: **SSH Agent** (default) uses the keys your local `ssh-agent` already holds. One catch: Erlang's [SSH agent client](https://www.erlang.org/doc/apps/ssh/ssh_agent.html) asks the agent for a single key per key type and tries only the first one it gets, so with two ed25519 keys loaded only the one added first is ever offered. If the host wants the other one, load it alone (`ssh-add -D`, then `ssh-add ~/.ssh/that_key`) or use a different key type for it. **Password** asks for the account password instead and can remember it encrypted. **Key file** reads a private key from **Identity file** (**Browse** works in the desktop app). If the key is protected by a passphrase, Voyager asks for it on connect and does not store it. Keys with unsupported ciphers, or keys that take too long to unlock, fail with a message under the field; use **SSH Agent** or **Password** instead.
- **Advanced**: **SSH Port** (default 22) and **EPMD Port** (default 4369). Change them only when the host runs SSH or `epmd` on a non-standard port. With **SSH Agent**, **Agent socket** points Voyager at an agent other than the one in `SSH_AUTH_SOCK`, such as 1Password's.

### Host key verification

Voyager checks the SSH host's key against `/etc/ssh/ssh_known_hosts`, `~/.ssh/known_hosts` and its own `known_hosts`, kept next to its database in the app's data directory.

- **A new host** opens **Unknown host key** with the host's fingerprint. Compare it with the server's before you click **Trust and connect**; Voyager then saves the key in its own `known_hosts` only. With **Password** authentication the dialog warns that the password is sent to the host once you trust it.
- **A changed key** opens **Remote host identification has changed**, with the new fingerprint and the file and line of the old key. If you expected the change, confirm the new fingerprint with the server's administrator, then remove the old key: for a key in Voyager's own `known_hosts`, click **Remove old key** and Voyager asks you to trust the new one. For a key in `~/.ssh/known_hosts` or `/etc/ssh/ssh_known_hosts` it shows the `ssh-keygen -R` command to run instead.

The SSH Tunnel option is disabled when Voyager was not started with its `proxy_epmd` module. That is how the local BEAM learns to route distribution traffic through the tunnel; the packaged desktop app always enables it, and in development `dev/server.sh` or `mix tauri.dev` does.

### Import hosts from your SSH config

**Import SSH config** lists the hosts in a config file so you do not have to retype them. Leave **Config file** empty to read `~/.ssh/config`, or enter another path (**Browse** works in the desktop app). Voyager remembers the path and reads the file again after a restart.

- **Click a host** to fill in SSH User, SSH Host, SSH Port, the identity file and the agent socket. Fields the host does not set stay empty or at their defaults. A host with several `IdentityFile` entries uses the first one. Node Name and Cookie are not in an SSH config, so you still enter those, and you still choose the **Authentication** method. The exception is a host with `IdentityAgent none`: it selects **Key file** when it has an `IdentityFile`, and **Password** otherwise.
- **×** removes a host from the list, for example `github.com`, which has no node to connect to. Your config file is not changed, and reloading brings the host back.

Voyager reads only `Host`, `HostName`, `User`, `Port`, `IdentityFile` and `IdentityAgent`, follows a top-level `Include`, and skips everything else. A host whose own `Host` block has a skipped setting gets a warning badge; hover it to see which settings and why: not supported, a value Voyager cannot use (such as `%h` tokens or `$VARS`), or a skipped block. Skipped settings from top-level lines, `Host *` and other wildcard blocks, and `Match` blocks are listed above the hosts instead. Patterns such as `*.internal` are not listed as hosts, but their settings still apply to the hosts they match.

MCP clients can list the same hosts with the `list_ssh_config_hosts` tool, from the imported file or from `~/.ssh/config` when none is imported. This includes hostnames, users and key paths, but never the keys themselves.

## Voyager's own node and saved connections

- Voyager starts its own distributed node named `voyager<suffix>`, with host `127.0.0.1` for long names and `localhost` for short names. Set the suffix under **Settings → Distribution** to run several Voyager instances side by side.
- Voyager's own cookie is random per launch; only the target node's cookie is needed.
- Recent connections are saved in a local SQLite database; secrets are encrypted before being written. The encryption key never leaves your machine — it is generated on first boot at `~/.voyager/vault.key` (readable only by you), so losing that file makes previously stored secrets unrecoverable.

## When it does not connect

The form shows the reason under the field it relates to.

- **"Node not found"** or **"Node unreachable"**: the node is not running, the name is wrong, or the node is not distributed. Run `node()` in the node's shell (`node().` in Erlang); `:nonode@nohost` (`nonode@nohost`) means no name was given at boot. Over SSH the name must be registered with `epmd` on the SSH host; set a non-standard `epmd` port under **Advanced**.
- **"Name type mismatch"**: flip the `--sname` / `--name` toggle to match how the node was started.
- **"Connection refused"**, **"Connection timed out"**, **"Host not found"** or **"Host unreachable"**: the host or a port is not reachable. For a direct connection check that `epmd` (4369) and the distribution port (random by default, you can pin it with [`inet_dist_listen_min` / `inet_dist_listen_max`](https://www.erlang.org/doc/apps/kernel/kernel_app.html#inet_dist_listen)) are open in the firewall. Over SSH these refer to the SSH host and port; also check that the SSH host itself can reach the node.
- **"Could not reach epmd on the host"**: `epmd` is not running on the node's host, or port 4369 is blocked.
- **"SSH authentication failed"**: with SSH Agent, check that `ssh-add -l` lists a key the host accepts and that the agent is running. If it lists several keys of the same type, only the first is tried; see the Authentication note above. With Password, check the password. With Key file, check that the host accepts that key. Try `ssh user@host` from a terminal first.
- **"SSH host key changed"**: see [Host key verification](#host-key-verification). Do not connect until you know why the key changed.
- **"Authentication failed - the Erlang cookie does not match"** (direct) or **"Handshake failed"** (SSH): the node logs `** Connection attempt from disallowed node ... **`. Compare the cookie with [`:erlang.get_cookie()`](https://www.erlang.org/doc/apps/erts/erlang.html#get_cookie/0) (`erlang:get_cookie().` in Erlang) on the node.
- **"Node runs OTP … - Voyager requires OTP 27 or newer"**: upgrade the node's Erlang/OTP.
- **"Could not load the Voyager agent on the node"**: usually the node's release does not include the `compiler` application. Add it to the release.
- **Name resolves differently**: a long name must resolve to the same address from Voyager and from the node. When in doubt use an IP address instead of a hostname.
