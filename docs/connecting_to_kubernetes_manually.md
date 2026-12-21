# Connecting to Kubernetes manually

A pod is not reachable from your machine by default. Voyager's **Direct** and **SSH Tunnel** modes
can still reach a node in a pod through a tunnel you open yourself:

- [Port-forward and Direct](#port-forward-and-direct): `kubectl`. Unless the node name ends in
  `@127.0.0.1`, you also need `sudo` on your machine for one command, which points the node's
  address at your machine.
- [SSH Tunnel through an SSH host](#ssh-tunnel-through-an-ssh-host): an SSH login to a machine that
  reaches the pods.
- [SSH Tunnel to `sshd` in the pod](#ssh-tunnel-to-sshd-in-the-pod): an `sshd` container next to
  your app.

The requirements from [Connecting to a node](connecting_to_a_node.md) still apply: the node is
distributed, you know its cookie, and it runs OTP 27 or later with the `compiler` application.

## Let your agent do it

If your coding agent can run `kubectl` and is connected to Voyager's
[MCP server](../README.md#mcp-server), give it this prompt:

```text
Connect Voyager to my Elixir or Erlang node in a Kubernetes pod. Follow this guide:
https://github.com/software-mansion/voyager/blob/main/docs/connecting_to_kubernetes_manually.md

Namespace: <namespace>. Pod: <pod>.

1. Find the node name and the distribution port with the command from section 1, but leave the
   cookie out of it. Never print or read the cookie: I will type it into Voyager myself.
2. Choose the approach from section 2 that fits the node name. Ask me before you use an SSH host.
   Do not change anything in the cluster.
3. Give me every `sudo` command to run myself, with the command that undoes it.
4. Run `kubectl port-forward` in the background and keep it running.
5. Call Voyager's `connect` tool with the node name and name type, and for an SSH approach also
   `ssh_host`, `ssh_user` and `ssh_port`. When it returns `awaiting_user`, give me a filled-in
   command that prints only the cookie, to run in my own terminal, and ask me to enter the cookie
   in Voyager. Then call it again.
6. If it fails, use "When it does not connect". When I am done, stop the forward and list what is
   left to clean up.
```

## 1. Find the node name, cookie and distribution port

Set the namespace, the pod and the release name. Replace each `<…>`, including the angle brackets:

```sh
NAMESPACE=<namespace>
POD=<pod>
APP=<my_app>
```

- `kubectl get pods -n <namespace>` lists the pods. Pick one that is `Running`.
- `<my_app>` is your release name. `kubectl exec -n <namespace> <pod> -- ls bin` lists it. It is
  not `server` or `migrate`: those start the app or run migrations.

Then ask the node:

```sh
kubectl exec -n "$NAMESPACE" "$POD" -- "bin/$APP" rpc 'IO.puts(node()); IO.puts(Node.get_cookie()); IO.inspect(:erl_epmd.names())'
```

If the pod has several containers, `kubectl` uses the first one. Add `-c <container>` after
`"$POD"` if your app runs in another one.

```
my_app@10.42.0.16
MY_SECRET_COOKIE
{:ok, [{~c"my_app", 9100}, {~c"rpc-…", 41235}]}
```

| Line | What it is |
| --- | --- |
| `my_app@10.42.0.16` | The node name. Enter it in Voyager exactly as printed. |
| `MY_SECRET_COOKIE` | The cookie. |
| `{~c"my_app", 9100}` | The distribution port, next to the part of the node name before `@`. Ignore `rpc-…`: that is the command you just ran. |

Ignore any warning lines printed before these three. The last line comes from `epmd`, a small
program next to the node that tells callers, on port 4369, which port the node listens on. That
port is the distribution port.

`{:error, :address}` on the last line means the pod runs without `epmd`. None of the approaches
below work then.

The later commands also use two values from this output: `<node-host>` is the part of the node
name after `@` (`10.42.0.16` above) and `<dist-port>` is the distribution port (`9100` above). Set
them, and run the later commands in the same terminal:

```sh
NODE_HOST=<node-host>
DIST_PORT=<dist-port>
```

> [!NOTE]
> A default Elixir release uses a short name built from the pod's hostname, such as
> `my_app@my-app-7d9f8-abcde`. Choose `--sname` in Voyager for it.

> [!WARNING]
> Unless the release pins it, the distribution port changes every time the node restarts, and a
> name built from the pod IP or hostname changes every time the pod is replaced. Check both again
> after a restart.

If the command fails:

- **`no such file or directory`**: the container does not start in the release directory. Use the
  full path in the command, such as `"/app/bin/$APP"`.
- **`RPC failed with reason …`**: the entrypoint script sets the node name or cookie before it
  starts the release, and `kubectl exec` does not see them. Read them from the pod's command or
  its logs.
- **Forbidden**: you lack `pods/exec`. Ask whoever deploys the app for the values.

For an Erlang release built with rebar3 or relx, ask the node with `eval`:

```sh
kubectl exec -n "$NAMESPACE" "$POD" -- "bin/$APP" eval '{node(), erlang:get_cookie(), erl_epmd:names()}.'
```

```
{'my_app@10.42.0.16', 'MY_SECRET_COOKIE', {ok, [{"my_app", 9100}]}}
```

The three values are the node name, the cookie and the distribution port. Enter the name and the
cookie in Voyager without the single quotes.

## 2. Choose an approach

| Approach | Node names | Needs |
| --- | --- | --- |
| [Port-forward and Direct](#port-forward-and-direct) | any | `kubectl`; `sudo` for one local command, unless the name ends in `@127.0.0.1` |
| [SSH Tunnel through an SSH host](#ssh-tunnel-through-an-ssh-host) | a pod IP or a cluster DNS name after `@` | an SSH login to a machine that reaches the pods |
| [SSH Tunnel to `sshd` in the pod](#ssh-tunnel-to-sshd-in-the-pod) | any | `kubectl`, an `sshd` container in the pod |

Prefer the first two approaches. The third adds an SSH server to your app's pod, so use it only
when neither of the others is possible.

**Why the node name decides.** Direct connects to the address after `@` in the node name, and the
name you enter must be exactly the node's own name, so you cannot enter `127.0.0.1` instead. A
port-forward listens on `127.0.0.1`, so for a node named `<my_app>@<pod-ip>` you first make
`<pod-ip>` point at your machine. SSH Tunnel keeps the real name and sends the connection through
the tunnel itself.

**Cluster behind a VPN.** If your cluster's API server is only reachable over a VPN, connect it
first. `kubectl`, including `port-forward`, then works as usual, and so do the approaches below.

## Port-forward and Direct

For a node named `<my_app>@<pod-ip>`, the usual name when the app forms a cluster on Kubernetes.
For a different name, see [Other node names](#other-node-names). Step 1 needs `sudo` on your
machine; the port-forward itself does not. The approach reaches one pod at a time. Prefer
[SSH Tunnel through an SSH host](#ssh-tunnel-through-an-ssh-host) if you connect often.

1. Add the pod IP to your loopback interface. While the alias exists, any real host with that IP
   is unreachable from your machine. For an IPv6 pod IP, use the variants at the end of this step.

   On macOS:

   ```sh
   sudo ifconfig lo0 alias "$NODE_HOST" netmask 255.255.255.255
   ```

   Remove it when you are done: `sudo ifconfig lo0 -alias "$NODE_HOST"`.

   On Linux:

   ```sh
   sudo ip addr add "$NODE_HOST/32" dev lo
   ```

   Remove it when you are done: `sudo ip addr del "$NODE_HOST/32" dev lo`.

   For an IPv6 pod IP, use `/128` instead of `/32` on Linux. On macOS, add the alias with
   `sudo ifconfig lo0 inet6 "$NODE_HOST" prefixlen 128 alias` and remove it with
   `sudo ifconfig lo0 inet6 "$NODE_HOST" -alias`.

2. Forward `epmd` (port 4369) and the distribution port on that address:

   ```sh
   kubectl port-forward -n "$NAMESPACE" --address "$NODE_HOST" "pod/$POD" 4369:4369 "$DIST_PORT:$DIST_PORT"
   ```

   It prints `Forwarding from <pod-ip>:4369 -> 4369` and keeps running.

3. Choose **Direct**, enter the node name and the cookie, and connect. Keep the terminal open:
   stopping the forward (Ctrl-C) ends the session.

The forward needs the `pods/portforward` permission.

### How it works

1. The alias makes the pod IP an address of your own machine.
2. `kubectl port-forward` listens on that address, on port 4369 and on the distribution port, and
   passes each connection to the same port in the pod.
3. Voyager asks `epmd` at the address after `@` for the node's port. `epmd` in the pod answers
   with the distribution port.
4. Voyager connects to the same address on that port, and the forward passes the connection to the
   node.

### Other node names

**`<my_app>@127.0.0.1`**: the address is already your own machine. Skip step 1 and forward without
`--address`:

```sh
kubectl port-forward -n "$NAMESPACE" "pod/$POD" 4369:4369 "$DIST_PORT:$DIST_PORT"
```

Then continue with step 3. If you control the deployment and the app does not form a cluster,
naming the node `<my_app>@127.0.0.1` (`RELEASE_DISTRIBUTION=name` and
`RELEASE_NODE=<my_app>@127.0.0.1` in `rel/env.sh.eex`) makes this approach work without `sudo`.

**Cluster DNS or short name** (`<my_app>@<pod>.<service>.<namespace>.svc.cluster.local`,
`<my_app>@<pod>`): instead of step 1, point the host part at your machine in `/etc/hosts`. The
line ends in `# voyager` so you can remove it later:

```sh
printf '\n127.0.0.1 %s # voyager\n' "$NODE_HOST" | sudo tee -a /etc/hosts
```

Remove the line when you are done. This keeps the previous file as `/etc/hosts.bak`:

```sh
sudo sed -i.bak '/ # voyager$/d' /etc/hosts
```

Then forward without `--address`:

```sh
kubectl port-forward -n "$NAMESPACE" "pod/$POD" 4369:4369 "$DIST_PORT:$DIST_PORT"
```

Continue with step 3, and choose `--sname` for a short name.

## SSH Tunnel through an SSH host

The SSH host is a machine that accepts your SSH login and has network access to the pods. Voyager
logs in to it, and the SSH host opens the connections to the node. You change nothing in the
cluster.

The SSH host must:

- accept your SSH login directly from your machine;
- reach the pod on port 4369 and on the distribution port;
- resolve the address after `@` in the node name, if that is a DNS name;
- allow TCP forwarding (`AllowTcpForwarding yes` in its `sshd` config).

It works when the address after `@` is a pod IP or a cluster DNS name. A name without dots after
`@`, or `127.0.0.1`, leads to the node only inside its own pod: use
[Port-forward and Direct](#port-forward-and-direct) for those.

### How it works

1. Voyager logs in to the SSH host.
2. Through the SSH connection, the SSH host connects to `epmd` in the pod and Voyager learns the
   distribution port.
3. Voyager opens a second SSH tunnel to that port and connects to the node under its real name.

The SSH host opens the connections to the pod, so the pod only has to be reachable from the SSH
host, not from your machine.

### Choose an SSH host

| SSH host | Reaches |
| --- | --- |
| A cluster node (k3s, kubeadm, on-premises) | Pod IPs. Usually not cluster DNS names. |
| A VM in the cluster's network | Pod IPs, when pods get addresses in that network (EKS by default, VPC-native GKE). |
| A pod running `sshd`, reached with `kubectl port-forward` | Pod IPs and cluster DNS names. Works wherever `kubectl` does. |

Run these checks on the SSH host before you connect. The variables from section 1 are not set there,
so set `NODE_HOST` again:

```sh
NODE_HOST=<node-host>
nc -vz "$NODE_HOST" 4369
getent hosts "$NODE_HOST"
sudo sshd -T | grep allowtcp
```

The first command must report the port as open. The second must print an address; it only matters
when the node name holds a DNS name. The third must print `allowtcpforwarding yes`. If `nc` or
`sudo` is not available on the SSH host, skip that check.

### Connect

1. If the SSH host is a pod, forward its `sshd` port first. `<ssh-pod>` is the pod that runs
   `sshd`:

   ```sh
   kubectl port-forward -n <namespace> pod/<ssh-pod> 2222:<sshd-port>
   ```

   In the next steps, use `127.0.0.1` as **SSH Host** and `2222` as **SSH Port**.

2. Choose **SSH Tunnel**.
3. Enter the address of the SSH host as **SSH Host** and your login as **SSH User**, then the node
   name and the cookie. **SSH Port** is under **Advanced**.
4. Under **Authentication**, keep **SSH Agent** if `ssh-add -l` lists your key. Otherwise choose
   **Key file** or **Password**.
5. Connect. The first time, Voyager shows **Unknown host key**: choose **Trust and connect**.

Jump hosts (`ProxyJump`) are not supported: Voyager has to connect to the SSH host directly.

> [!IMPORTANT]
> If the SSH host cannot reach the pod, cannot resolve its name, or forbids TCP forwarding, Voyager
> shows **"Unexpected response from remote epmd"**. In this approach a wrong node name or cookie
> shows the same message. Check both, then run the checks above again on the SSH host.

## SSH Tunnel to `sshd` in the pod

Use this approach only when the other two are not possible. It adds an SSH server to your app's
pod, and anyone with its private key can reach the node and run code on it.

An `sshd` container next to the app's container works for any node name. Containers in a pod share
one network, so `sshd` reaches `epmd` and the node on `127.0.0.1`, and Voyager connects through it
as through any other SSH host.

This page does not cover building the container. It must accept your SSH key and allow TCP
forwarding (`AllowTcpForwarding yes`), which some images turn off. These pages cover the setup:

- [Sidecar containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/) in
  the Kubernetes docs: how to add a second container to a pod.
- [`linuxserver/openssh-server`](https://docs.linuxserver.io/images/docker-openssh-server/): a
  ready `sshd` image, with the settings for the user, the public key and the port.
- [`openssh-server-ssh-tunnel`](https://github.com/linuxserver/docker-mods/tree/openssh-server-ssh-tunnel):
  the add-on for that image that turns TCP forwarding on.
- [`sshd_config`](https://man.openbsd.org/sshd_config#AllowTcpForwarding) in the OpenSSH manual:
  every `sshd` setting, for an image you build yourself.

The `linuxserver/openssh-server` image runs as root, so a namespace that enforces the "restricted"
Pod Security level rejects it and needs a non-root `sshd` image instead.

Adding the container replaces the pod, so repeat
[section 1](#1-find-the-node-name-cookie-and-distribution-port) afterwards. Then:

1. Forward the `sshd` port. `<sshd-port>` is the port `sshd` listens on in the pod:

   ```sh
   kubectl port-forward -n "$NAMESPACE" "pod/$POD" 2222:<sshd-port>
   ```

2. Choose **SSH Tunnel**. Enter `127.0.0.1` as **SSH Host**, `2222` as **SSH Port** under
   **Advanced**, your SSH user, the node name and the cookie. Choose `--sname` for a short name.
3. Connect. The first time, Voyager shows **Unknown host key**: choose **Trust and connect**.

## Other setups

The approaches above are not the only ones. Any tunnel, VPN or proxy works if it gives Voyager what
the mode needs:

- **Direct**: Voyager asks `epmd` on port 4369, at the address after `@` in the node name, for the
  node's distribution port. It then connects to that port at the same address. Both ports must be
  reachable from your machine at that address, under the same numbers, and the name you enter must
  be exactly the node's own name.
- **SSH Tunnel**: Voyager logs in to the SSH host and opens both connections from there with SSH
  TCP forwarding: first to `epmd`, then to the distribution port. It tries the SSH host's own
  `127.0.0.1` first, then the address after `@` as the SSH host resolves it. The SSH host must
  allow TCP forwarding and accept a direct login.

For example, on a VPN that routes pod IPs to your machine, Direct needs no tunnel. See
[Connecting to a node](connecting_to_a_node.md) for both modes.

## When it does not connect

**Direct**

- **"Could not reach epmd on the host"**: the forward is not running, or the pod runs without
  `epmd`. Without `epmd`, `kubectl port-forward` stops with `error: lost connection to pod`.
- **"Node unreachable"**, **"Connection timed out"** or **"Host not found"**: the address after `@`
  does not lead to the node. Check that the loopback alias exists and the forward is running, or
  pick an SSH approach.
- **"Node not found"**: the forward targets a different pod, or the part of the name before `@` is
  wrong.
- **"Connection refused"**: the distribution port is not forwarded, or the node restarted on a new
  port. Get the port again.
- **"Authentication failed"**: the cookie is wrong, or the node name is not exactly the one the
  node printed.
- **"Name type mismatch"**: switch between `--sname` and `--name`.

**SSH Tunnel**

- **"Connection refused — check the SSH host and port"**: the forward to `sshd` is not running, or
  **SSH Port** is wrong.
- **"SSH authentication failed"**: the SSH user is wrong, or the server does not accept your key.
- **"Unexpected response from remote epmd"**: the SSH host could not reach `epmd` in the pod, or
  the pod runs without `epmd`. See [Choose an SSH host](#choose-an-ssh-host) for the checks. With
  an SSH host outside the pod, a wrong node name or cookie shows this too.
- **"Node not found on remote epmd"**, with `sshd` in the pod: the part of the name before `@` is
  wrong.
- **"Handshake failed"**, with `sshd` in the pod: the cookie is wrong, or the node name is not
  exactly the one the node printed.

**Both**

- With a wrong cookie, the pod logs `Connection attempt from node … rejected. Invalid challenge
  reply.`
- **`error: unable to listen on any of the requested ports`**: a local port is taken, usually by
  another `kubectl port-forward` that is still running. On Linux, port 4369 can also be a local
  `epmd`: stop your local Erlang and Elixir nodes and run `epmd -kill`. With `can't assign
  requested address`, the loopback alias is missing.
- **It worked yesterday**: the pod was replaced or the node restarted. Get the node name and
  distribution port again.
- **The session drops**: the port-forward ended. `kubectl port-forward` stops when the pod goes away
  and can be cut by an idle timeout in front of the cluster's API server.
