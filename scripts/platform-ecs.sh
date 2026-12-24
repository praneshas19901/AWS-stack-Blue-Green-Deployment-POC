#!/bin/sh
# ECS part of the release scripts. lib.sh loads it. A workload is blue, green
# or maintenance. platform-eks.sh has the same functions for EKS.

ecs_service() {
  # ecs_service WORKLOAD QUERY
  aws ecs describe-services --region "$REGION" --cluster "$STACK" --services "$STACK-$1" \
    --query "services[0].$2" --output text
}

ecs_running_image() {
  td=$(ecs_service "$1" taskDefinition)
  need "$td" "ECS service $STACK-$1"
  aws ecs describe-task-definition --region "$REGION" --task-definition "$td" \
    --query 'taskDefinition.containerDefinitions[0].image' --output text
}

ecs_replicas() { ecs_service "$1" desiredCount; }

ecs_scale() {
  aws ecs update-service --region "$REGION" --cluster "$STACK" --service "$STACK-$1" \
    --desired-count "$2" >/dev/null
  aws ecs wait services-stable --region "$REGION" --cluster "$STACK" --services "$STACK-$1"
}

ecs_roll_out() {
  # ecs_roll_out WORKLOAD IMAGE TAG
  # The newest revision of the family is the template, so a change that
  # Terraform made to the size or the variables goes out as well.
  definition=$(aws ecs describe-task-definition --region "$REGION" --task-definition "$STACK-$1" \
    --query taskDefinition --output json \
    | jq -c --arg image "$2" --arg tag "$3" '
        del(.taskDefinitionArn, .revision, .status, .requiresAttributes, .compatibilities,
            .registeredAt, .registeredBy, .deregisteredAt)
        | .containerDefinitions[0].image = $image
        | .containerDefinitions[0].environment =
            ([.containerDefinitions[0].environment[]? | select(.name != "APP_VERSION")]
             + [{name: "APP_VERSION", value: $tag}])')
  new=$(aws ecs register-task-definition --region "$REGION" --cli-input-json "$definition" \
    --query 'taskDefinition.taskDefinitionArn' --output text)

  aws ecs update-service --region "$REGION" --cluster "$STACK" --service "$STACK-$1" \
    --task-definition "$new" >/dev/null
  aws ecs wait services-stable --region "$REGION" --cluster "$STACK" --services "$STACK-$1" \
    || die "$STACK-$1 in $REGION is not stable. Look at the ECS events and the log group /ecs/$STACK-$1."

  # The circuit breaker goes back to the old revision by itself. The service is
  # then stable, but with the old image.
  now=$(ecs_service "$1" taskDefinition)
  [ "$now" = "$new" ] || die "ECS rolled $STACK-$1 in $REGION back to $now. The image $3 did not become healthy."
}

ecs_detach() { die "$REGION runs on ECS. ECS removes its targets by itself when Terraform deletes the services."; }
