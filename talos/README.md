## Credentials

Nothing here stages secrets into the checkout. `talosctl` credentials come from
[`talos-session`](talos-session/), which mints short-lived role-scoped
certificates from the admin talosconfig in 1Password:

```
talos-session use reader          # ambient, 30 days
talos-session exec admin -- ...   # one command, 2 hours, nothing left on disk
```

The same admin talosconfig yields a 4-hour cluster-admin kubeconfig, the
break-glass for when OIDC (Authelia, kubelogin) is down:

```
talos-session exec --kube -- kubectl get nodes   # one command, nothing on disk
talos-session kubeconfig                         # ambient, at $XDG_RUNTIME_DIR/talos-session/kubeconfig
```

A control-plane node's machined signs it from the Kubernetes CA as
`O=system:masters`. Kubernetes authentication and RBAC are not involved, so all
it needs is the Talos API on one control plane and a working kube-apiserver.
The lifetime is set on the nodes by
[`patches-control-plane/admin-kubeconfig.yaml`](patches-control-plane/admin-kubeconfig.yaml),
because the Talos RPC takes no TTL. talos-session refuses any kubeconfig
longer-lived than that, so a node missing the patch fails loudly instead of
handing out a year-long certificate.

The kubeconfig points at the VIP, which needs etcd. If the VIP is down, sign
from a node and talk to it directly. The apiserver certificate covers each
node's own IP:

```
talos-session -e 192.168.254.11 exec --kube -- kubectl --server https://192.168.254.11:6443 get nodes
```

`config-gen.sh` and `bootstrap.sh` use the same mechanism. Each re-runs
itself under `talos-session exec --secret ...`, which holds what they need in
memory and hands it over as `/dev/fd/<n>`, so both work standalone:

```
./config-gen.sh k8s-node-1          # unlocks 1Password itself
```

and both compose under a wrapper when you want one unlock to cover a batch:

```
talos-session exec --secret TALOS_SECRETS=op://Homelab/talos/secrets.yaml -- ./maintenance.sh
```

Nothing here stages a secret on any filesystem, so there is no cleanup to get
wrong and no `sudo` anywhere.

## Booting / Init

First boot the machine into maintenance mode (for details see the
[`image_build` README](image_build/README.md)), then generate a config:

```
./config-gen.sh k8s-node-1
```

Each node's `.env` names its Image Factory schematic in `SCHEMATIC` (a file
under `image_build/`). `config-gen.sh` reads the schematic ID from the `.id`
file beside it and sets the install image to
`factory.talos.dev/metal-installer/<id>`. `image_build/remote-image-gen.sh`
writes that `.id` file, so rerun it and commit the result whenever a schematic
changes. On UEFI the
kernel args are baked into the installed UKI, so installing from the vanilla
installer would drop `net.ifnames=0` and the extensions, even though the node
PXE-booted the schematic.

Several nodes can be rendered in one invocation, sharing a single 1Password
unlock:

```
./config-gen.sh k8s-node-1 k8s-node-2 k8s-node-3
```

Output goes to `$XDG_RUNTIME_DIR/talos-render/nodes/<node>/<type>.yaml`, where
`<type>` is `controlplane` or `worker` depending on `NODE_TYPE` in the node's
`.env`. It is written there rather than into the checkout because a rendered
control-plane config embeds the cluster CA private keys.

For a node already in the cluster, review the diff, then apply:

```
./apply.sh k8s-node-1           # dry run: prints the config diff, secrets masked
./apply.sh k8s-node-1 --apply
```

`apply.sh` takes only the node name and derives both the rendered file and the
node's IP from it, so a node can't be sent another node's config. Don't call
`talosctl apply` by hand for cluster nodes.

The dry-run diff covers the whole config, so its context lines carry keys and
tokens next to any edit. `apply.sh` pipes talosctl's output through
`redact-secrets.sed`, which masks known secret keys and PEM/base64 bodies. It's
a denylist: a secret under a key it doesn't list still prints.

Each run mints its own admin credential, so one 1Password unlock per run. For
a batch of nodes, mint one ambient admin credential (2h) and reuse it:

```
talos-session use admin
TALOS_APPLY_AMBIENT=1 ./apply.sh k8s-node-1
TALOS_APPLY_AMBIENT=1 ./apply.sh k8s-node-1 --apply
```

For a node in maintenance mode, which has no credential to authenticate
against yet:

```
talosctl apply -f <rendered> -n <NODE-IP> --insecure
```

## Bootstrapping Flux

Once the first control plane is bootstrapped and the API answers:

```
./bootstrap.sh
```

It injects the bootstrap-only secrets (the Flux deploy key and the 1Password
Connect credentials), then installs CoreDNS, flux-operator, the FluxInstance
and the root sync (`kubernetes/flux/sync.yaml`) from this checkout, waiting
for each. Flux takes it from there and manages all four afterwards. Run it from a
checkout of main; it is safe to re-run.

`bootstrap-rehearsal.sh` runs the same script against a throwaway kind cluster
with dummy 1Password credentials, which stop it short of `cluster-apps`, and
checks the CRD layer, External Secrets and a dry-run of what `cluster-apps`
applies. Run it after merging a change to the bootstrap path, before relying
on it.
