#!/bin/sh
# Aurora global database: move the writer to the other region.
#
# The target is always the cluster that is not the writer now, so the same
# command also moves the writer back later. The global writer endpoint follows
# by itself. No DNS change, Terraform run or ECS restart is needed.
#
# Actions:
#   status      show the clusters and the writer
#   switchover  planned move, no data loss. Both regions must be healthy
#   promote     after a region failure. Writes that did not reach the other
#               region yet are lost
#
# Environment: NAME_PREFIX, PRIMARY_REGION, SECONDARY_REGION
set -eu

NAME_PREFIX="${NAME_PREFIX:-webapp-prod}"
PRIMARY_REGION="${PRIMARY_REGION:-eu-west-1}"
SECONDARY_REGION="${SECONDARY_REGION:-us-west-2}"
WAIT_SECONDS="${WAIT_SECONDS:-1800}"
SLEEP_SECONDS="${SLEEP_SECONDS:-15}"
GLOBAL="$NAME_PREFIX-global"
ACTION="${1:-status}"
export AWS_PAGER=""

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

describe() {
  # Either region can answer. During an outage only one of them does.
  for region in "$SECONDARY_REGION" "$PRIMARY_REGION"; do
    if aws rds describe-global-clusters --region "$region" \
      --global-cluster-identifier "$GLOBAL" --output json \
      --cli-connect-timeout 10 --cli-read-timeout 20; then
      return 0
    fi
  done
  return 1
}

region_of() { echo "$1" | cut -d: -f4; }

case "$ACTION" in
  status | switchover | promote) ;;
  *) die "unknown action: $ACTION (use status, switchover or promote)" ;;
esac

STATE=$(describe) || die "cannot read the global database $GLOBAL"
WRITER=$(echo "$STATE" | jq -r '[.GlobalClusters[0].GlobalClusterMembers[]? | select(.IsWriter) | .DBClusterArn][0] // empty')
TARGET=$(echo "$STATE" | jq -r '[.GlobalClusters[0].GlobalClusterMembers[]? | select(.IsWriter | not) | .DBClusterArn][0] // empty')

if [ "$ACTION" = "status" ]; then
  echo "$STATE" | jq -r '.GlobalClusters[0]
    | "status:   \(.Status)", "endpoint: \(.Endpoint // "-")", "failover: \(.FailoverState.Status // "none")",
      (.GlobalClusterMembers[]? | "\(if .IsWriter then "writer:  " else "reader:  " end) \(.DBClusterArn)")'
  exit 0
fi

[ -n "$WRITER" ] || die "$GLOBAL has no writer"
[ -n "$TARGET" ] || die "$GLOBAL has no second cluster to move the writer to"

log "$ACTION: $WRITER -> $TARGET"
if [ "$ACTION" = "promote" ]; then
  # The call goes to the surviving region. Without --allow-data-loss AWS would
  # try a switchover, and that needs the failed region.
  aws rds failover-global-cluster --region "$(region_of "$TARGET")" \
    --global-cluster-identifier "$GLOBAL" \
    --target-db-cluster-identifier "$TARGET" \
    --allow-data-loss >/dev/null
else
  aws rds switchover-global-cluster --region "$(region_of "$WRITER")" \
    --global-cluster-identifier "$GLOBAL" \
    --target-db-cluster-identifier "$TARGET" >/dev/null
fi

waited=0
while [ "$waited" -le "$WAIT_SECONDS" ]; do
  if STATE=$(describe); then
    now=$(echo "$STATE" | jq -r '[.GlobalClusters[0].GlobalClusterMembers[]? | select(.IsWriter) | .DBClusterArn][0] // empty')
    phase=$(echo "$STATE" | jq -r '.GlobalClusters[0].FailoverState.Status // "none"')
    log "writer: ${now:-none}, operation: $phase"
    # After a promote, AWS adds the failed region again when it is back. That
    # can take hours, so the new writer is enough.
    if [ "$now" = "$TARGET" ] && { [ "$phase" = "none" ] || [ "$ACTION" = "promote" ]; }; then
      log "done. The writer is in $(region_of "$TARGET")."
      exit 0
    fi
  fi
  sleep "$SLEEP_SECONDS"
  waited=$((waited + SLEEP_SECONDS))
done
die "the writer did not move in $WAIT_SECONDS seconds. Run the status action and look at the RDS events."
