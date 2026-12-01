# Connecting to a node in Kubernetes

Voyager reaches a node in a pod through `kubectl port-forward`, the same way you would from a
terminal. You need no VPN, no bastion and no change to the pod.

The requirements from [Connecting to a node](connecting_to_a_node.md) still apply: the node is
distributed, you know its cookie, and it runs OTP 27 or later with the `compiler` application.

## Before you start

`kubectl` is installed and works in your terminal:

```sh
kubectl get pods -n <namespace>
```

Your user needs these rights in the pod's namespace:

```yaml
rules:
  - apiGroups: [""]
    resources: [pods]
    verbs: [get, list]
  - apiGroups: [""]
    resources: [pods/portforward]
    verbs: [create]
```

## Find the node name and cookie

Ask the node itself. Replace `my_app` with your release name (`ls bin` in the pod shows it), and
add `-c <container>` if the pod has more than one container:

```sh
kubectl exec -n <namespace> <pod> -- bin/my_app rpc 'IO.puts(node()); IO.puts(Node.get_cookie())'
```

The first line is the node name, the second the cookie. For an Erlang release, open
`bin/<release> remote_console` in the pod and run `node().` and `erlang:get_cookie().`

These commands need `pods/exec`. Without it, ask whoever deploys the app for the node name and
cookie.

Common node names:

| Node name | Where it comes from |
| --- | --- |
| `my_app@10.42.0.16` | the pod IP, as set up for `dns_cluster` or libcluster |
| `my_app@10-42-0-16.prod.pod.cluster.local` | libcluster's Kubernetes strategy in DNS mode |
| `my_app@my-app-0.my-app.prod.svc.cluster.local` | a StatefulSet with a headless Service |
| `my_app@my-app-7d9f8-abcde` | release defaults: a short name with the pod hostname |

A name built from the pod IP changes every time the pod is replaced.

## Connect

1. On the Connect page choose **Kubernetes**.
2. Pick the **Context**, **Namespace** and **Pod**. If Voyager cannot list namespaces, type the
   namespace name.
3. Enter the **Node name** exactly as the node printed it. Choose `--name` when the part after `@`
   contains a dot (an IP address or a DNS name), `--sname` otherwise.
4. Enter the **Cookie** and connect.

Voyager asks `epmd` in the pod for the node's distribution port, forwards that port to your machine
and connects. The node keeps its real name; its address does not have to be reachable from your
machine.

If the node runs without `epmd` (`-start_epmd false`), open **Advanced** and enter the
**Distribution port**: the value of `-erl_epmd_port` in the node's `vm.args` or `ERL_FLAGS`.

Voyager runs the `kubectl` on your `PATH` with your kubeconfig, so cloud login plugins (`aws`,
`gke-gcloud-auth-plugin`, `kubelogin`) work as in your terminal.

## Other ways

You can also open a tunnel yourself and use **Direct** or **SSH Tunnel**. Both connect to the
address after `@` in the node name, so the tunnel has to make that address lead to the node; which
tunnel works depends on the node name. The three common cases are below, and
[Connecting to Kubernetes manually](connecting_to_kubernetes_manually.md) covers the rest.

### Port-forward and Direct

For a node named `my_app@127.0.0.1`.

1. Read the node's distribution port from `epmd` in the pod:

   ```sh
   kubectl exec -n <namespace> <pod> -- bin/my_app rpc 'IO.inspect(:erl_epmd.names())'
   # {:ok, [{~c"my_app", 9100}, {~c"rpc-…", 41235}]}
   ```

   The port is the number next to your node's name, here `9100`. Ignore names starting with `rpc-`:
   that is the command you just ran.

2. Forward `epmd` and the distribution port, keeping both numbers:

   ```sh
   kubectl port-forward -n <namespace> pod/<pod> 4369:4369 9100:9100
   ```

3. Choose **Direct**, enter `my_app@127.0.0.1` and the cookie, and connect. Keep the terminal
   open: stopping the forward ends the session.

Voyager asks `epmd` on `127.0.0.1:4369` for the port, `epmd` in the pod answers `9100`, and Voyager
connects to `127.0.0.1:9100`; both go through the forward. If `kubectl` says port 4369 is in use, a
local `epmd` is running: stop your local Erlang and Elixir nodes and run `epmd -kill`.

### VPN and Direct

For a node named `my_app@<pod IP>`, when a VPN (WireGuard, Tailscale, a cloud VPN) routes the pod
network to your machine. Check that the pod is reachable:

```sh
nc -vz <pod IP> 4369
```

If it connects, choose **Direct** and enter `my_app@<pod IP>` and the cookie. If it times out, the
VPN does not route pod IPs, which is common on overlay networks; use SSH Tunnel instead.

### SSH Tunnel through a bastion

For a node named `my_app@<pod IP>`, when you can SSH into a machine that reaches the pod IPs: a
bastion in the cluster's network, or one of the cluster's nodes.

1. On that machine, check that the pod is reachable: `nc -vz <pod IP> 4369`.
2. Choose **SSH Tunnel**. Enter that machine as **SSH Host** with your SSH user, the node name
   `my_app@<pod IP>` and the cookie, and connect.

Voyager asks `epmd` at the pod IP through the SSH connection and tunnels the distribution port. The
SSH server must allow TCP forwarding (`AllowTcpForwarding yes`), and jump hosts (`ProxyJump`) are
not supported. Names built from cluster DNS work only if that machine resolves cluster DNS.

## When it does not connect

- **`kubectl` not found.** Install it, check that `kubectl version --client` works in a terminal,
  and restart Voyager.
- **Login error.** The cloud session behind your kubeconfig has expired. Run `aws sso login`,
  `gcloud auth login` or `az login` and connect again.
- **Forbidden.** Your user lacks one of the rights listed in [Before you start](#before-you-start).
- **Node not found in `epmd`.** The part of the node name before `@` is wrong, or the pod runs
  without `epmd`: enter the **Distribution port**.
- **The node rejects the connection.** The cookie is wrong, or the node name does not match what
  the node printed. With a wrong cookie the pod logs
  `Connection attempt from node … rejected. Invalid challenge reply.`
- **It worked yesterday.** The pod was replaced: pick the new pod, and get the node name again if it
  holds the pod IP.
- **The session drops.** The port-forward ended: the pod restarted or went away, or an idle timeout
  in front of the cluster's API server cut it. Connect again.
