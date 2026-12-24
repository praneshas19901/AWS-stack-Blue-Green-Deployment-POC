#!/bin/sh
# Shared functions of bluegreen.sh and maintenance.sh. Source this file.
#
# The scripts find everything by name (NAME_PREFIX) and change the listeners
# and the containers directly. They do not run Terraform, so a release or a
# maintenance switch never applies an infrastructure change, and it works when
# the Terraform state is not available.
#
# Environment:
#   NAME_PREFIX       "${project}-${environment}" of Terraform (webapp-prod)
#   DOMAIN_NAME       public domain. Default: TF_VAR_domain_name
#   PRIMARY_REGION, SECONDARY_REGION
#   REGION_KEYS       regions to work on. Default: "primary secondary".
#                     Set "secondary" while region 1 is down.
#   The compute platform (ECS or EKS) comes from the SSM
#   parameter /<name>-<region key>/compute, which Terraform writes.
#   RUNNER_CIDR       address of this machine. Default: its public address
#   ATTEMPTS, SLEEP_SECONDS   retries of the HTTP checks

NAME_PREFIX="${NAME_PREFIX:-webapp-prod}"
DOMAIN_NAME="${DOMAIN_NAME:-${TF_VAR_domain_name:-}}"
PRIMARY_REGION="${PRIMARY_REGION:-eu-west-1}"
SECONDARY_REGION="${SECONDARY_REGION:-us-west-2}"
REGION_KEYS="${REGION_KEYS:-primary secondary}"
PROD_PORT="${PROD_PORT:-443}"
TEST_PORT="${TEST_PORT:-8443}"
ATTEMPTS="${ATTEMPTS:-30}"
SLEEP_SECONDS="${SLEEP_SECONDS:-10}"
export AWS_PAGER=""

WORK_DIR=$(mktemp -d)
OPENED=""
cleanup() {
  close_access
  rm -rf "$WORK_DIR"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

log() { printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >&2; }
die() { log "ERROR: $*"; exit 1; }

other_color() { if [ "$1" = "blue" ]; then echo green; else echo blue; fi; }

# The AWS CLI prints "None" for a missing value.
need() {
  # need VALUE DESCRIPTION
  if [ -z "$1" ] || [ "$1" = "None" ]; then
    die "$2 not found in $REGION. Did iac:apply run, and is NAME_PREFIX=$NAME_PREFIX right?"
  fi
}

elb() { aws elbv2 "$@" --region "$REGION" --output text; }

target_group() {
  elb describe-target-groups --names "$STACK-$1" --query 'TargetGroups[0].TargetGroupArn'
}

listener() {
  elb describe-listeners --load-balancer-arn "$ALB_ARN" \
    --query "Listeners[?Port==\`$1\`].ListenerArn | [0]"
}

# Sets the variables of one region: use_region primary|secondary
use_region() {
  case "$1" in
    primary) REGION="$PRIMARY_REGION" ;;
    secondary) REGION="$SECONDARY_REGION" ;;
    *) die "unknown region key: $1 (use primary or secondary)" ;;
  esac
  STACK="$NAME_PREFIX-$1"

  ALB_ARN=$(elb describe-load-balancers --names "$STACK-alb" --query 'LoadBalancers[0].LoadBalancerArn')
  need "$ALB_ARN" "load balancer $STACK-alb"
  ALB_DNS=$(elb describe-load-balancers --names "$STACK-alb" --query 'LoadBalancers[0].DNSName')
  PROD_LISTENER=$(listener "$PROD_PORT")
  need "$PROD_LISTENER" "production listener"
  TEST_LISTENER=$(listener "$TEST_PORT")
  need "$TEST_LISTENER" "test listener"
  # shellcheck disable=SC2034  # used by the scripts that source this file
  {
    BLUE_TG=$(target_group blue)
    GREEN_TG=$(target_group green)
    MAINT_TG=$(target_group maint)
  }

  COMPUTE=$(aws ssm get-parameters --region "$REGION" --names "/$STACK/compute" \
    --query 'Parameters[0].Value' --output text)
  need "$COMPUTE" "parameter /$STACK/compute"
  PLATFORM=$(printf '%s' "$COMPUTE" | jq -r .platform)
  # Both regions always have the same platform. A difference means that an
  # apply stopped in the middle.
  [ "${FIRST_PLATFORM:=$PLATFORM}" = "$PLATFORM" ] \
    || die "the regions have different platforms ($FIRST_PLATFORM and $PLATFORM). An iac:apply did not finish. Run PIPELINE=iac again."
  case "$PLATFORM" in
    ecs) ;;
    eks) eks_connect ;;
    *) die "unknown compute platform '$PLATFORM' in $REGION" ;;
  esac
}

# --- network access of this machine to the ALB ------------------------------

open_access() {
  # The ALB accepts CloudFront only. Add this machine until the script ends.
  if [ -z "${RUNNER_CIDR:-}" ]; then
    ip=$(curl -fsS --max-time 10 https://checkip.amazonaws.com) || die "cannot read the public address of this machine. Set RUNNER_CIDR."
    RUNNER_CIDR="$ip/32"
  fi

  for key in $REGION_KEYS; do
    use_region "$key"
    group=$(aws ec2 describe-security-groups --region "$REGION" --output text \
      --filters "Name=group-name,Values=$STACK-alb-ci" --query 'SecurityGroups[0].GroupId')
    need "$group" "security group $STACK-alb-ci"
    for port in "$PROD_PORT" "$TEST_PORT"; do
      # An error here usually means that another job added the same rule.
      # That job also removes it.
      if aws ec2 authorize-security-group-ingress --region "$REGION" --group-id "$group" \
        --protocol tcp --port "$port" --cidr "$RUNNER_CIDR" >/dev/null; then
        OPENED="$OPENED $REGION,$group,$port"
      fi
    done
  done
}

close_access() {
  for entry in $OPENED; do
    region=${entry%%,*}
    rest=${entry#*,}
    aws ec2 revoke-security-group-ingress --region "$region" --group-id "${rest%%,*}" \
      --protocol tcp --port "${rest#*,}" --cidr "$RUNNER_CIDR" >/dev/null \
      || log "WARNING: could not remove $RUNNER_CIDR from ${rest%%,*} in $region"
  done
  OPENED=""
}

# --- HTTP checks --------------------------------------------------------------

fetch() {
  # fetch HOST PORT PATH: request to the ALB of the current region.
  # The certificate is for the site domain, so curl connects to the ALB but
  # uses the site name for TLS and for the Host header.
  curl -fsS --max-time 10 --connect-to "$1:$2:$ALB_DNS:$2" "https://$1:$2$3"
}

wait_for() {
  # wait_for TEXT HOST PORT PATH: until the answer contains TEXT
  i=1
  while [ "$i" -le "$ATTEMPTS" ]; do
    if body=$(fetch "$2" "$3" "$4" 2>&1) && printf '%s' "$body" | grep -qiF -- "$1"; then
      log "OK $REGION port $3: found '$1'"
      return 0
    fi
    log "attempt $i, $REGION port $3: $(printf '%s' "$body" | tr '\n' ' ' | cut -c1-160)"
    i=$((i + 1))
    [ "$i" -gt "$ATTEMPTS" ] || sleep "$SLEEP_SECONDS"
  done
  log "FAILED $REGION port $3: no '$1' after $ATTEMPTS attempts"
  return 1
}

# --- workloads (blue, green, maintenance) on ECS or EKS -----------------------

# shellcheck source=scripts/platform-ecs.sh
. "$SCRIPT_DIR/platform-ecs.sh"
# shellcheck source=scripts/platform-eks.sh
. "$SCRIPT_DIR/platform-eks.sh"

running_tag() {
  # running_tag WORKLOAD: image tag that the workload is set to run
  image=$("${PLATFORM}_running_image" "$1")
  echo "${image##*:}"
}

replicas() { "${PLATFORM}_replicas" "$1"; }

scale() { "${PLATFORM}_scale" "$1" "$2"; }

detach() { "${PLATFORM}_detach"; }

roll_out() {
  # roll_out WORKLOAD REPOSITORY TAG: start TAG and wait until it is healthy
  aws ecr describe-images --region "$REGION" --repository-name "$2" --image-ids "imageTag=$3" >/dev/null \
    || die "image $2:$3 is not in ECR in $REGION"
  repository=$(aws ecr describe-repositories --region "$REGION" --repository-names "$2" \
    --query 'repositories[0].repositoryUri' --output text)
  log "roll out $3 on $STACK/$1 ($PLATFORM) in $REGION"
  "${PLATFORM}_roll_out" "$1" "$repository:$3" "$3"
}
