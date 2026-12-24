# AWS blue-green website platform

This repository holds a Node.js website on AWS in two regions. The containers
run on **Amazon ECS or Amazon EKS: you choose one before the first
infrastructure run** (section 4.6). Terraform builds the platform. GitLab CI
runs three pipelines:

1. **Pipeline 1, infrastructure as code:** validate, plan, apply.
2. **Pipeline 2, application deploy:** build from `main`, deploy blue-green.
3. **Pipeline 3, maintenance page:** switch the ALB to a static page, and back.

**Who owns what.** Terraform creates every AWS resource. The live color, the
running images, the maintenance switch and, on EKS, the Kubernetes objects belong
to the release scripts. Terraform ignores them. So `iac:apply` does not move
traffic, and a release never applies an infrastructure change. The one exception
is a confirmed change between ECS and EKS (section 4.6).

**Names in this document.** `<name>` is `<project>-<environment>`, by default
`webapp-prod`. `<stack>` is the name of one region: `webapp-prod-primary` or
`webapp-prod-secondary`.

**Status.** The code passes its local checks, but it has not run on a real AWS
account yet. See section 5 of `solution_requirements.md`.

---

## 1. Tech stack

| Layer | Technology | Why |
| --- | --- | --- |
| Infrastructure | Terraform 1.12.2 (1.11 or later), AWS provider `~> 5.100` | One state file, one AWS provider per region |
| CI/CD | GitLab CI, OIDC token, short lived AWS role | No long lived AWS keys in GitLab |
| Website | Node.js 24 (Alpine), `pg` client | Small image, one dependency |
| Compute, option 1 | Amazon ECS on Fargate | No servers to patch, spread over zones |
| Compute, option 2 | Amazon EKS 1.36 in Auto Mode | Kubernetes, AWS runs and patches the nodes |
| Scaling | ECS: Application Auto Scaling. EKS: HorizontalPodAutoscaler. Both on CPU | Keep 4+ containers per region, scale up on load |
| Load balancer | Application Load Balancer (one per region) | Two listeners, target groups for blue, green and the maintenance page |
| Firewall | AWS WAF v2, managed rule groups | One ACL at the ALB, one at the edge |
| CDN | Amazon CloudFront with origin failover | Caching, TLS, region failover |
| Certificates | AWS Certificate Manager, DNS validation | Created by Terraform, renewed by AWS |
| Database | Aurora PostgreSQL 15.10 global database | Writer in region 1, read-only copy in region 2 |
| Cache | ElastiCache for Redis, Multi-AZ, TLS | Cache reads in front of PostgreSQL |
| Images | Amazon ECR in each region | Pull images near the containers |
| Secrets | AWS Secrets Manager, copied to region 2 | No database password in code, CI or Terraform state |
| Backups | AWS Backup, hourly with cross-region copy | Recovery point in both regions |
| DNS | Amazon Route 53 with a health check | Site name, ALB names, failover for writes |
| Logs | CloudWatch Logs and Container Insights | Find errors per color and per region |

---

## 2. Function of each element

| Element | Function |
| --- | --- |
| `app/server.js` | Starts the HTTP server, the Redis connection and the database access |
| `app/handler.js` | Routes, status rule (200/404/401 pass, all others redirect to `/error`), cached `/api/info` |
| `app/db.js` | PostgreSQL access: reads in the local region, writes to the global writer |
| `app/cache.js` | Small Redis client: `getOrSet`, timeout, reconnect, cache statistics |
| `app/error.html` | Custom error page. Served by the app and, from S3, by CloudFront |
| `app/test/` | Unit tests, run by `app:test` |
| `maintenance/` | Static maintenance page, its nginx configuration and Dockerfile |
| `iac/main.tf` | Wires all modules, the VPC peering and the Route 53 names |
| `iac/modules/network` | VPC, 2 public plus 2 private subnets, 2 NAT gateways, route tables |
| `iac/modules/acm` | One certificate per ALB region and one in `us-east-1` for CloudFront |
| `iac/modules/alb-waf` | ALB, target groups, listeners 443 and 8443, maintenance rule, WAF |
| `iac/compute.tf` | The ECS or EKS switch: builds one of the next two modules in both regions |
| `iac/modules/eks-app` | EKS cluster, IAM roles, logs, metrics. Only with `eks` |
| `iac/modules/ecs-app` | Only with `ecs`. ECS cluster, one service per color, maintenance service, IAM, logs, autoscaling |
| `iac/modules/aurora-global` | Aurora global cluster, master secret, encryption keys, backups, lag alarm |
| `iac/modules/elasticache` | Redis replication group per region, subnet group, security group |
| `iac/modules/cdn` | CloudFront distribution, edge WAF, origins with failover, error responses |
| `iac/modules/ecr` | Image repository with scan on push and 30-image lifecycle |
| `iac/modules/maintenance-page` | S3 bucket with a copy of the maintenance page and the edge error page |
| `k8s/namespace.yaml`, `k8s/service.yaml` | Only with `eks`. Namespace, and the link between a workload and its target group |
| `k8s/web.yaml` | Only with `eks`. Deployment, autoscaler and disruption budget of one color |
| `k8s/maintenance.yaml` | Only with `eks`. Deployment of the maintenance page |
| `ci/templates.yml` | Default variables and the shared parts of the CI jobs |
| `scripts/assume-role.sh` | Exchanges the GitLab OIDC token for AWS credentials |
| `scripts/choose-platform.sh` | Reads the ECS or EKS switch and protects a running platform |
| `scripts/lib.sh` | Shared functions of the release scripts |
| `scripts/platform-ecs.sh`, `scripts/platform-eks.sh` | How to start, scale and check containers on each platform |
| `scripts/bluegreen.sh` | `deploy`, `switch`, `rollback`, `status`, `detach` |
| `scripts/maintenance.sh` | `toggle`, `on`, `off`, `publish`, `status` |
| `scripts/db-failover.sh` | `status`, `switchover`, `promote` for the Aurora global database |

### Traffic path

```
user
  -> Route 53 site record -> CloudFront + edge WAF
     pages (GET, HEAD, OPTIONS)
       -> origin-primary.<domain>   -> ALB region 1 + WAF -> live color
          | on 500/502/503/504 or no connection
       -> origin-secondary.<domain> -> ALB region 2 + WAF -> live color
     /api/* (every method, never cached)
       -> origin-active.<domain>    -> region 1, or region 2 while the
                                       Route 53 health check of region 1 fails
  -> container (blue or green) on ECS Fargate or EKS
       -> Redis cache of the region
       -> reads:  Aurora reader of the region
       -> writes: Aurora global writer (over VPC peering from the other region)
```

A CloudFront origin group accepts only GET, HEAD and OPTIONS. **Put every route
that needs POST, PUT, PATCH or DELETE below `/api/`.** Other paths refuse those
methods at the edge.

### Application listeners

| Listener | Port | Sends traffic to |
| --- | --- | --- |
| Production | 443 | Live color. The maintenance rule comes first while maintenance mode is on |
| Test | 8443 | Standby color, for a smoke test before the switch |

There is no port 80 listener. CloudFront redirects HTTP to HTTPS.

### Who can reach the ALB

Only CloudFront and the Route 53 health checks reach port 443. Port 8443 is
closed. A deploy or maintenance job adds the address of its runner to the
security group `<stack>-alb-ci` and removes it at the end. For people or
self-hosted runners, set `alb_allowed_cidrs`.

On EKS, the Kubernetes API has a public address too, because the GitLab runners
need it. IAM checks every request. Limit it with `eks_public_access_cidrs` if your
runners have fixed addresses.

---

## 3. Repository layout

```
app/                 Node.js website, tests, Dockerfile, error page
maintenance/         static maintenance page, nginx configuration, Dockerfile
iac/                 Terraform root and modules
k8s/                 Kubernetes objects (EKS only)
scripts/             CI helper scripts
ci/                  GitLab CI job definitions
.gitlab-ci.yml       pipeline selection, includes the three pipelines
```

---

## 4. Setup (do this once)

### 4.1 Terraform state bucket

Put the bucket in a third region, so the state is available when a website
region is down. Terraform locks the state with a file in the bucket. A DynamoDB
table is not needed.

```bash
AWS_REGION=eu-central-1
BUCKET=my-terraform-state-123456789012

aws s3api create-bucket --bucket "$BUCKET" --region "$AWS_REGION" \
  --create-bucket-configuration LocationConstraint="$AWS_REGION"
aws s3api put-bucket-versioning --bucket "$BUCKET" \
  --versioning-configuration Status=Enabled
aws s3api put-public-access-block --bucket "$BUCKET" \
  --public-access-block-configuration \
  BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
```

### 4.2 GitLab OIDC roles in AWS

Create an IAM OIDC provider for `https://gitlab.com`, then the **deploy role**.
It trusts only the `main` branch of this project:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::<account>:oidc-provider/gitlab.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": {
        "gitlab.com:aud": "https://gitlab.com",
        "gitlab.com:sub": "project_path:<group>/<project>:ref_type:branch:ref:main"
      }
    }
  }]
}
```

The same role must always run `iac:apply`. On EKS, the role that creates the
cluster gets access to it, and the release jobs need that access.

Attach `PowerUserAccess` for the first run, then tighten. The role also needs
`iam:*Role*` (this includes `iam:PassRole`) and `iam:*Policy*` for the ECS or EKS,
Backup and container roles.

The first apply can take close to one hour. Set the maximum session duration of
the role to 2 hours and the variable `AWS_ROLE_DURATION_SECONDS` to `7200`.

**Optional plan role** for merge requests: trust
`project_path:<group>/<project>:*` with `StringLike`, and attach
`ReadOnlyAccess`. The plan also reads the database secret, so it needs
`secretsmanager:GetSecretValue` on `<name>-db-master-*`.
Everyone who can push a branch can then use this role. If that is not
acceptable, do not create it. Merge requests then run `iac:validate` only.

### 4.3 GitLab CI/CD variables

Set these in **Settings > CI/CD > Variables**. `main` must be a protected
branch, because only protected branches see protected variables.

| Variable | Example | Notes |
| --- | --- | --- |
| `AWS_ROLE_ARN` | `arn:aws:iam::123456789012:role/gitlab-deploy` | Mark as protected |
| `AWS_ROLE_DURATION_SECONDS` | `7200` | Optional, default 3600. Not above the maximum of the role |
| `AWS_PLAN_ROLE_ARN` | `arn:aws:iam::123456789012:role/gitlab-plan` | Optional, not protected. Turns on `iac:plan` for merge requests |
| `TF_STATE_BUCKET` | `my-terraform-state-123456789012` | Not protected |
| `TF_STATE_REGION` | `eu-central-1` | Region of the bucket. Not protected |
| `TF_VAR_domain_name` | `www.example.com` | Must be in the Route 53 zone. Not protected |
| `TF_VAR_hosted_zone_id` | `Z0123456789ABCDEFGHIJ` | Not protected |
| `PRIMARY_REGION` | `eu-west-1` | Optional, this is the default. Also sets the Terraform region |
| `SECONDARY_REGION` | `us-west-2` | Optional, this is the default. Also sets the Terraform region |
| `NAME_PREFIX` | `webapp-prod` | Optional. Must equal `${project}-${environment}` |

`COMPUTE_PLATFORM` is not in this table. It is a field of the pipeline form, see
section 4.6.

These are optional too, and mostly for special cases:

| Variable | Default | Effect |
| --- | --- | --- |
| `RUNNER_CIDR` | public address of the runner | Address that the scripts allow on the ALB |
| `REGION_KEYS` | `primary secondary` | Regions that a release or maintenance job works on. Only for an outage, see section 9.3 |
| `ATTEMPTS` / `SLEEP_SECONDS` | `30` / `10` | Retries of the HTTP checks, and the seconds between them |
| `MAINTENANCE_PODS` | `2` | EKS only. Pods of the maintenance page |
| `LBC_CHART_VERSION` | `3.7.1` | EKS only. Helm chart of the AWS Load Balancer Controller |

### 4.4 Terraform variables you may change

Set them as `TF_VAR_<name>` in GitLab, or change the default in
`iac/variables.tf`. The `ecs_` sizes are also used for the pods on EKS. Do not
set `compute_platform` here. Use the switch in section 4.6.

| Variable | Default | Effect |
| --- | --- | --- |
| `ecs_min_tasks` | `4` | Minimum tasks or pods per color per region (rejects less than 4) |
| `ecs_max_tasks` | `12` | Maximum tasks or pods per color per region |
| `ecs_task_cpu` / `ecs_task_memory` | `512` / `1024` | Size of a task or pod |
| `ecs_cpu_target_utilization` | `60` | CPU percent that starts scale out |
| `eks_kubernetes_version` | `1.36` | EKS only. Raise it one minor version at a time |
| `eks_public_access_cidrs` | `["0.0.0.0/0"]` | EKS only. Networks that reach the Kubernetes API. The GitLab runners need it. IAM checks every request |
| `eks_admin_role_arns` | `[]` | EKS only. IAM roles of people who need `kubectl` |
| `alb_allowed_cidrs` | `[]` | Extra networks that may reach both ALB listeners |
| `primary_vpc_cidr` / `secondary_vpc_cidr` | `10.10.0.0/16` / `10.20.0.0/16` | Networks of the two VPCs. They must not overlap. Choose them before the first run |
| `nat_gateway_count` | `2` | NAT gateways per region, one per zone |
| `db_engine_version` | `15.10` | Aurora version. 15.10 is a long term support release |
| `db_instance_class` | `db.r6g.large` | Aurora size |
| `db_instance_count` | `2` | Instances per cluster, one per zone |
| `db_backup_retention_days` | `35` | Aurora automatic backups |
| `db_master_password_version` | `1` | Raise it to create a new master password |
| `cache_node_type` | `cache.r7g.large` | Redis node size |
| `cache_replica_count` | `1` | Redis replicas next to the primary |
| `cache_ttl_seconds` | `30` | Default cache time to live |
| `log_retention_days` | `30` | CloudWatch Logs retention |
| `enable_deletion_protection` | `true` | Protects the ALBs and Aurora. Set it to `false` and apply before you delete the platform |

#### Bring new container settings to the website

A change of the container size, variables or secrets needs `iac:apply` **and then
a release with a new commit**. A deployment of the commit that is already live
does nothing. An empty commit is enough:

```bash
git commit --allow-empty -m "Release new container settings"
git push
```

An empty commit starts no jobs by itself. Start `PIPELINE=app` on `main`, then
`deploy:switch`.

A change of `ecs_min_tasks`, `ecs_max_tasks` or `ecs_cpu_target_utilization` on
ECS works directly after the apply. On EKS it needs a release too.

### 4.5 Provider lock file

The lock file is now part of the repository, so every run uses the same provider
versions. It does not have the `random` provider yet. Run this once on a machine
with Terraform 1.11 or later, and commit the result:

```bash
terraform -chdir=iac init -backend=false -upgrade
terraform -chdir=iac providers lock \
  -platform=linux_amd64 -platform=darwin_arm64 -platform=windows_amd64
git add iac/.terraform.lock.hcl
```

### 4.6 Choose the platform: ECS or EKS

The switch is the field **`COMPUTE_PLATFORM`** in **Build > Pipelines > New
pipeline**. Set it when you run `PIPELINE=iac`:

| Value | Meaning |
| --- | --- |
| `ecs` | Both regions run on ECS Fargate |
| `eks` | Both regions run on EKS Auto Mode |
| `keep` | Stay on the platform that exists. This is the default |

- **There is no mixing.** It is one switch for both regions and for the website
  and the maintenance page. Terraform builds only the chosen platform.
- **The first run must choose.** With `keep`, `iac:plan` stops and asks for `ecs`
  or `eks`. Nothing is built by default.
- **Later runs keep the choice.** Leave the field on `keep`. A push that changes
  `iac/` does the same.
- **The other pipelines need no choice.** Deploy, rollback and maintenance ask
  AWS which platform exists. They refuse to work if the regions differ after an
  interrupted apply.

#### Which one?

| | ECS on Fargate | EKS Auto Mode |
| --- | --- | --- |
| Good for | One website, small team | Teams that use Kubernetes, more services on one cluster |
| To operate | Nothing below the container | Kubernetes upgrades. Version 1.36 has standard support until August 2, 2027 |
| Extra parts | None | AWS Load Balancer Controller, metrics and log add-ons |
| Cost | Tasks only | Two clusters, EC2 nodes, an Auto Mode fee per node |
| Tools for people | `aws` | `aws` and `kubectl` |
| Downloads by the CI jobs | Alpine packages | Also `kubectl` from `dl.k8s.io` and a Helm chart from `aws.github.io` |
| Logs | `/ecs/<stack>-<color>` | `/aws/containerinsights/<stack>/application`, cluster logs in `/aws/eks/<stack>/cluster` |

The rest is the same on both: ALB, listeners, target groups, WAF, CloudFront,
database, cache, blue-green, rollback, maintenance page and regional failover.

#### Change the platform later

This removes the old platform before the new one serves traffic. **The website
is down from `iac:apply` until `deploy:switch`, and the maintenance page is down
too.** Plan at least one hour, and try it in a test environment first.

1. Start a pipeline with `PIPELINE=iac` and the new `COMPUTE_PLATFORM`. Add the
   variable `CONFIRM_PLATFORM_CHANGE` with the value `yes`. Without it,
   `iac:plan` stops.
2. Read the plan. It must remove only the old platform. The database, cache, ALB
   and images stay.
3. Start `iac:apply`. From EKS to ECS, the job first takes the pods out of the
   ALBs.
4. Run `PIPELINE=maintenance-publish`, then `PIPELINE=app` and `deploy:switch`.
   This works with the same commit, because nothing runs on the new platform yet.

If you had maintenance mode on, it stays on. Run `PIPELINE=maintenance` at the
end to show the website.

#### How EKS works here

- Terraform builds the cluster. The release scripts apply the files in `k8s/`.
- The pods register in the same target groups that ECS would use. A pod counts
  as ready only when the ALB reports it as healthy.
- The scripts install the AWS Load Balancer Controller with Helm. It may only
  register pods. It cannot delete a target group. The controller that is built
  into Auto Mode is not used, because it deletes a target group together with
  its binding.
- Each color has its own ConfigMap and Secret. The scripts copy the database
  password from Secrets Manager at each deployment.

### 4.7 First run

Start pipelines 1 to 3 with **Build > Pipelines > New pipeline** on `main`.

1. `PIPELINE=iac` with `COMPUTE_PLATFORM=ecs` or `eks`: read the plan, then start
   `iac:apply`. On ECS, the services use the placeholder tag `bootstrap`, which
   does not exist, so they have no healthy tasks yet. This is expected. On EKS,
   the cluster is empty until step 3.
2. Check the output `database_endpoints` of `iac:apply`. If `global_writer` is
   empty, AWS had not published the name yet: run `PIPELINE=iac` again with
   `COMPUTE_PLATFORM=keep`.
3. `PIPELINE=maintenance-publish`: builds and starts the maintenance page.
4. `PIPELINE=app`: builds the image and deploys it to the standby color. Then
   start `deploy:switch`. The website is live.

The first push to GitLab starts a pipeline by itself. Its `iac:plan` job stops,
because nobody has chosen the platform yet. Ignore it and start with step 1.

---

## 5. Pipeline 1: infrastructure as code

File: `ci/iac-ci.yml`. Stages: `validate`, `plan`, `infra`.

| Job | When it runs | What it does |
| --- | --- | --- |
| `iac:validate` | Merge request or push that changes `iac/`, `app/error.html`, `maintenance/index.html` or the files of this pipeline; `PIPELINE=iac` | `terraform fmt -check`, `init -backend=false`, `validate` |
| `iac:plan` | Same changes on `main`; `PIPELINE=iac`; merge requests if `AWS_PLAN_ROLE_ARN` is set | Reads the ECS or EKS switch. Plan with the remote state, saved for 7 days |
| `iac:apply` | Manual, `main` only | Applies exactly the saved plan. In a change from EKS to ECS, it first takes the pods out of the ALBs |

### How to operate

1. Change files in `iac/`. Open a merge request.
2. Merge. On `main`, read the output of `iac:plan`. The first lines show the
   compute platform.
3. Start `iac:apply` by hand.
4. If the job says that the saved plan is stale, another apply ran in between.
   Start a new pipeline with `PIPELINE=iac` and `COMPUTE_PLATFORM=keep`.

`iac:apply` blocks the later stages of its pipeline. If a commit changes `iac/`
and `app/`, the application is built after the apply.

### Useful Terraform outputs

```bash
terraform -chdir=iac output site_url                  # public website
terraform -chdir=iac output -json alb_dns_names       # ALB name per region
terraform -chdir=iac output -json cache_endpoints     # Redis per region
terraform -chdir=iac output -json database_endpoints  # global writer and readers
terraform -chdir=iac output maintenance_page_url      # S3 static website URL
terraform -chdir=iac output compute_platform          # ecs or eks
terraform -chdir=iac output -json clusters            # cluster per region
terraform -chdir=iac output -json ecr_repository_urls # image repositories
terraform -chdir=iac output cloudfront_domain_name    # CloudFront name
```

The live color and the image tags are not Terraform outputs. Use
`sh scripts/bluegreen.sh status`.

---

## 6. Pipeline 2: build and deploy (blue-green)

File: `ci/app-deploy-ci.yml`. Runs on `main` when `app/`, `k8s/web.yaml`,
`k8s/service.yaml` or the pipeline file changes, or with `PIPELINE=app`.
`app:test` also runs on merge requests. The jobs are the same on ECS and EKS.

| Job | When | What it does |
| --- | --- | --- |
| `app:test` | Automatic | Syntax check and unit tests |
| `app:build` | Automatic | Builds `app/`, pushes the tag `<short commit SHA>` to both regional ECR repos |
| `deploy:standby` | Automatic, after build | Starts that tag on the standby color, waits until it is healthy, checks color **and version** on the test listener |
| `deploy:switch` | Manual | Tests the standby again in both regions, then moves the production listeners |
| `deploy:rollback` | Manual, or `PIPELINE=rollback` | Goes back to the release that was live before the last switch |

### How to operate a normal release

1. Merge to `main`.
2. Wait for `deploy:standby`. Both colors now run: the live color has the old
   image, the standby color has the new image.
3. Test the standby color by hand if you want. Your network must be in
   `alb_allowed_cidrs`. The certificate is for the site name, so connect like
   this:

   ```bash
   curl --connect-to www.example.com:8443:<alb-dns>:8443 https://www.example.com:8443/health
   ```

4. Start `deploy:switch`. Traffic moves in seconds. Both colors stay warm.
5. To go back, start `deploy:rollback`.

### What the scripts guarantee

- **A job can run again.** A region that already has the wanted release is not
  changed. A retry never moves traffic back.
- **`deploy:switch` moves only the image of its own pipeline.** If a newer
  pipeline replaced it on the standby color, the job stops.
- **`deploy:rollback` goes to a release, not to a color.** If a newer deployment
  replaced the old image on the standby color, the job deploys the old image
  there first. That takes some minutes instead of seconds.
- **All or nothing.** If the check after the switch fails in one region, all
  regions go back to the old release.
- **A bad image stays off the website.** If it does not become healthy, the job
  fails before any traffic moves, and the old version comes back on the standby
  color if there was one.
- **Enough capacity.** Before the switch, the standby color gets at least as many
  tasks or pods as the live color.

The old release is saved in the SSM parameter `/<stack>/previous-release`. The
platform is in `/<stack>/compute`.

### From a terminal

Your AWS credentials need the same rights as the deploy role. The scripts need
`aws`, `jq` and `curl`, and on EKS also `kubectl` and `helm`. They do not need
Terraform.

```bash
export DOMAIN_NAME=www.example.com
sh scripts/bluegreen.sh status
IMAGE_TAG=<short commit SHA> sh scripts/bluegreen.sh deploy
IMAGE_TAG=<short commit SHA> sh scripts/bluegreen.sh switch
sh scripts/bluegreen.sh rollback
```

---

## 7. Pipeline 3: maintenance page (manual switch)

File: `ci/maintenance-ci.yml`. It is standalone: it does not wait for a build, a
deployment or an apply, and it works while one of them fails.

| `PIPELINE` | Job | What it does |
| --- | --- | --- |
| `maintenance` | `maintenance:toggle` | Flips the mode in both regions and checks the production listeners |
| `maintenance-publish` | `maintenance:publish` | Builds `maintenance/`, pushes it to its own ECR repositories and starts it. The mode does not change |

### How to operate

Go to **Build > Pipelines > New pipeline**, choose `main`, then:

1. **Before maintenance:** run `PIPELINE=maintenance`. Every path of the website
   shows the maintenance page.
2. **After maintenance:** run `PIPELINE=maintenance` again. The website is back.
3. **To change the page text:** edit `maintenance/index.html`, merge, then run
   `PIPELINE=maintenance-publish`.

Do not use the retry button of a toggle job that succeeded, unless you want to
flip the mode again. A toggle job that failed puts the old mode back, so you can
retry it.

`sh scripts/maintenance.sh on` and `off` do the same from a terminal and do not
depend on the current mode.

### How it works

The production listener has a permanent rule for the maintenance target group.
While the mode is off, the rule matches only `maintenance-preview.<domain>`.
While it is on, it matches every path. The page is tested under the preview name
before the switch, so users do not get a 503.

The page is served by a small nginx container that always runs: one task per
region on ECS, two pods per region on EKS. Its status is 200 with
`Cache-Control: no-store`: CloudFront would replace a 503 with the error page. Terraform also puts a copy of the page in the S3 static
website (`maintenance_page_url`), because an ALB cannot send traffic to S3.

An `iac:apply` or a release does not change the mode. A `deploy:switch` during
maintenance takes effect for users when the mode goes off.

---

## 8. Error page and status rule

The error page is separate from the maintenance page. It starts by itself.

| Condition | Result |
| --- | --- |
| Status 200, 404 or 401 | Sent to the user unchanged |
| Any other status from the app | `302` redirect to `/error?code=<status>` |
| 400, 403, 405, 414, 416, 500, 501, 502, 503 or 504 from the edge or the origin | CloudFront shows the error page from S3 with the same status |

- `app/handler.js` holds the rule. `/health` is not redirected, so the ALB
  health check keeps the real status.
- `iac/modules/cdn` adds `custom_error_response` blocks for statuses that never
  reach the app (for example a WAF block). The page comes from S3, so it also
  works when no region can answer.

---

## 9. Failover: what happens and what you do

### 9.1 Automatic, no action

| Event | What AWS does | Time |
| --- | --- | --- |
| A container stops or fails its health check | ECS or EKS starts a new one | About 1 to 2 minutes |
| One availability zone fails | ALB, ECS or EKS, Aurora and Redis use the other zone | About 1 to 5 minutes |
| One region returns 5xx or does not answer: pages | CloudFront sends the request to the other origin | Seconds to 30 seconds |
| Region 1 does not answer: `/api/*` | The Route 53 health check fails, `origin-active` moves to region 2 | About 1 to 2 minutes |
| Redis primary node fails inside a region | Replica is promoted. The app reads PostgreSQL during the gap | Under 1 minute |
| Application error | Redirect to the error page | Immediate |

The cache is never a blocker: a cache error, a timeout or a cold cache sends the
read to PostgreSQL.

### 9.2 One zone failure: check the result

```bash
# Live color, images and maintenance mode of both regions
sh scripts/bluegreen.sh status

# Only on EKS: two colors up, 4+ pods each
aws eks update-kubeconfig --region eu-west-1 --name webapp-prod-primary
kubectl -n webapp get deployments,hpa,targetgroupbindings.elbv2.k8s.aws

# Only on ECS: two colors up, 4+ tasks per service
aws ecs describe-services --region eu-west-1 --cluster webapp-prod-primary \
  --services webapp-prod-primary-blue webapp-prod-primary-green \
  --query 'services[].{name:serviceName,desired:desiredCount,running:runningCount}'

# Aurora: writer and reader in the cluster
aws rds describe-db-clusters --region eu-west-1 \
  --db-cluster-identifier webapp-prod-primary \
  --query 'DBClusters[0].{Status:Status,Members:DBClusterMembers[].DBInstanceIdentifier}'

# Redis: nodes and their zones
aws elasticache describe-replication-groups --region eu-west-1 \
  --replication-group-id webapp-prod-primary-redis \
  --query 'ReplicationGroups[0].{Status:Status,Nodes:NodeGroups[0].NodeGroupMembers}'
```

No action is needed if the running count is at or above the minimum.

### 9.3 Whole primary region failure

What stays up by itself: CloudFront, the region 2 ALB with its WAF and
certificate, its containers, its Redis cache, and **reads** from the region 2
Aurora copy.

What stops: **writes**, until you promote region 2. AWS does not do this by
itself.

1. Run the pipeline `PIPELINE=db-promote` and start the manual job `db:failover`.
   Or, from a terminal:

   ```bash
   sh scripts/db-failover.sh status
   sh scripts/db-failover.sh promote
   ```

2. Check the site: `curl -sS https://www.example.com/api/info`

`promote` calls the surviving region and accepts data loss: writes from the last
moments (normally below one second) that did not reach region 2 are gone. Use it
only for a real failure.

The global writer endpoint moves by itself. **No DNS change, Terraform run or
container restart is needed.**

To deploy or to use the maintenance page while region 1 is down, work on region
2 only. Set these two variables for the pipeline (or in the terminal):

```bash
REGION_KEYS=secondary
AWS_DEFAULT_REGION=us-west-2
```

With them, `PIPELINE=maintenance` and `PIPELINE=rollback` work. `PIPELINE=app` does
not, because `app:build` pushes to the ECR of both regions. To release an image
that is already in region 2, use a terminal:

```bash
export REGION_KEYS=secondary AWS_DEFAULT_REGION=us-west-2 DOMAIN_NAME=www.example.com
IMAGE_TAG=<short commit SHA> sh scripts/bluegreen.sh deploy
IMAGE_TAG=<short commit SHA> sh scripts/bluegreen.sh switch
```

`iac:apply` does not work until region 1 is back.

### 9.4 Planned move of the writer

Run `PIPELINE=db-switchover` and start the manual job `db:failover`, or `sh scripts/db-failover.sh switchover`. This
moves the writer without data loss. Both regions must be healthy. Run it during
low traffic.

### 9.5 After the old primary region comes back

1. AWS adds the old cluster to the global database again as a read-only member.
   Wait until `sh scripts/db-failover.sh status` shows both clusters.
2. Run `sh scripts/bluegreen.sh status`. If you deployed to region 2 only,
   deploy and switch the same image tag for both regions.
3. Optional: run `PIPELINE=db-switchover` to put the writer back. The script
   always moves the writer to the other region.
4. Before the next `iac:apply`, read the plan with care. It must not replace an
   Aurora cluster.

The hourly AWS Backup plan reads the region 1 cluster. While the writer is in
region 2, rely on the Aurora automatic backups there (35 days, point in time).

### 9.6 Restore from a backup

```bash
# List the hourly backups in the secondary vault
aws backup list-recovery-points-by-backup-vault --region us-west-2 \
  --backup-vault-name webapp-prod-secondary-vault --max-results 20

# Restore into a new Aurora cluster, then point the app at it
aws backup start-restore-job --region us-west-2 \
  --recovery-point-arn <recovery-point-arn> \
  --iam-role-arn arn:aws:iam::<account>:role/webapp-prod-backup \
  --metadata '{"DBClusterIdentifier":"webapp-prod-restore","Engine":"aurora-postgresql","Port":"5432"}'
```

Backups run every hour with a copy to region 2, kept 7 days. Daily backups are
kept 35 days in region 1. Aurora automatic backups also run with a 35 day
retention.

### 9.7 Resiliency summary

| Part | Zone failure | Region 1 failure |
| --- | --- | --- |
| CloudFront | No effect | Automatic failover to region 2 |
| ALB + WAF | No effect (2 zones) | Region 2 takes over |
| ECS or EKS | Containers replaced in the other zone | Region 2 keeps its containers, CPU scaling adds more |
| Redis | Replica promoted | Region 2 has its own cache |
| Aurora | 2 instances, one per zone | Reads go on. Writes need `db-promote` |
| Database secret | No effect | Region 2 has its own copy |
| Certificates | No effect | Separate ACM certificate in each region |
| Container images | No effect | Separate ECR repository in each region |
| Backups | No effect | Hourly copy to the region 2 vault |

---

## 10. Cache (Redis)

`iac/modules/elasticache` builds one Redis replication group per region:

- 1 primary node plus `cache_replica_count` replicas (default 1) in two zones.
- Automatic failover and Multi-AZ.
- TLS in transit, encryption at rest.
- Private subnets only, port 6379 open to the VPC CIDR.

### How to use the cache in code

```js
const result = await cache.getOrSet(`user:${id}`, 60, async () => {
  const { rows } = await db.read('SELECT * FROM users WHERE id = $1', [id]);
  return rows[0];
});
// result.value is the data, result.cache is HIT, MISS or BYPASS
```

| Endpoint | Result |
| --- | --- |
| `/api/info` | Cached PostgreSQL query, header `X-Cache: HIT`, `MISS` or `BYPASS` |
| `/api/cache` | State of the cache: connected, hits, misses, errors |
| `/health` | Always live, never cached, used by the ALB |

### Rules

- Never cache writes. Use `db.write()`, then let the key expire.
- Keep the time to live short for data that changes often.
- The cache is per region. A failover starts with a cold cache, which is safe.
- If Redis is down, the site keeps working (`BYPASS`).

The client does not verify the ElastiCache certificate by default. Set
`REDIS_TLS_VERIFY=true` if you want verification, and test it first.

---

## 11. Scaling

- `TF_VAR_ecs_min_tasks` (default 4) and `TF_VAR_ecs_max_tasks` (default 12) set
  the floor and the ceiling per color per region. Terraform rejects a minimum
  below 4.
- Average CPU (default 60%) scales between those values: target tracking on ECS,
  a HorizontalPodAutoscaler on EKS. EKS Auto Mode adds and removes nodes by
  itself.
- `TF_VAR_ecs_task_cpu` and `TF_VAR_ecs_task_memory` set the size.
- The values are for ECS and EKS. Section 4.4 shows when a change needs a
  release.
- Load doubles in the surviving region after a failover. CPU scaling adds
  containers up to `ecs_max_tasks`.

---

## 12. Database notes

- **Endpoints.** `DB_READER_HOST` is the reader of the local region.
  `DB_WRITER_HOST` is the global writer endpoint. The two VPCs are peered, so
  both regions reach the writer. Their CIDR blocks must not overlap.
- **Password.** RDS cannot manage the password of a cluster in a global
  database, so Terraform creates the secret and copies it to region 2. It uses
  ephemeral values and write-only arguments: the password is not in the state
  or the plan. The containers get it as `DB_USER` and `DB_PASSWORD`: from ECS, or
  from a Kubernetes Secret on EKS.
- **New password.** Raise `db_master_password_version`, apply, then release a new
  commit at once (see "Bring new container settings to the website" in section
  4.4). Until `deploy:switch`, the live containers have the old password. Their
  new database connections fail, and requests that need the database show the
  error page. Do it during low traffic, and use maintenance mode if you can.
- **TLS.** The app verifies the Aurora certificate with the CA bundle in the
  image. `db.write()` has no caller in the demo. Test it against the global
  writer endpoint before you depend on it.
- **Synchronous commit.** `synchronous_commit = on` in both regions: every
  commit is durable in the storage of the writer region, in three zones. Aurora
  copies to region 2 in the background, normally in less than one second. AWS
  has no strict two-region synchronous commit for Aurora. The alarm
  `AuroraGlobalDBReplicationLag` warns above 2 seconds. It has no notification
  target yet: add an SNS topic if you want a message.

---

## 13. Cost warning

Both colors run 4 containers in both regions: 16 at the floor, plus the
maintenance page. On ECS you pay for Fargate tasks. On EKS you pay for two
clusters, the EC2 nodes and the Auto Mode fee. Add two ALBs, two NAT gateways per
region, 4 Aurora instances, 4 Redis nodes, CloudFront, S3, traffic over the VPC
peering and backups.

To lower the bill:

- Set `nat_gateway_count = 1`. You accept that a zone failure stops egress.
- Lower `ecs_max_tasks`.
- Use a smaller `cache_node_type` for development.

---

## 14. Troubleshooting

| Symptom | Check |
| --- | --- |
| No jobs in a manual pipeline | Choose a `PIPELINE` value other than `auto`, on `main` |
| `iac:plan`: "choose the platform first" | Start `PIPELINE=iac` with `COMPUTE_PLATFORM=ecs` or `eks`. See section 4.6 |
| `iac:plan`: "the website runs on ..." | You chose the other platform. Use `keep`, or read "Change the platform later" |
| "the regions have different platforms" | An `iac:apply` did not finish. Run `PIPELINE=iac` again with the platform that you want. It may need `CONFIRM_PLATFORM_CHANGE=yes` |
| EKS: `kubectl` or a job gets "Unauthorized" | Another role created the cluster. Add yours to `eks_admin_role_arns` |
| EKS: pods stay in `Pending` | `kubectl -n webapp describe pod <pod>`, and the EC2 quota of the account |
| Pipeline fails in `assume-role` | OIDC provider trust, `AWS_ROLE_ARN`, is `main` protected? |
| `iac:apply`: saved plan is stale | Start a new pipeline with `PIPELINE=iac` and `COMPUTE_PLATFORM=keep` |
| `iac:apply`: expired token | Raise `AWS_ROLE_DURATION_SECONDS` and the session limit of the role, then run it again |
| Deploy: "is already live", but you changed settings | Release a new commit, see section 4.4 |
| Deploy on EKS: "cannot download kubectl" or a Helm error | The runner must reach `dl.k8s.io` and `aws.github.io` |
| Deploy: "is not in ECR" | Did `app:build` push to both regions? |
| Deploy on ECS: "ECS rolled ... back" | The image does not become healthy. Logs: `/ecs/<stack>-<color>` |
| Deploy on EKS: "did not become healthy" | The job log shows the pods and events. Logs: `/aws/containerinsights/<stack>/application` |
| Deploy: every attempt is a timeout | The runner uses several addresses. Set `RUNNER_CIDR` or `alb_allowed_cidrs` |
| Switch: "standby runs ..., not ..." | A newer pipeline replaced the image. Use its `deploy:switch` job |
| Maintenance: "page does not answer" | Run `PIPELINE=maintenance-publish` once |
| POST gets a 403 error page | Only `/api/*` accepts writes at the edge |
| `/api/info` redirects to `/error?code=500` | Database problem: log group of the live color, `scripts/db-failover.sh status` |
| Slow reads, `X-Cache: BYPASS` | `/api/cache`, the Redis endpoint and its security group |
| Writes fail after a region failure | Did `db-promote` run? See section 9.3 |
| A runner address is left in `<stack>-alb-ci` | A job was killed. Remove the rule by hand |
