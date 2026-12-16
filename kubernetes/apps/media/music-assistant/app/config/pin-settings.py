"""
Pin the settings that depend on this pod's network into Music Assistant's settings.json.

Music Assistant keeps all of its configuration in /data/settings.json and only offers the
UI to change it. These few values follow from the manifests (the macvlan address and the
route's hostname), so they are set from the environment on every start: a UI change to
them is reverted at the next restart. Everything else in the file is left as it is.
Works on an empty volume too: Music Assistant fills in the rest on first start.
"""

import json
import os

PATH = "/data/settings.json"

pinned = {
    # The address players fetch audio from. Auto-detection picks the pod network's
    # address, which no speaker can reach.
    "streams": {"publish_ip": os.environ["PUBLISH_IP"]},
    # Announce and browse mDNS on every interface. The default joins the multicast group
    # on the default route only: the pod network, where nothing listens.
    "discovery": {"zeroconf_interfaces": "all"},
    # The URL the apps and Home Assistant are given for the server, and the base of the
    # artwork URLs they are handed.
    "webserver": {"base_url": os.environ["BASE_URL"]},
}

settings = {}
if os.path.exists(PATH):
    with open(PATH) as f:
        settings = json.load(f)
core = settings.setdefault("core", {})
for domain, values in pinned.items():
    core.setdefault(domain, {"domain": domain}).setdefault("values", {}).update(values)
# Remote Access relays the API through Music Assistant's cloud signaling server, around the
# internal gateway and Tailscale. Kept off. It is stored outside "values".
core.setdefault("remote_access", {})["enabled"] = False
# The MCP server plugin is builtin and on by default. It serves /mcp on the same port as
# the UI and API, so no network policy can block it on its own: kept off until wanted.
# On an empty volume the full entry is written, as Music Assistant would create it.
mcp = settings.setdefault("providers", {}).setdefault("mcp_server", {})
for key, value in {
    "type": "plugin",
    "domain": "mcp_server",
    "instance_id": "mcp_server",
    "name": "Model Context Protocol Server (MCP)",
    "values": {},
}.items():
    mcp.setdefault(key, value)
mcp["enabled"] = False
with open(PATH + ".tmp", "w") as f:
    json.dump(settings, f, indent=2)
os.replace(PATH + ".tmp", PATH)
