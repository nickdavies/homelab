#!/usr/bin/env python3
"""Render Z2M's configuration.yaml: the base config plus a passlist of every
device in the generated devices.yaml.

Z2M only reads `devices` and `groups` from separate files, so the passlist has
to be inlined. With a non-empty passlist Z2M rejects any other joining device
before interviewing it (so it never reaches Home Assistant, but its IEEE
address is logged) and removes unlisted devices from the network at startup.
"""
import argparse
import re

import yaml

IEEE = re.compile(r"^0x[0-9a-f]{16}$")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    _ = parser.add_argument("--base", required=True)
    _ = parser.add_argument("--devices", required=True)
    _ = parser.add_argument("--output", required=True)
    args = parser.parse_args()

    with open(args.base) as f:
        config = yaml.safe_load(f)
    with open(args.devices) as f:
        devices = yaml.safe_load(f) or {}

    # Z2M compares passlist entries to lowercase IEEE addresses verbatim; any
    # other spelling would get the device kicked.
    bad = [ieee for ieee in devices if not IEEE.match(str(ieee))]
    if bad:
        raise SystemExit(f"devices.yaml keys are not lowercase IEEE addresses: {bad}")
    if "passlist" in config:
        raise SystemExit("base config must not set passlist; it is derived from devices.yaml")

    config["passlist"] = sorted(devices)
    with open(args.output, "w") as f:
        yaml.safe_dump(config, f, sort_keys=False)
    print(f"Wrote {args.output} with {len(devices)} passlisted devices")


if __name__ == "__main__":
    main()
