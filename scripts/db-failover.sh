#!/bin/sh
# Aurora global database failover.
#
# The site can serve from the secondary region at any time. Writes need a
# writer, so after a primary region failure you promote the secondary cluster
# and point the db.<domain> name at the new writer.
#
# Actions:
#   status     show the global cluster and the writer of each region
#   promote    promote the secondary region (use after a region failure)
#   switchover  planned move of the writer to the secondary region
#
# Required environment (set by GitLab CI):
#   TF_STATE_BUCKET, TF_STATE_REGION, TF_STATE_LOCK_TABLE
set -eu

TF_DIR="${TF_DIR:-iac}"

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

ACTION="${1:-status}"

tf_init

GLOBAL=$(out_json database_endpoints | jq -r .global_cluster_id)
PRIMARY_ARN=$(out_json database_endpoints | jq -r .cluster_arns.primary)
SECONDARY_ARN=$(out_json database_endpoints | jq -r .cluster_arns.secondary)
SECONDARY_REGION=$(out_json regions | jq -r .secondary)

show_writer() {
  aws rds describe-global-clusters \
    --global-cluster-identifier "$GLOBAL" \
    --query 'GlobalClusters[0].{Status:Status,Writer:WriterDBClusterArn,Failover:FailoverState.Status}' \
    --output table
}

case "$ACTION" in
  status)
    log "global cluster $GLOBAL"
    show_writer
    aws rds describe-db-clusters --region "$SECONDARY_REGION" \
      --db-cluster-identifier "$(basename "$SECONDARY_ARN")" \
      --query 'DBClusters[0].{Status:Status,Endpoint:Endpoint,Reader:ReaderEndpoint}' \
      --output table
    ;;

  promote|switchover)
    [ -n "$SECONDARY_ARN" ] || { echo "secondary cluster ARN is missing" >&2; exit 1; }

    if [ "$ACTION" = "promote" ]; then
      COMMAND="failover-global-cluster"
    else
      COMMAND="switchover-global-cluster"
    fi

    log "$COMMAND $GLOBAL -> $SECONDARY_ARN"
    aws rds "$COMMAND" \
      --global-cluster-identifier "$GLOBAL" \
      --target-db-cluster-arn "$SECONDARY_ARN"

    log "wait for the global cluster to settle (up to 20 minutes)"
    i=1
    while [ "$i" -le 120 ]; do
      STATE=$(aws rds describe-global-clusters \
        --global-cluster-identifier "$GLOBAL" \
        --query 'GlobalClusters[0].FailoverState.Status' \
        --output text)
      log "global cluster state: ${STATE:-none}"
      if [ "$STATE" = "None" ] || [ -z "$STATE" ]; then
        break
      fi
      i=$((i + 1))
      sleep 10
    done

    NEW_WRITER=$(aws rds describe-db-clusters --region "$SECONDARY_REGION" \
      --db-cluster-identifier "$(basename "$SECONDARY_ARN")" \
      --query 'DBClusters[0].Endpoint' --output text)

    [ -n "$NEW_WRITER" ] || { echo "could not read the new writer endpoint" >&2; exit 1; }
    log "new writer: $NEW_WRITER"

    # Move the db.<domain> record and keep the other switches as they are.
    log "point db.<domain> at $NEW_WRITER"
    LIVE=$(out live_color)
    BLUE_TAG=$(out_json image_tags | jq -r .blue)
    GREEN_TAG=$(out_json image_tags | jq -r .green)
    MODE=$(out maintenance_mode)
    PAGE=$(out maintenance_image_tag)

    tf apply -auto-approve -input=false \
      -var "db_writer_endpoint_override=$NEW_WRITER" \
      -var "live_color=$LIVE" \
      -var "image_tag_blue=$BLUE_TAG" \
      -var "image_tag_green=$GREEN_TAG" \
      -var "maintenance_mode=$MODE" \
      -var "maintenance_image_tag=$PAGE"

    log "done. Restart the ECS services to pick up the new DNS answer:"
    log "  aws ecs update-service --cluster <cluster> --service <service> --force-new-deployment --region <region>"
    ;;

  *)
    echo "unknown action: $ACTION (use status, promote or switchover)" >&2
    exit 1
    ;;
esac
