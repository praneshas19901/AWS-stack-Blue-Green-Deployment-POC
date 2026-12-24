#!/bin/sh
# EKS part of the release scripts. lib.sh loads it. A workload is blue, green
# or maintenance. platform-ecs.sh has the same functions for ECS.
#
# Needs kubectl, and helm for a release. If they are missing, the script gets
# kubectl from dl.k8s.io and helm from the Alpine packages (CI image).
#
# LBC_CHART_VERSION: chart version of the AWS Load Balancer Controller

LBC_CHART_VERSION="${LBC_CHART_VERSION:-3.7.1}"
NAMESPACE="${NAMESPACE:-webapp}"
MAINTENANCE_PODS="${MAINTENANCE_PODS:-2}"
K8S_DIR="$SCRIPT_DIR/../k8s"

setting() { printf '%s' "$COMPUTE" | jq -r ".$1"; }

ensure_kubectl() {
  command -v kubectl >/dev/null && return 0
  version=$(aws eks describe-cluster --region "$REGION" --name "$STACK" --query cluster.version --output text)
  case "$(uname -m)" in aarch64 | arm64) arch=arm64 ;; *) arch=amd64 ;; esac
  release=$(curl -fsSL --max-time 30 "https://dl.k8s.io/release/stable-$version.txt") || die "cannot find a kubectl release for $version"
  log "get kubectl $release"
  mkdir -p "$WORK_DIR/bin"
  curl -fsSL --max-time 300 -o "$WORK_DIR/bin/kubectl" "https://dl.k8s.io/release/$release/bin/linux/$arch/kubectl" \
    || die "cannot download kubectl"
  sum=$(curl -fsSL --max-time 30 "https://dl.k8s.io/release/$release/bin/linux/$arch/kubectl.sha256")
  echo "$sum  $WORK_DIR/bin/kubectl" | sha256sum -c - >/dev/null || die "the checksum of kubectl is wrong"
  chmod +x "$WORK_DIR/bin/kubectl"
  PATH="$WORK_DIR/bin:$PATH"
}

ensure_helm() {
  command -v helm >/dev/null && return 0
  if ! command -v apk >/dev/null; then die "helm is not installed"; fi
  apk add --no-cache helm >/dev/null || die "cannot install helm"
}

eks_connect() {
  ensure_kubectl
  KUBECONFIG="$WORK_DIR/$STACK.kubeconfig"
  export KUBECONFIG
  [ -s "$KUBECONFIG" ] || aws eks update-kubeconfig --region "$REGION" --name "$STACK" \
    --kubeconfig "$KUBECONFIG" >/dev/null
}

kube() { kubectl --namespace "$NAMESPACE" --request-timeout=30s "$@"; }

# Server-side apply: no copy of the Secret in an annotation, and the
# autoscaler keeps the number of pods.
apply() { kubectl apply --server-side --force-conflicts --field-manager=release-scripts -f - >/dev/null; }

eks_running_image() {
  image=$(kube get deployment "$1" --ignore-not-found -o 'jsonpath={.spec.template.spec.containers[0].image}')
  # The same answer as a new ECS service gives.
  echo "${image:-none:bootstrap}"
}

eks_replicas() {
  count=$(kube get deployment "$1" --ignore-not-found -o 'jsonpath={.spec.replicas}')
  echo "${count:-0}"
}

wait_rollout() { kubectl --namespace "$NAMESPACE" rollout status "deployment/$1" --timeout=11m >&2; }

eks_scale() {
  kube scale deployment "$1" --replicas="$2" >/dev/null
  wait_rollout "$1"
}

install_controller() {
  ensure_helm
  installed=$(helm list --namespace kube-system --filter '^aws-load-balancer-controller$' --deployed -o json | jq -r '.[0].chart // ""')
  [ "$installed" = "aws-load-balancer-controller-$LBC_CHART_VERSION" ] && return 0

  log "install the AWS Load Balancer Controller $LBC_CHART_VERSION on $STACK"
  # helm upgrade does not update the definitions of a chart, so apply them.
  helm show crds aws-load-balancer-controller --repo https://aws.github.io/eks-charts \
    --version "$LBC_CHART_VERSION" >"$WORK_DIR/crds.yaml"
  apply <"$WORK_DIR/crds.yaml"
  # It only registers pods in target groups. Everything else is off.
  helm upgrade --install aws-load-balancer-controller aws-load-balancer-controller \
    --repo https://aws.github.io/eks-charts --version "$LBC_CHART_VERSION" \
    --namespace kube-system --skip-crds --wait --timeout 10m \
    --set "clusterName=$STACK" --set "region=$REGION" --set "vpcId=$(setting vpc_id)" \
    --set serviceAccount.name=aws-load-balancer-controller \
    --set keepTLSSecret=true \
    --set createIngressClassResource=false \
    --set enableServiceMutatorWebhook=false \
    --set enableBackendSecurityGroup=false \
    --set enableShield=false --set enableWaf=false --set enableWafv2=false \
    --set controllerConfig.featureGates.ALBGatewayAPI=false \
    --set controllerConfig.featureGates.NLBGatewayAPI=false >&2
}

render() {
  # render FILE: fill in the {{...}} values. They hold no "|" or "&".
  sed -e "s|{{NAMESPACE}}|$NAMESPACE|g" \
    -e "s|{{WORKLOAD}}|$workload|g" \
    -e "s|{{IMAGE}}|$image|g" \
    -e "s|{{IMAGE_TAG}}|$tag|g" \
    -e "s|{{TARGET_GROUP_ARN}}|$group_arn|g" \
    -e "s|{{CONTAINER_PORT}}|$port|g" \
    -e "s|{{CONFIG_CHECKSUM}}|$checksum|g" \
    -e "s|{{CPU}}|$(setting cpu)|g" \
    -e "s|{{MEMORY}}|$(setting memory)|g" \
    -e "s|{{MIN_PODS}}|$min_pods|g" \
    -e "s|{{MAX_PODS}}|$(setting max_pods)|g" \
    -e "s|{{CPU_TARGET}}|$(setting cpu_target)|g" \
    "$K8S_DIR/$1"
}

apply_settings() {
  # The ConfigMap and the Secret of one color. Each color has its own, so a
  # deployment to the standby never changes the live color.
  config=$(printf '%s' "$COMPUTE" | jq -c --arg ns "$NAMESPACE" --arg name "$1" \
    --arg prefix "$STACK-$1:" --arg region "$REGION" '
      {apiVersion: "v1", kind: "ConfigMap", metadata: {name: $name, namespace: $ns},
       data: (.env + {REDIS_KEY_PREFIX: $prefix, AWS_REGION: $region})}')
  secret=$(aws secretsmanager get-secret-value --region "$REGION" --secret-id "$(setting secret_arn)" \
    --query SecretString --output text) || die "cannot read the database secret in $REGION"
  # The values go through pipes, never through arguments or the log.
  manifest=$(printf '%s' "$secret" | jq -c --arg ns "$NAMESPACE" --arg name "$1" '
      {apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: $name, namespace: $ns},
       stringData: {DB_USER: .username, DB_PASSWORD: .password}}')
  printf '%s' "$config" | apply
  printf '%s' "$manifest" | apply
  checksum=$(printf '%s%s' "$config" "$manifest" | sha256sum | cut -c1-32)
  unset secret manifest
}

eks_roll_out() {
  # eks_roll_out WORKLOAD IMAGE TAG
  workload="$1"
  image="$2"
  tag="$3"
  checksum=""

  install_controller
  case "$workload" in
    blue) group_arn="$BLUE_TG" ;;
    green) group_arn="$GREEN_TG" ;;
    *) group_arn="$MAINT_TG" ;;
  esac
  if [ "$workload" = "maintenance" ]; then
    port=$(setting maintenance_port)
    min_pods="$MAINTENANCE_PODS"
    manifest_file=maintenance.yaml
  else
    port=$(setting app_port)
    min_pods=$(setting min_pods)
    manifest_file=web.yaml
  fi

  render namespace.yaml | apply
  render service.yaml | apply
  [ "$workload" = "maintenance" ] || apply_settings "$workload"
  render "$manifest_file" | apply

  # A new Deployment starts with one pod. Do not wait for the autoscaler.
  if [ "$(eks_replicas "$workload")" -lt "$min_pods" ]; then
    kube scale deployment "$workload" --replicas="$min_pods" >/dev/null
  fi

  # Waits for the ALB too, because the pods have a readiness gate.
  if ! wait_rollout "$workload"; then
    kube get pods -l "app=$workload" >&2 || true
    kube get events --field-selector type=Warning --sort-by=.lastTimestamp >&2 || true
    if kube rollout undo "deployment/$workload" >&2; then result="The old pods are back."; else result="There is no older version to go back to."; fi
    die "the image $tag did not become healthy on $STACK/$workload. $result"
  fi
}

eks_detach() {
  # Takes the pods out of the target groups before Terraform deletes the
  # cluster. Without this, the addresses of deleted pods stay in them.
  kube delete targetgroupbindings.elbv2.k8s.aws --all --timeout=2m >&2
}
