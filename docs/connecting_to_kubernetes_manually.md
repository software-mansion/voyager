# Connecting to Kubernetes manually

A pod is not reachable from your machine by default. Voyager's **Direct** and **SSH Tunnel** modes
can still reach a node in a pod through a tunnel you open yourself. This guide shows which tunnel
fits which node.

The requirements from [Connecting to a node](connecting_to_a_node.md) still apply: the node is
distributed, you know its cookie, and it runs OTP 27 or later with the `compiler` application.

## Why the node name decides

Direct and SSH Tunnel connect to the address after `@` in the node name, and the name you enter
must be exactly the node's own name. You cannot enter `my_app@127.0.0.1` for a node named
`my_app@10.42.0.16`, even when a port-forward puts it on `127.0.0.1`: the connection fails. The
tunnel has to make the address in the real name lead to the node.

## 1. Find the node name, cookie and distribution port

Ask the node. Replace `my_app` with your release name (`ls bin` in the pod shows it), and add
`-c <container>` if the pod has more than one container:

```sh
kubectl exec -n <namespace> <pod> -- bin/my_app rpc 'IO.puts(node()); IO.puts(Node.get_cookie()); IO.inspect(:erl_epmd.names())'
```

```
my_app@10.42.0.16
MY_SECRET_COOKIE
{:ok, [{~c"my_app", 9100}, {~c"rpc-…", 41235}]}
```

1. The node name.
2. The cookie.
3. The nodes registered with `epmd` in the pod. The distribution port is the number next to your
   node's name, here `9100`. Ignore names starting with `rpc-`: that is the command you just ran.
   `{:error, :address}` means the pod runs without `epmd`, which none of the approaches below
   support.

These commands need `pods/exec`. Without it, ask whoever deploys the app. For an Erlang release,
open `bin/<release> remote_console` in the pod and run `node().`, `erlang:get_cookie().` and
`erl_epmd:names().`

Unless the release pins it, the distribution port changes every time the node restarts, and a name
built from the pod IP changes every time the pod is replaced. Check both again after a restart.

## 2. Choose an approach

| Node name | Approaches |
| --- | --- |
| `my_app@127.0.0.1` | [Port-forward and Direct](#port-forward-and-direct) |
| `my_app@10.42.0.16` (pod IP) | [VPN and Direct](#vpn-and-direct), [SSH Tunnel through a bastion](#ssh-tunnel-through-a-bastion), [Port-forward with a loopback alias](#port-forward-with-a-loopback-alias) |
| `my_app@10-42-0-16.prod.pod.cluster.local` or `my_app@my-app-0.my-app.prod.svc.cluster.local` (cluster DNS) | [SSH Tunnel through a bastion](#ssh-tunnel-through-a-bastion) that resolves cluster DNS, [Port-forward with a hosts entry](#port-forward-with-a-hosts-entry) |
| `my_app@my-app-7d9f8-abcde` (short name) | [Port-forward with a hosts entry](#port-forward-with-a-hosts-entry) |
| any of these | [SSH Tunnel to `sshd` in the pod](#ssh-tunnel-to-sshd-in-the-pod), if you can add a container |

What each approach needs:

| Approach | Needs |
| --- | --- |
| Port-forward and Direct | `kubectl` |
| VPN and Direct | a VPN that routes the pod network |
| SSH Tunnel through a bastion | an SSH login to a machine that reaches the pod IPs |
| Port-forward with a loopback alias | `kubectl`, `sudo` |
| Port-forward with a hosts entry | `kubectl`, `sudo`; one pod at a time |
| SSH Tunnel to `sshd` in the pod | `kubectl`, an `sshd` container in the pod |

The port-forward approaches forward the pod's `epmd` on port 4369. If `kubectl` says port 4369 is
in use, a local `epmd` is running: stop your local Erlang and Elixir nodes and run `epmd -kill`.

## Port-forward and Direct

For a node named `my_app@127.0.0.1`.

1. Forward `epmd` and the distribution port, keeping both numbers:

   ```sh
   kubectl port-forward -n <namespace> pod/<pod> 4369:4369 9100:9100
   ```

2. Choose **Direct**, enter `my_app@127.0.0.1` and the cookie, and connect. Keep the terminal
   open: stopping the forward ends the session.

Voyager asks `epmd` on `127.0.0.1:4369` for the port, `epmd` in the pod answers `9100`, and Voyager
connects to `127.0.0.1:9100`; both go through the forward.

If you control the deployment and the app does not form a cluster, naming the node
`my_app@127.0.0.1` (`RELEASE_DISTRIBUTION=name` and `RELEASE_NODE=my_app@127.0.0.1` in
`rel/env.sh.eex`) makes this approach work for it.

## VPN and Direct

For a node named `my_app@<pod IP>`, when a VPN (WireGuard, Tailscale, a cloud VPN) routes the pod
network to your machine.

1. Check that the pod is reachable:

   ```sh
   nc -vz <pod IP> 4369
   ```

   If it times out, the VPN does not route pod IPs, which is common on overlay networks. Use
   another approach.

2. Choose **Direct**, enter `my_app@<pod IP>` and the cookie, and connect.

## SSH Tunnel through a bastion

For a node named `my_app@<pod IP>`, or a cluster DNS name, when you can SSH into a machine that
reaches the pod IPs: a bastion in the cluster's network, or one of the cluster's nodes.

1. On that machine, check that the pod is reachable: `nc -vz <pod IP> 4369`. For a cluster DNS
   name, check that it resolves there: `getent hosts <host part of the node name>`. A bastion
   running as a pod resolves cluster DNS; a cluster node usually does not.
2. Choose **SSH Tunnel**. Enter that machine as **SSH Host** with your SSH user, the node name and
   the cookie, and connect.

Voyager asks `epmd` on the pod through the SSH connection and tunnels the distribution port. The
SSH server must allow TCP forwarding (`AllowTcpForwarding yes`), and jump hosts (`ProxyJump`) are
not supported.

## Port-forward with a loopback alias

For a node named `my_app@<pod IP>`, without a VPN or a bastion. The alias makes the pod's address
exist on your machine, and the forward listens on it.

macOS:

```sh
sudo ifconfig lo0 alias 10.42.0.16
kubectl port-forward -n <namespace> --address 10.42.0.16 pod/<pod> 4369:4369 9100:9100
```

Linux:

```sh
sudo ip addr add 10.42.0.16/32 dev lo
kubectl port-forward -n <namespace> --address 10.42.0.16 pod/<pod> 4369:4369 9100:9100
```

Choose **Direct**, enter `my_app@10.42.0.16` and the cookie, and connect.

When you are done, remove the alias: `sudo ifconfig lo0 -alias 10.42.0.16` on macOS,
`sudo ip addr del 10.42.0.16/32 dev lo` on Linux.

## Port-forward with a hosts entry

For a node named after cluster DNS or a short pod hostname. The entry points that name at your
machine:

```sh
echo "127.0.0.1 my-app-0.my-app.prod.svc.cluster.local" | sudo tee -a /etc/hosts
kubectl port-forward -n <namespace> pod/my-app-0 4369:4369 9100:9100
```

Choose **Direct**, enter the node's full name and the cookie, and connect. For a short name such as
`my_app@my-app-7d9f8-abcde`, put `127.0.0.1 my-app-7d9f8-abcde` in `/etc/hosts` and choose
`--sname`.

This reaches one pod at a time, because every pod needs the same two local ports. Remove the line
from `/etc/hosts` when you are done.

## SSH Tunnel to `sshd` in the pod

For any node name, if you can add an `sshd` container to the pod. Containers in a pod share one
network, so the node is on the `sshd` container's loopback.

1. Forward the `sshd` port:

   ```sh
   kubectl port-forward -n <namespace> pod/<pod> 2222:<sshd port>
   ```

2. Choose **SSH Tunnel**. Enter `127.0.0.1` as **SSH Host**, `2222` as **SSH Port** under
   **Advanced**, your SSH user, the node name and the cookie, and connect.

The `sshd` container must allow TCP forwarding (`AllowTcpForwarding yes`), which some minimal
images turn off.

## When it does not connect

- **"Node unreachable"**, **"Connection timed out"** or **"Host not found"** with Direct: the address
  after `@` does not lead to the node. Pick an approach from the table for this node name.
- **"Node not found"**: the forward targets a different pod, the part of the name before `@` is
  wrong, or the pod runs without `epmd`.
- **"Authentication failed"** or **"Handshake failed"**: the cookie is wrong; the pod logs
  `Connection attempt from node … rejected. Invalid challenge reply.` The same error with the right
  cookie means the node name is not exactly the one the node printed.
- **`error: unable to listen on any of the requested ports`**: a local port is taken. Port 4369
  usually means a local `epmd`; see [Choose an approach](#2-choose-an-approach).
- **It worked yesterday**: the pod was replaced or the node restarted. Get the node name and
  distribution port again.
- **The session drops**: the port-forward ended. `kubectl port-forward` stops when the pod goes away
  and can be cut by an idle timeout in front of the cluster's API server.
