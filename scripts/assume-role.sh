#!/bin/sh
# Exchange the GitLab OIDC token for short lived AWS credentials.
# Source this file from a CI job: . scripts/assume-role.sh
# Needs: AWS_ROLE_ARN, GITLAB_OIDC_TOKEN (id_tokens), aws cli, jq

assume_role() {
  if [ -z "${AWS_ROLE_ARN:-}" ]; then
    echo "AWS_ROLE_ARN is not set. Using the credentials already in the environment."
    return 0
  fi

  if [ -z "${GITLAB_OIDC_TOKEN:-}" ]; then
    echo "GITLAB_OIDC_TOKEN is empty. Add the id_tokens block to the job." >&2
    return 1
  fi

  echo "Assuming $AWS_ROLE_ARN"

  CREDS=$(aws sts assume-role-with-web-identity \
    --role-arn "$AWS_ROLE_ARN" \
    --role-session-name "gitlab-${CI_PIPELINE_ID:-local}" \
    --web-identity-token "$GITLAB_OIDC_TOKEN" \
    --duration-seconds 3600 \
    --output json)

  AWS_ACCESS_KEY_ID=$(echo "$CREDS" | jq -r '.Credentials.AccessKeyId')
  AWS_SECRET_ACCESS_KEY=$(echo "$CREDS" | jq -r '.Credentials.SecretAccessKey')
  AWS_SESSION_TOKEN=$(echo "$CREDS" | jq -r '.Credentials.SessionToken')
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

  unset CREDS
}

assume_role
