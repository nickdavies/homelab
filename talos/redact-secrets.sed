# Masks secret values in talosctl output (sed -E). apply.sh pipes through it.
#
# `talosctl apply --dry-run` prints a unified diff of the whole machine config,
# and the context lines show unchanged keys and tokens next to any edit.
#
# This is a denylist and fails open: a secret under a key not listed here still
# prints. The keys are the YAML names of the fields Talos's own Redact() masks
# (pkg/machinery/config/types, v1.14). The last two rules catch the bodies of
# multi-line values (PEM blocks, wrapped base64), which also hides public certs.

s#^([-+ ]?[[:space:]]*(- )?)(key|token|secret|clusterSecret|uniqueToken|apiToken|privateKey|presharedKey|password|auth|identityToken|passphrase|aescbcEncryptionSecret|secretboxEncryptionSecret):[[:space:]]+[^[:space:]].*$#\1\3: <redacted>#
s#^([-+ ]?[[:space:]]*)-----(BEGIN|END) .*$#\1<redacted>#
s#^([-+ ]?[[:space:]]*)[A-Za-z0-9+/=]{40,}$#\1<redacted>#
