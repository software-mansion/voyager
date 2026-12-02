# Connecting to Kubernetes manually

A pod is not reachable from your machine by default. Voyager's **Direct** and **SSH Tunnel** modes
can still reach a node in a pod through a tunnel you open yourself:

- [Port-forward and Direct](#port-forward-and-direct): only `kubectl`.
- [SSH Tunnel through a bastion](#ssh-tunnel-through-a-bastion): an SSH login to a machine that
  reaches the pods.
- [SSH Tunnel to `sshd` in the pod](#ssh-tunnel-to-sshd-in-the-pod): an `sshd` container next to
  your app.

The requirements from [Connecting to a node](connecting_to_a_node.md) still apply: the node is
distributed, you know its cookie, and it runs OTP 27 or later with the `compiler` application.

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

| Line | What it is |
| --- | --- |
| `my_app@10.42.0.16` | The node name. Enter it in Voyager exactly as printed. |
| `MY_SECRET_COOKIE` | The cookie. |
| `{~c"my_app", 9100}` | The distribution port, next to your node's name. Ignore `rpc-…`: that is the command you just ran. |

`{:error, :address}` on the last line means the pod runs without `epmd`. None of the approaches
below work then.

If the command fails:

- **`bin/my_app: not found`**: the container does not start in the release directory. Use the full
  path, such as `/app/bin/my_app`.
- **Cannot contact the node**: the entrypoint script sets the node name or cookie before it starts
  the release, and `kubectl exec` does not see them. Read them from the pod's command or its logs.
- **Forbidden**: you lack `pods/exec`. Ask whoever deploys the app for the values.

For an Erlang release, open `bin/<release> remote_console` in the pod and run `node().`,
`erlang:get_cookie().` and `erl_epmd:names().`

> [!NOTE]
> A default Elixir release uses a short name built from the pod's hostname, such as
> `my_app@my-app-7d9f8-abcde`. Choose `--sname` in Voyager for it.

> [!WARNING]
> Unless the release pins it, the distribution port changes every time the node restarts, and a
> name built from the pod IP or hostname changes every time the pod is replaced. Check both again
> after a restart.

## 2. Choose an approach

| Approach | Node names | Needs |
| --- | --- | --- |
| [Port-forward and Direct](#port-forward-and-direct) | `my_app@127.0.0.1`; others with `sudo` | `kubectl` |
| [SSH Tunnel through a bastion](#ssh-tunnel-through-a-bastion) | any the bastion reaches | an SSH login to a machine that reaches the pods |
| [SSH Tunnel to `sshd` in the pod](#ssh-tunnel-to-sshd-in-the-pod) | any | `kubectl`, an `sshd` container in the pod |

**Why the node name decides.** Direct connects to the address after `@` in the node name, and the
name you enter must be exactly the node's own name. A port-forward puts the pod on `127.0.0.1`, so
Direct reaches a node named `my_app@10.42.0.16` only if `10.42.0.16` leads to the forward. SSH
Tunnel keeps the real name and sends the connection through the tunnel itself, so any name works.

**Cluster behind a VPN.** If your cluster's API server is only reachable over a VPN, connect it
first. `kubectl`, including `port-forward`, then works as usual, and so do the approaches below.

## Port-forward and Direct

For a node named `my_app@127.0.0.1`.

1. Forward `epmd` and the distribution port, keeping both numbers:

   ```sh
   kubectl port-forward -n <namespace> pod/<pod> 4369:4369 9100:9100
   ```

2. Choose **Direct**, enter `my_app@127.0.0.1` and the cookie, and connect. Keep the terminal
   open: stopping the forward ends the session.

Voyager asks `epmd` on `127.0.0.1:4369` for the port, `epmd` in the pod answers `9100`, and Voyager
connects to `127.0.0.1:9100`. Both go through the forward.

The forward needs the `pods/portforward` permission. If `kubectl` says port 4369 is in use, a local
`epmd` is running: stop your local Erlang and Elixir nodes and run `epmd -kill`.

If you control the deployment and the app does not form a cluster, naming the node
`my_app@127.0.0.1` (`RELEASE_DISTRIBUTION=name` and `RELEASE_NODE=my_app@127.0.0.1` in
`rel/env.sh.eex`) makes this approach work for it.

### Other node names

For any other name, make its address lead to the forward on your machine. Both ways need `sudo`
and reach one pod at a time. Prefer an SSH approach if you connect often.

**Pod IP** (`my_app@10.42.0.16`): add the IP to your loopback interface and forward on it.

```sh
# macOS
sudo ifconfig lo0 alias 10.42.0.16 netmask 255.255.255.255
# Linux
sudo ip addr add 10.42.0.16/32 dev lo

kubectl port-forward -n <namespace> --address 10.42.0.16 pod/<pod> 4369:4369 9100:9100
```

Choose **Direct** and enter `my_app@10.42.0.16`. While the alias exists, any real host with that IP
is unreachable from your machine. Remove it when you are done: `sudo ifconfig lo0 -alias 10.42.0.16`
on macOS, `sudo ip addr del 10.42.0.16/32 dev lo` on Linux.

**Cluster DNS or short name** (`my_app@my-app-0.my-app.prod.svc.cluster.local`,
`my_app@my-app-7d9f8-abcde`): point the host part at your machine.

```sh
echo "127.0.0.1 my-app-0.my-app.prod.svc.cluster.local" | sudo tee -a /etc/hosts
kubectl port-forward -n <namespace> pod/my-app-0 4369:4369 9100:9100
```

Choose **Direct**, enter the full node name, and choose `--sname` for a short name. Remove the line
from `/etc/hosts` when you are done.

## SSH Tunnel through a bastion

For any node name, when you can SSH into a machine that reaches the pods. You change nothing in the
cluster.

### How it works

1. Voyager logs in to the bastion over SSH.
2. Through the SSH connection, the bastion connects to `epmd` in the pod and Voyager learns the
   distribution port.
3. Voyager opens a second SSH tunnel to that port and connects to the node under its real name.

The bastion opens the connections to the pod, so the pod only has to be reachable from the
bastion, not from your machine.

### Pick a bastion

| Bastion | Reaches |
| --- | --- |
| A cluster node (k3s, kubeadm, on-premises) | Pod IPs. Usually not cluster DNS names. |
| A VM in the cluster's network | Pod IPs, when pods get addresses in that network (EKS by default, VPC-native GKE). |
| A pod running `sshd`, reached with `kubectl port-forward` | Pod IPs and cluster DNS names. Works wherever `kubectl` does. |

Check it from the bastion before you connect:

```sh
nc -vz <pod IP> 4369          # the pod is reachable
getent hosts <host part>      # a DNS node name resolves (skip for pod IPs)
sudo sshd -T | grep allowtcp  # must print "allowtcpforwarding yes"
```

### Connect

1. Choose **SSH Tunnel**.
2. Enter the bastion as **SSH Host** with your SSH user, then the node name and the cookie. Choose
   `--sname` for a short name.
3. For a bastion pod, run `kubectl port-forward -n <namespace> pod/<bastion pod> 2222:<sshd port>`
   first, enter `127.0.0.1` as **SSH Host** and `2222` as **SSH Port** under **Advanced**.

Jump hosts (`ProxyJump`) are not supported: Voyager has to SSH into the bastion directly.

> [!IMPORTANT]
> If the bastion cannot reach the pod, cannot resolve its name, or forbids TCP forwarding, Voyager
> shows **"Unexpected response from remote epmd"**. Run the checks above again on the bastion.

## SSH Tunnel to `sshd` in the pod

For any node name, if you can add an `sshd` container to the pod. Containers in a pod share one
network, so the node is on the `sshd` container's loopback and no bastion is needed.

1. Forward the `sshd` port:

   ```sh
   kubectl port-forward -n <namespace> pod/<pod> 2222:<sshd port>
   ```

2. Choose **SSH Tunnel**. Enter `127.0.0.1` as **SSH Host**, `2222` as **SSH Port** under
   **Advanced**, your SSH user, the node name and the cookie. Choose `--sname` for a short name.

The `sshd` container must allow TCP forwarding (`AllowTcpForwarding yes`), which some minimal
images turn off.

## When it does not connect

**Direct**

- **"Node unreachable"**, **"Connection timed out"** or **"Host not found"**: the address after `@`
  does not lead to the node. Check the forward is running, or pick an SSH approach.
- **"Node not found"**: the forward targets a different pod, the part of the name before `@` is
  wrong, or the pod runs without `epmd`.
- **"Authentication failed"**: the cookie is wrong, or the node name is not exactly the one the
  node printed.

**SSH Tunnel**

- **"Unexpected response from remote epmd"**: the SSH host could not reach `epmd` in the pod. See
  [Pick a bastion](#pick-a-bastion) for the checks.
- **"Node not found on remote epmd"**: the part of the name before `@` is wrong, or the pod runs
  without `epmd`.
- **"Handshake failed"**: the cookie is wrong, or the node name is not exactly the one the node
  printed.

**Both**

- With a wrong cookie, the pod logs `Connection attempt from node … rejected. Invalid challenge
  reply.`
- **`error: unable to listen on any of the requested ports`**: a local port is taken. Port 4369
  usually means a local `epmd`; run `epmd -kill`.
- **It worked yesterday**: the pod was replaced or the node restarted. Get the node name and
  distribution port again.
- **The session drops**: the port-forward ended. `kubectl port-forward` stops when the pod goes away
  and can be cut by an idle timeout in front of the cluster's API server.
