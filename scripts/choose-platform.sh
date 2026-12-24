#!/bin/sh
# The ECS or EKS switch. Prints the platform that Terraform must build. It is
# one choice for the whole installation: both regions always use the same one.
#
#   choose-platform.sh           the platform for the next plan
#   choose-platform.sh current   the platform that exists now, or "none"
#
# Environment:
#   COMPUTE_PLATFORM          ecs, eks, or keep (stay on the current one)
#   CONFIRM_PLATFORM_CHANGE   "yes" allows a change of an existing platform.
#                             The website is down during that change
#   NAME_PREFIX, PRIMARY_REGION
set -eu

NAME_PREFIX="${NAME_PREFIX:-webapp-prod}"
PRIMARY_REGION="${PRIMARY_REGION:-eu-west-1}"
WANTED="${COMPUTE_PLATFORM:-keep}"
export AWS_PAGER=""

die() { echo "ERROR: $*" >&2; exit 1; }

# Terraform writes this parameter. "None" means that nothing is built yet.
value=$(aws ssm get-parameters --region "$PRIMARY_REGION" --names "/$NAME_PREFIX-primary/compute" \
  --query 'Parameters[0].Value' --output text) || die "cannot read the current platform in $PRIMARY_REGION"
case "$value" in
  "" | None) CURRENT=none ;;
  *) CURRENT=$(printf '%s' "$value" | jq -r .platform) ;;
esac

if [ "${1:-}" = "current" ]; then
  echo "$CURRENT"
  exit 0
fi

case "$WANTED" in
  keep)
    [ "$CURRENT" != "none" ] \
      || die "choose the platform first. Start a new pipeline with PIPELINE=iac and COMPUTE_PLATFORM=ecs or eks."
    WANTED="$CURRENT"
    ;;
  ecs | eks) ;;
  *) die "COMPUTE_PLATFORM must be ecs, eks or keep, not '$WANTED'" ;;
esac

if [ "$CURRENT" != "none" ] && [ "$CURRENT" != "$WANTED" ] && [ "${CONFIRM_PLATFORM_CHANGE:-}" != "yes" ]; then
  die "the website runs on $CURRENT. A change to $WANTED removes $CURRENT and takes the website down until the next release. To do it, add the variable CONFIRM_PLATFORM_CHANGE=yes to the pipeline."
fi

echo "compute platform: $WANTED (now: $CURRENT)" >&2
echo "$WANTED"
