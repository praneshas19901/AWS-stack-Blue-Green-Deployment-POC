#!/bin/sh
# Blue-green deploy driver. Terraform owns both target groups, both listeners
# and both color services. This script only changes the image tag of the
# standby color, then flips the production listener to it.
#
# Actions:
#   deploy    deploy IMAGE_TAG to the standby color and test it
#   switch    move production traffic to the standby color
#   rollback  move production traffic back to the other color
#
# Required environment (set by GitLab CI):
#   TF_STATE_BUCKET, TF_STATE_REGION, TF_STATE_LOCK_TABLE
#   IMAGE_TAG (deploy only)
set -eu

TF_DIR="${TF_DIR:-iac}"
IMAGE_TAG="${IMAGE_TAG:-}"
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

apply_color() {
  # apply_color LIVE_COLOR BLUE_TAG GREEN_TAG
  # The maintenance page values are passed through, so a deploy never turns
  # maintenance mode off or resets the maintenance image.
  log "terraform apply live_color=$1 blue=$2 green=$3 maintenance_mode=$MAINTENANCE_MODE"
  tf apply -auto-approve -input=false \
    -var "live_color=$1" \
    -var "image_tag_blue=$2" \
    -var "image_tag_green=$3" \
    -var "maintenance_mode=$MAINTENANCE_MODE" \
    -var "maintenance_image_tag=$MAINTENANCE_IMAGE_TAG" \
    -var "db_writer_endpoint_override=$DB_WRITER_ENDPOINT"
}

wait_services() {
  color="$1"
  for key in primary secondary; do
    region=$(out_json regions | jq -r ".$key")
    cluster=$(out_json ecs_clusters | jq -r ".$key")
    service=$(out_json ecs_services | jq -r ".$key.$color")
    log "wait for stable: $region $cluster/$service"
    aws ecs wait services-stable \
      --region "$region" --cluster "$cluster" --services "$service"
  done
}

smoke_test() {
  color="$1"
  for key in primary secondary; do
    url=$(out_json test_listener_urls | jq -r ".$key")$HEALTH_PATH
    log "smoke test $key: $url"
    sh "$SCRIPT_DIR/smoke-test.sh" "$url" "$color"
  done
}

ACTION="${1:-deploy}"

tf_init

LIVE=$(out live_color)
if [ "$LIVE" = "blue" ]; then STANDBY=green; else STANDBY=blue; fi
BLUE_TAG=$(out_json image_tags | jq -r .blue)
GREEN_TAG=$(out_json image_tags | jq -r .green)
MAINTENANCE_MODE=$(out maintenance_mode)
MAINTENANCE_IMAGE_TAG=$(out maintenance_image_tag)
# A failover may have moved db.<domain>. Keep the current target.
DB_WRITER_ENDPOINT=$(out db_writer_endpoint)

log "state: live=$LIVE standby=$STANDBY blue_image=$BLUE_TAG green_image=$GREEN_TAG"

case "$ACTION" in
  deploy)
    [ -n "$IMAGE_TAG" ] || { echo "IMAGE_TAG is required" >&2; exit 1; }
    if [ "$STANDBY" = "green" ]; then GREEN_TAG=$IMAGE_TAG; else BLUE_TAG=$IMAGE_TAG; fi
    log "deploy $IMAGE_TAG to standby color $STANDBY"
    apply_color "$LIVE" "$BLUE_TAG" "$GREEN_TAG"
    wait_services "$STANDBY"
    smoke_test "$STANDBY"
    log "standby $STANDBY is healthy. Run the switch job to send it production traffic."
    ;;

  switch|rollback)
    log "move the production listener from $LIVE to $STANDBY"
    apply_color "$STANDBY" "$BLUE_TAG" "$GREEN_TAG"
    wait_services "$STANDBY"
    smoke_test "$STANDBY"
    log "production traffic now goes to $STANDBY"
    ;;

  *)
    echo "unknown action: $ACTION (use deploy, switch or rollback)" >&2
    exit 1
    ;;
esac
