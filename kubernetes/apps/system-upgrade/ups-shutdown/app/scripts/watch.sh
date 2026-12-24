#!/bin/sh
# Shuts the Talos nodes down cleanly when the UPS is about to run out.
#
# On battery, any of these starts the shutdown once it has held for CONFIRM
# polls in a row:
#   - MAX_ON_BATTERY seconds on battery
#   - the UPS estimates less than MIN_RUNTIME seconds left
#   - charge below MIN_CHARGE percent
#   - the UPS reports low battery, or the NAS is forcing a shutdown
#
# The NAS cuts the UPS's output at a fixed 20 minutes on battery (DSM, Hardware
# & Power, UPS), so that mains returning boots everything. MAX_ON_BATTERY has
# to leave time for the nodes to be off by then.
#
# Losing UPS data never starts a countdown, but doesn't stop one either: the
# relay goes away at low battery.
#
# To ignore MAX_ON_BATTERY for one outage (the other limits still apply):
#   kubectl exec -n system-upgrade deploy/ups-shutdown -- touch /run/ups/hold
# It clears when mains returns. The NAS doesn't know about it.
set -u

: "${NUT_HOST:?}" "${NODES_VIA:?}" "${NODE_SUBNET:?}" "${EXCLUDE_NODE:?}"
: "${MAX_ON_BATTERY:?}" "${MIN_RUNTIME:?}" "${MIN_CHARGE:?}"
DRY_RUN=${DRY_RUN:-true}
POLL=${POLL:-10}
CONFIRM=${CONFIRM:-3}
WORKER_WAIT=${WORKER_WAIT:-120}
HOLD=${HOLD:-/run/ups/hold}
MEMBER_REFRESH=3600

log() { echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) $*"; }

# Reading needs no login. Leaves the variables empty if there is no answer.
read_ups() {
  reply=$(printf 'GET VAR ups ups.status\nGET VAR ups battery.runtime\nGET VAR ups battery.charge\nLOGOUT\n' \
    | timeout 8 nc -w 5 "$NUT_HOST" 3493 2>/dev/null | tr -d '\r')
  status=$(echo "$reply" | sed -n 's/^VAR ups ups.status "\(.*\)"$/\1/p')
  runtime=$(echo "$reply" | sed -n 's/^VAR ups battery.runtime "\([0-9]*\).*"$/\1/p')
  charge=$(echo "$reply" | sed -n 's/^VAR ups battery.charge "\([0-9]*\).*"$/\1/p')
}

# Talos's own member list, so a new node is covered without a change here.
# Keeps the previous list if the lookup fails.
read_members() {
  raw=$(timeout 30 talosctl -n "$NODES_VIA" get members 2>&1)
  found=$(echo "$raw" | awk -v subnet="$NODE_SUBNET" -v vip="$NODES_VIA" -v skip="$EXCLUDE_NODE" '
    $3 == "Member" && $6 != skip {
      n = split($0, part, "\"")
      for (i = 2; i <= n; i += 2)
        if (index(part[i], subnet) == 1 && part[i] != vip) { print $7, part[i]; break }
    }')
  new_workers=$(echo "$found" | awk '$1 == "worker" { print $2 }' | sort -u | paste -sd, -)
  new_controlplanes=$(echo "$found" | awk '$1 == "controlplane" { print $2 }' | sort -u | paste -sd, -)
  [ -n "$new_workers" ] && [ -n "$new_controlplanes" ] || return 1
  workers=$new_workers
  controlplanes=$new_controlplanes
  members_at=$(date +%s)
}

# --force skips the drain, which has nowhere to move pods to and can take five
# minutes a node. Pods still get the kubelet's graceful shutdown.
shutdown_nodes() {
  if [ "$DRY_RUN" != false ]; then
    log "DRY RUN: would shut down $1"
    return
  fi
  log "shutting down $1"
  talosctl -n "$1" shutdown --force --wait=false || log "shutdown request failed for some of $1"
}

wait_down() {
  [ "$DRY_RUN" = false ] || return 0
  deadline=$(($(date +%s) + WORKER_WAIT))
  for ip in $(echo "$1" | tr , ' '); do
    while nc -z -w 2 "$ip" 50000 2>/dev/null; do
      if [ "$(date +%s)" -ge "$deadline" ]; then
        log "$ip still up after ${WORKER_WAIT}s, carrying on"
        return
      fi
      sleep 2
    done
    log "$ip is down"
  done
}

# Workers first: they run the Ceph OSDs and nearly all pods, and need the mons
# on the control-plane nodes to unmount cleanly. This pod is on one of those.
shutdown_cluster() {
  log "SHUTDOWN: $1"
  shutdown_nodes "$workers"
  wait_down "$workers"
  shutdown_nodes "$controlplanes"
}

reason() {
  case " $status " in
    *" LB "* | *" FSD "*) echo "UPS status is '$status'"; return ;;
  esac
  if [ -n "$runtime" ] && [ "$runtime" -lt "$MIN_RUNTIME" ]; then
    echo "${runtime}s of battery left"
  elif [ -n "$charge" ] && [ "$charge" -lt "$MIN_CHARGE" ]; then
    echo "battery at ${charge}%"
  elif [ "$elapsed" -ge "$MAX_ON_BATTERY" ] && [ ! -e "$HOLD" ]; then
    echo "on battery for ${elapsed}s"
  fi
}

workers=
controlplanes=
if ! read_members; then
  log "can't list Talos members: $raw"
  exit 1
fi
log "watching $NUT_HOST, dry run: $DRY_RUN, workers: $workers, control planes: $controlplanes"

since=
hits=0
fired=
last=
while true; do
  read_ups
  now=$(date +%s)
  [ -n "$status" ] || status="no data"

  case " $status " in
    *" OB "*) [ -n "$since" ] || { since=$now; log "on battery"; } ;;
    *" OL "*)
      if [ -n "$since" ]; then
        log "mains is back after $((now - since))s"
        rm -f "$HOLD"
      fi
      since= hits=0 fired=
      ;;
  esac
  [ "$status" = "$last" ] || log "status: $status, charge: ${charge:-?}%, runtime: ${runtime:-?}s"
  last=$status

  if [ -n "$since" ]; then
    elapsed=$((now - since))
    log "on battery ${elapsed}s, status: $status, charge: ${charge:-?}%, runtime: ${runtime:-?}s$([ -e "$HOLD" ] && echo ', hold set')"
    why=$(reason)
    if [ -n "$why" ]; then hits=$((hits + 1)); else hits=0; fi
    if [ "$hits" -ge "$CONFIRM" ] && [ -z "$fired" ]; then
      fired=1
      shutdown_cluster "$why"
    fi
  elif [ $((now - members_at)) -ge "$MEMBER_REFRESH" ]; then
    read_members || log "can't refresh Talos members, keeping the last list"
  fi
  sleep "$POLL"
done
