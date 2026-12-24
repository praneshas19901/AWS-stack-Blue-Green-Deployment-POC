#!/bin/sh
# Exchange the GitLab OIDC token for short lived AWS credentials.
# Source this file from a CI job: . scripts/assume-role.sh
# Needs: AWS_ROLE_ARN or AWS_PLAN_ROLE_ARN, GITLAB_OIDC_TOKEN (id_tokens),
#        aws cli, jq
#
# AWS_ROLE_ARN is a protected variable, so only the main branch sees it. A
# merge request uses the read-only AWS_PLAN_ROLE_ARN.

assume_role() {
  role="${AWS_ROLE_ARN:-${AWS_PLAN_ROLE_ARN:-}}"

  if [ -z "$role" ]; then
    if [ -n "${CI:-}" ]; then
      echo "AWS_ROLE_ARN is empty. Set it in Settings > CI/CD > Variables. A protected variable needs a protected branch." >&2
      return 1
    fi
    echo "AWS_ROLE_ARN is not set. Using the credentials already in the environment."
    return 0
  fi

  if [ -z "${GITLAB_OIDC_TOKEN:-}" ]; then
    echo "GITLAB_OIDC_TOKEN is empty. Add the id_tokens block to the job." >&2
    return 1
  fi

  echo "Assuming $role"

  creds=$(aws sts assume-role-with-web-identity \
    --role-arn "$role" \
    --role-session-name "gitlab-${CI_PIPELINE_ID:-local}" \
    --web-identity-token "$GITLAB_OIDC_TOKEN" \
    --duration-seconds "${AWS_ROLE_DURATION_SECONDS:-3600}" \
    --output json) || return 1

  AWS_ACCESS_KEY_ID=$(echo "$creds" | jq -r '.Credentials.AccessKeyId')
  AWS_SECRET_ACCESS_KEY=$(echo "$creds" | jq -r '.Credentials.SecretAccessKey')
  AWS_SESSION_TOKEN=$(echo "$creds" | jq -r '.Credentials.SessionToken')
  export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

  unset creds role
}

assume_role
