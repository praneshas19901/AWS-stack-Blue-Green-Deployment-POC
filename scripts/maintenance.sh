#!/bin/sh
# Maintenance mode switch. The switch is at the ALB level: the production
# listener of each region forwards either to the live color target group or to
# the maintenance target group that serves the static page.
#
# Actions:
#   toggle  flip the current mode (this is the default)
#   on      show the maintenance page
#   off     show the live website again
#
# Required environment (set by GitLab CI):
#   TF_STATE_BUCKET, TF_STATE_REGION, TF_STATE_LOCK_TABLE
#   MAINTENANCE_IMAGE_TAG (optional, new image of the page)
set -eu

TF_DIR="${TF_DIR:-iac}"
MAINTENANCE_IMAGE_TAG="${MAINTENANCE_IMAGE_TAG:-}"
HEALTH_PATH="${HEALTH_PATH:-/health}"
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*"; }

tf() { terraform -chdir="$TF_DIR" "$@"; }

tf_init() {
  log "terraform init"
  tf init -input=false -reconfigure \
    -backend-config="bucket=${TF_STATE_BUCKET}" \
    -backend-config="key=${TF_STATE_KEY:-bluegreen/terraform.tfstate}" \
    -backend-config="region=${TF_STATE_REGION}" \
    -backend-config="dynamodb_table=${TF_STATE_LOCK_TABLE}"
}

out() { tf output -raw "$1"; }
out_json() { tf output -json "$1"; }

wait_services() {
  for key in primary secondary; do
    region=$(out_json regions | jq -r ".$key")
    cluster=$(out_json ecs_clusters | jq -r ".$key")
    service=$(out_json maintenance_services | jq -r ".$key")
    log "wait for stable: $region $cluster/$service"
    aws ecs wait services-stable \
      --region "$region" --cluster "$cluster" --services "$service"
  done
}

check_prod_listener() {
  # check_prod_listener on|off
  marker="scheduled maintenance"
  if [ "$1" = "off" ]; then marker="Node.js on AWS ECS"; fi

  for key in primary secondary; do
    url=$(out_json prod_listener_urls | jq -r ".$key")/
    log "check $key: $url"
    i=1
    ok=0
    while [ "$i" -le 30 ]; do
      body=$(curl -fsS --max-time 10 "$url" 2>/dev/null || true)
      if echo "$body" | grep -qi "$marker"; then
        ok=1
        break
      fi
      i=$((i + 1))
      sleep 10
    done
    if [ "$ok" -ne 1 ]; then
      log "FAILED: $url does not show '$marker'"
      return 1
    fi
    log "OK: $key shows '$marker'"
  done
}

ACTION="${1:-toggle}"

tf_init

LIVE=$(out live_color)
BLUE_TAG=$(out_json image_tags | jq -r .blue)
GREEN_TAG=$(out_json image_tags | jq -r .green)
CURRENT=$(out maintenance_mode)
DB_WRITER_ENDPOINT=$(out db_writer_endpoint)
if [ -z "$MAINTENANCE_IMAGE_TAG" ]; then
  MAINTENANCE_IMAGE_TAG=$(out maintenance_image_tag)
fi

case "$ACTION" in
  toggle)
    if [ "$CURRENT" = "true" ]; then TARGET=false; else TARGET=true; fi
    ;;
  on) TARGET=true ;;
  off) TARGET=false ;;
  *)
    echo "unknown action: $ACTION (use toggle, on or off)" >&2
    exit 1
    ;;
esac

log "state: maintenance_mode=$CURRENT -> $TARGET, live_color=$LIVE, page=$MAINTENANCE_IMAGE_TAG"

log "terraform apply maintenance_mode=$TARGET"
tf apply -auto-approve -input=false \
  -var "maintenance_mode=$TARGET" \
  -var "maintenance_image_tag=$MAINTENANCE_IMAGE_TAG" \
  -var "live_color=$LIVE" \
  -var "image_tag_blue=$BLUE_TAG" \
  -var "image_tag_green=$GREEN_TAG" \
  -var "db_writer_endpoint_override=$DB_WRITER_ENDPOINT"

wait_services

if [ "$TARGET" = "true" ]; then
  check_prod_listener on
  log "maintenance mode is ON. Run this pipeline again to go back to the live website."
else
  check_prod_listener off
  log "maintenance mode is OFF. The production listener serves the live color."
fi
