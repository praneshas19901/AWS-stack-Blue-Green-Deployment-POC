#!/bin/sh
# Maintenance page. The switch is at the ALB level: a rule of the production
# listener sends every request to the maintenance target group. While the mode
# is off, the rule matches only the name maintenance-preview.<domain>.
# Blue, green and the live color do not change.
#
# Actions:
#   toggle    flip the current mode (this is the default)
#   on        show the maintenance page
#   off       show the live website again
#   publish   start IMAGE_TAG of the page on the maintenance workload
#   status    show the mode of each region
#
# Environment: IMAGE_TAG (publish only), and the values in lib.sh.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

ACTION="${1:-toggle}"
PAGE_TEXT="scheduled maintenance"

find_rule() {
  RULE=$(elb describe-rules --listener-arn "$PROD_LISTENER" \
    --query "Rules[?Actions[0].TargetGroupArn=='$MAINT_TG'].RuleArn | [0]")
  need "$RULE" "maintenance rule"
}

current_mode() {
  field=$(elb describe-rules --rule-arns "$RULE" --query 'Rules[0].Conditions[0].Field')
  if [ "$field" = "path-pattern" ]; then echo on; else echo off; fi
}

set_mode() {
  if [ "$1" = "on" ]; then
    condition='[{"Field":"path-pattern","PathPatternConfig":{"Values":["/*"]}}]'
  else
    condition="[{\"Field\":\"host-header\",\"HostHeaderConfig\":{\"Values\":[\"$PREVIEW_HOST\"]}}]"
  fi
  elb modify-rule --rule-arn "$RULE" --conditions "$condition" >/dev/null
}

check_mode() {
  if [ "$1" = "on" ]; then
    wait_for "$PAGE_TEXT" "$DOMAIN_NAME" "$PROD_PORT" /
  else
    wait_for '"status":"ok"' "$DOMAIN_NAME" "$PROD_PORT" /health
  fi
}

case "$ACTION" in
  toggle | on | off | publish | status) ;;
  *) die "unknown action: $ACTION (use toggle, on, off, publish or status)" ;;
esac

if [ "$ACTION" = "publish" ]; then
  [ -n "${IMAGE_TAG:-}" ] || die "IMAGE_TAG is required"
  for key in $REGION_KEYS; do
    use_region "$key"
    roll_out maintenance "$NAME_PREFIX-maintenance" "$IMAGE_TAG"
  done
  log "the maintenance page $IMAGE_TAG is ready. The mode did not change."
  exit 0
fi

# One region with the page on counts as on, so a toggle after a partial error
# brings every region back to the website.
CURRENT=off
for key in $REGION_KEYS; do
  use_region "$key"
  find_rule
  mode=$(current_mode)
  log "$REGION: maintenance mode is $mode"
  [ "$mode" = "off" ] || CURRENT=on
done
[ "$ACTION" != "status" ] || exit 0

case "$ACTION" in
  toggle) if [ "$CURRENT" = "on" ]; then TARGET=off; else TARGET=on; fi ;;
  *) TARGET="$ACTION" ;;
esac

[ -n "$DOMAIN_NAME" ] || die "DOMAIN_NAME (or TF_VAR_domain_name) is required"
PREVIEW_HOST="maintenance-preview.$DOMAIN_NAME"
open_access

if [ "$TARGET" = "on" ]; then
  # Users must not get a 503, so test the page before the switch.
  for key in $REGION_KEYS; do
    use_region "$key"
    find_rule
    [ "$(current_mode)" = "off" ] || continue
    wait_for "$PAGE_TEXT" "$PREVIEW_HOST" "$PROD_PORT" / \
      || die "the maintenance page does not answer in $REGION. Run the maintenance-publish pipeline first. Nothing was changed."
  done
fi

changed=""
for key in $REGION_KEYS; do
  use_region "$key"
  find_rule
  [ "$(current_mode)" != "$TARGET" ] || continue
  log "$REGION: maintenance mode $TARGET"
  changed="$changed $key"
  set_mode "$TARGET"
  if ! check_mode "$TARGET"; then
    if [ "$TARGET" = "on" ]; then back=off; else back=on; fi
    for undo in $changed; do
      use_region "$undo"
      find_rule
      set_mode "$back"
    done
    die "the check failed. Maintenance mode is $back again."
  fi
done

log "maintenance mode is $TARGET"
