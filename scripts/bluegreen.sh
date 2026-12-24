#!/bin/sh
# Blue-green release. Each region has two workloads (blue and green) on ECS or
# EKS. The default action of the production listener decides which is live.
#
# Actions:
#   deploy    start IMAGE_TAG on the standby color and test it (port 8443)
#   switch    send production traffic to IMAGE_TAG. It must be on the standby
#   rollback  go back to the release that was live before the last switch
#   status    show the state of each region
#   detach    EKS only: take all pods out of the ALBs. This stops the website.
#             iac:apply runs it before a change from EKS to ECS
#
# Every action can run again after an error. A region that already has the
# wanted state is not changed.
#
# Environment: IMAGE_TAG (deploy and switch), and the values in lib.sh.
set -eu

SCRIPT_DIR=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
# shellcheck source=scripts/lib.sh
. "$SCRIPT_DIR/lib.sh"

IMAGE_TAG="${IMAGE_TAG:-}"
ACTION="${1:-status}"

target_group_of() { if [ "$1" = "blue" ]; then echo "$BLUE_TG"; else echo "$GREEN_TG"; fi; }

live_color() {
  arn=$(elb describe-listeners --listener-arns "$PROD_LISTENER" \
    --query 'Listeners[0].DefaultActions[0].TargetGroupArn')
  case "$arn" in
    "$BLUE_TG") echo blue ;;
    "$GREEN_TG") echo green ;;
    *) die "the production listener in $REGION has an unknown target: $arn" ;;
  esac
}

set_live() {
  # set_live COLOR: production listener to COLOR, test listener to the other
  elb modify-listener --listener-arn "$PROD_LISTENER" \
    --default-actions "Type=forward,TargetGroupArn=$(target_group_of "$1")" >/dev/null
  elb modify-listener --listener-arn "$TEST_LISTENER" \
    --default-actions "Type=forward,TargetGroupArn=$(target_group_of "$(other_color "$1")")" >/dev/null
}

previous_tag() {
  aws ssm get-parameters --region "$REGION" --names "/$STACK/previous-release" \
    --query 'Parameters[0].Value' --output text
}

save_previous_tag() {
  aws ssm put-parameter --region "$REGION" --name "/$STACK/previous-release" \
    --type String --overwrite --value "$1" >/dev/null
}

check_color() {
  # check_color COLOR TAG PORT
  wait_for "\"color\":\"$1\",\"version\":\"$2\"" "$DOMAIN_NAME" "$3" /health
}

maintenance_is_on() {
  conditions=$(elb describe-rules --listener-arn "$PROD_LISTENER" \
    --query "Rules[?Actions[0].TargetGroupArn=='$MAINT_TG'].Conditions[].Field")
  case "$conditions" in *path-pattern*) return 0 ;; *) return 1 ;; esac
}

deploy_standby() {
  # deploy_standby TAG: on the standby color of the current region
  live=$(live_color)
  standby=$(other_color "$live")
  # Repairs the test listener if an earlier job stopped between two changes.
  set_live "$live"
  roll_out "$standby" "$NAME_PREFIX" "$1"
  check_color "$standby" "$1" "$TEST_PORT" || die "the smoke test of $1 failed in $REGION"
}

match_capacity() {
  # The live color may have scaled out. Give the standby the same task count
  # before it gets the traffic.
  want=$(replicas "$1")
  have=$(replicas "$2")
  if [ "$have" -lt "$want" ]; then
    log "scale $STACK/$2 from $have to $want"
    scale "$2" "$want"
  fi
}

move_traffic() {
  # move_traffic TAG SAVE: the standby of every region must run TAG already.
  # SAVE=yes records the old release as the target of a rollback.
  tag="$1"
  save="$2"

  # Test every region before traffic moves in any region.
  todo=""
  for key in $REGION_KEYS; do
    use_region "$key"
    live=$(live_color)
    standby=$(other_color "$live")
    if [ "$(running_tag "$live")" = "$tag" ]; then
      log "$REGION: $tag is already live on $live"
      continue
    fi
    found=$(running_tag "$standby")
    [ "$found" = "$tag" ] \
      || die "$REGION: the standby color $standby runs $found, not $tag. A newer pipeline replaced it. Use the job of that pipeline, or deploy $tag again."
    set_live "$live"
    check_color "$standby" "$tag" "$TEST_PORT" || die "$REGION: the standby is not healthy. No traffic was moved."
    match_capacity "$live" "$standby"
    todo="$todo $key"
  done

  moved=""
  for key in $todo; do
    use_region "$key"
    live=$(live_color)
    standby=$(other_color "$live")
    if [ "$save" = "yes" ]; then
      save_previous_tag "$(running_tag "$live")"
    fi
    log "$REGION: production traffic from $live to $standby ($tag)"
    moved="$moved $key"
    set_live "$standby"
    if maintenance_is_on; then
      log "$REGION: maintenance mode is on. Users see $tag when it goes off."
    elif ! check_color "$standby" "$tag" "$PROD_PORT"; then
      for undo in $moved; do
        use_region "$undo"
        set_live "$(other_color "$(live_color)")"
        log "$REGION: traffic is back on $(live_color)"
      done
      die "the check of the production listener failed. All regions are back on the old release."
    fi
  done
  log "live release: $tag"
}

case "$ACTION" in
  deploy | switch)
    [ -n "$IMAGE_TAG" ] || die "IMAGE_TAG is required"
    ;;
  rollback | status) ;;
  detach)
    for key in $REGION_KEYS; do
      use_region "$key"
      detach
      log "$REGION: the pods are out of the target groups"
    done
    exit 0
    ;;
  *) die "unknown action: $ACTION (use deploy, switch, rollback, status or detach)" ;;
esac

if [ "$ACTION" = "status" ]; then
  for key in $REGION_KEYS; do
    use_region "$key"
    live=$(live_color)
    if maintenance_is_on; then mode=on; else mode=off; fi
    echo "$REGION platform=$PLATFORM live=$live blue=$(running_tag blue) green=$(running_tag green) previous=$(previous_tag) maintenance=$mode"
  done
  exit 0
fi

[ -n "$DOMAIN_NAME" ] || die "DOMAIN_NAME (or TF_VAR_domain_name) is required"
open_access

case "$ACTION" in
  deploy)
    for key in $REGION_KEYS; do
      use_region "$key"
      if [ "$(running_tag "$(live_color)")" = "$IMAGE_TAG" ]; then
        log "$REGION: $IMAGE_TAG is already live"
      else
        deploy_standby "$IMAGE_TAG"
      fi
    done
    log "$IMAGE_TAG is healthy on the standby color. Run the switch job to make it live."
    ;;

  switch)
    move_traffic "$IMAGE_TAG" yes
    ;;

  rollback)
    # All regions must agree on the release to go back to.
    target=""
    for key in $REGION_KEYS; do
      use_region "$key"
      previous=$(previous_tag)
      case "$previous" in
        "" | None | bootstrap) die "$REGION has no earlier release" ;;
      esac
      [ -z "$target" ] || [ "$target" = "$previous" ] \
        || die "the regions have different earlier releases ($target and $previous). Deploy and switch the wanted IMAGE_TAG instead."
      target="$previous"
    done
    # A newer deployment may have replaced the old image on the standby color.
    for key in $REGION_KEYS; do
      use_region "$key"
      live=$(live_color)
      if [ "$(running_tag "$live")" != "$target" ] \
        && [ "$(running_tag "$(other_color "$live")")" != "$target" ]; then
        log "$REGION: put $target back on the standby color first"
        deploy_standby "$target"
      fi
    done
    move_traffic "$target" no
    ;;
esac
