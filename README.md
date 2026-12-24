# AWS blue-green website platform

This repository holds a Node.js website on AWS ECS in two regions. Terraform
builds the platform. GitLab CI runs three pipelines:

1. **Pipeline 1, infrastructure as code:** validate, plan, apply.
2. **Pipeline 2, application deploy:** build from `main`, deploy blue-green.
3. **Pipeline 3, maintenance page:** switch the ALB to a static page, and back.

---

## 1. Tech stack

| Layer | Technology | Why |
| --- | --- | --- |
| Infrastructure | Terraform 1.9.8, AWS provider `~> 5.60` | One state file, two AWS providers (region 1 and region 2) |
| CI/CD | GitLab CI, OIDC token, short lived AWS role | No long lived AWS keys in GitLab |
| Website | Node.js 20 (Alpine), no npm dependency | Small image, fast build, small attack surface |
| Compute | Amazon ECS on Fargate | No servers to patch, spread over zones |
| Scaling | Application Auto Scaling, target tracking on CPU | Keep 4+ tasks per region, scale up on load |
| Load balancer | Application Load Balancer (one per region) | Two listeners, two target groups, health checks |
| Firewall | AWS WAF v2, managed rule groups | One ACL at the ALB, one at the edge |
| CDN | Amazon CloudFront with origin failover | Caching, TLS, region failover on 5xx |
| Certificates | AWS Certificate Manager, DNS validation | Certificates created by Terraform, renewed by AWS |
| Database | Aurora PostgreSQL global database | Writer in region 1, read-only copy in region 2 |
| Cache | ElastiCache for Redis, Multi-AZ, TLS | Cache reads in front of PostgreSQL |
| Images | Amazon ECR in each region | Pull images near the tasks |
| Secrets | AWS Secrets Manager (RDS managed secret) | No database password in code or CI |
| Backups | AWS Backup, hourly with cross-region copy | Recovery point in both regions |
| DNS | Amazon Route 53 | ALB names, database writer name, CloudFront name |
| Logs | CloudWatch Logs and Container Insights | Find errors per color and per region |

---

## 2. Function of each element

| Element | Function |
| --- | --- |
| `app/server.js` | Starts the HTTP server and the Redis connection |
| `app/handler.js` | Routes, status rule (200/404/401 pass, all other statuses redirect to `/error`), cached `/api/info` |
| `app/cache.js` | Small Redis client: `getOrSet`, timeout, reconnect, cache statistics |
| `app/error.html` | Custom error page. It is triggered by the code, not by hand |
| `maintenance/index.html` | Static maintenance page. It is switched by hand |
| `iac/main.tf` | Wires all modules and creates the Route 53 names |
| `iac/modules/network` | VPC, 2 public plus 2 private subnets, 2 NAT gateways, route tables |
| `iac/modules/acm` | One certificate per ALB region and one in `us-east-1` for CloudFront |
| `iac/modules/alb-waf` | ALB, blue/green/maintenance target groups, listeners 443, 8443, 80, WAF |
| `iac/modules/ecs-app` | ECS cluster, one service per color, maintenance service, IAM, logs, autoscaling |
| `iac/modules/aurora-global` | Aurora global cluster, 2 instances per cluster, parameter groups, backups, lag alarm |
| `iac/modules/elasticache` | Redis replication group per region, subnet group, security group |
| `iac/modules/cdn` | CloudFront distribution, edge WAF, origin group with failover, error responses |
| `iac/modules/ecr` | Image repository per region with scan on push and 30-image lifecycle |
| `iac/modules/maintenance-page` | S3 bucket with static website hosting for the maintenance page |
| `scripts/assume-role.sh` | Exchanges the GitLab OIDC token for AWS credentials |
| `scripts/bluegreen.sh` | `deploy`, `switch`, `rollback` of the application |
| `scripts/maintenance.sh` | `toggle`, `on`, `off` of the maintenance page |
| `scripts/smoke-test.sh` | Waits until a URL answers with the expected color |
| `scripts/db-failover.sh` | `status`, `promote`, `switchover` for the Aurora global database |

### Traffic path

```
user
  -> Route 53 site record -> CloudFront + edge WAF
     -> origin-primary.<domain> -> ALB region 1 + WAF -> live color target group
        | on 500/502/503/504 CloudFront uses the second origin
     -> origin-secondary.<domain> -> ALB region 2 + WAF -> live color target group
  -> ECS Fargate task (blue or green) -> Redis cache -> Aurora writer (region 1)
                                                    -> Aurora reader (region 2)
```

### Application listeners

| Listener | Port | Sends traffic to |
| --- | --- | --- |
| Production | 443 | Live color, or the maintenance page when `maintenance_mode = true` |
| Test | 8443 | Standby color, for a smoke test before the switch |
| HTTP redirect | 80 | 301 redirect to 443 |

---

## 3. Repository layout

```
app/                 Node.js website, Dockerfile, cache, error page
maintenance/         static maintenance page and its Dockerfile
iac/                 Terraform root and modules
scripts/             CI helper scripts
ci/                  GitLab CI job definitions
.gitlab-ci.yml       includes the three pipelines
```

---

## 4. Setup (do this once)

### 4.1 Terraform state bucket and lock table

```bash
AWS_REGION=eu-west-1
BUCKET=my-terraform-state-123456789012

aws s3api create-bucket --bucket "$BUCKET" --region "$AWS_REGION" \
  --create-bucket-configuration LocationConstraint="$AWS_REGION"
aws s3api put-bucket-versioning --bucket "$BUCKET" \
  --versioning-configuration Status=Enabled
aws dynamodb create-table --table-name terraform-locks \
  --attribute-definitions AttributeName=LockID,AttributeType=S \
  --key-schema AttributeName=LockID,KeyType=HASH \
  --billing-mode PAY_PER_REQUEST --region "$AWS_REGION"
```

### 4.2 GitLab OIDC role in AWS

Create an IAM OIDC provider for `https://gitlab.com`, then a role that trusts it
and is limited to this project:

```json
{
  "Version": "2012-10-17",
  "Statement": [{
    "Effect": "Allow",
    "Principal": { "Federated": "arn:aws:iam::<account>:oidc-provider/gitlab.com" },
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {
      "StringEquals": { "gitlab.com:aud": "https://gitlab.com" },
      "StringLike": { "gitlab.com:sub": "project_path:<group>/<project>:*" }
    }
  }]
}
```

Attach `PowerUserAccess` for the first run, then tighten. The role also needs
`iam:*Role*` and `iam:*Policy*` for the ECS, Backup and task roles.

### 4.3 GitLab CI/CD variables

Set these in **Settings > CI/CD > Variables**.

| Variable | Example | Notes |
| --- | --- | --- |
| `AWS_ROLE_ARN` | `arn:aws:iam::123456789012:role/gitlab-deploy` | Mark as protected |
| `TF_STATE_BUCKET` | `my-terraform-state-123456789012` | Mark as protected |
| `TF_STATE_REGION` | `eu-west-1` | |
| `TF_STATE_LOCK_TABLE` | `terraform-locks` | |
| `TF_VAR_domain_name` | `www.example.com` | Must be in the Route 53 zone |
| `TF_VAR_hosted_zone_id` | `Z0123456789ABCDEFGHIJ` | |
| `TF_VAR_primary_region` | `eu-west-1` | Optional, this is the default |
| `TF_VAR_secondary_region` | `us-west-2` | Optional, this is the default |
| `PRIMARY_REGION` | `eu-west-1` | Used by the build jobs |
| `SECONDARY_REGION` | `us-west-2` | Used by the build jobs |
| `ECR_REPOSITORY` | `webapp-prod` | Must equal `${project}-${environment}` |

### 4.4 Terraform variables you may change

| Variable | Default | Effect |
| --- | --- | --- |
| `live_color` | `blue` | Color the production listener uses |
| `ecs_min_tasks` | `4` | Minimum tasks per color per region (rejects less than 4) |
| `ecs_max_tasks` | `12` | Maximum tasks per color per region |
| `ecs_task_cpu` / `ecs_task_memory` | `512` / `1024` | Fargate task size |
| `ecs_cpu_target_utilization` | `60` | CPU percent that starts scale out |
| `nat_gateway_count` | `2` | NAT gateways per region, one per zone |
| `db_instance_class` | `db.r6g.large` | Aurora size |
| `db_instance_count` | `2` | Instances per cluster, one per zone |
| `db_backup_retention_days` | `35` | Aurora automatic backups |
| `cache_node_type` | `cache.r7g.large` | Redis node size |
| `cache_replica_count` | `1` | Redis replicas next to the primary |
| `cache_ttl_seconds` | `30` | Default cache time to live |
| `maintenance_mode` | `false` | ALB switch for the maintenance page. Change it with pipeline 3 only |
| `maintenance_image_tag` | `maintenance` | Image of the maintenance page |
| `db_writer_endpoint_override` | empty | Set by `db-failover.sh` after a promotion |
| `log_retention_days` | `30` | CloudWatch Logs retention |

### 4.5 First run

1. Run pipeline 1 on `main`. `iac:validate` and `iac:plan` start at once.
2. Start `iac:apply`. It creates everything. The color services use the
   placeholder image tag `bootstrap`, so they stay unhealthy.
3. Run pipeline 2. `app:build` pushes the real image, `deploy:standby` puts it
   on the standby color and tests it.
4. Start `deploy:switch`. Then wait a few minutes for CloudFront and DNS.
5. Run `maintenance:publish` one time, so the maintenance page image exists.

---

## 5. Pipeline 1: infrastructure as code

File: `ci/iac-ci.yml`. Stages: `validate`, `plan`, `infra`.

| Job | When it runs | What it does |
| --- | --- | --- |
| `iac:validate` | Merge request or branch that changes `iac/`, `scripts/`, `ci/iac-ci.yml`; always on `main` | `terraform fmt -check`, `init -backend=false`, `validate` |
| `iac:plan` | Same rules as validate | Plan with the remote state, saved as `iac/plan.tfplan` for 7 days |
| `iac:apply` | Manual, `main` only | Applies the plan. Keeps the current maintenance mode, page image and `db.<domain>` target |
| `db:failover` | Manual, `main` only | Promotes the secondary region to writer. See section 9 |

### How to operate

1. Change files in `iac/`. Open a merge request.
2. Wait for `iac:validate` and `iac:plan`. Read the plan output.
3. Merge. On `main`, start `iac:apply` by hand.
4. Read the job log. If it fails, the state is safe: Terraform stops at the
   failed resource.

`iac:apply` never changes the live color, the maintenance switch or the database
writer name. Pipeline 2 and pipeline 3 own those.

### Useful Terraform outputs

```bash
terraform -chdir=iac output site_url                  # public website
terraform -chdir=iac output -json prod_listener_urls  # ALB production URL per region
terraform -chdir=iac output -json test_listener_urls  # ALB test URL per region
terraform -chdir=iac output live_color                # blue or green
terraform -chdir=iac output -json cache_endpoints     # Redis per region
terraform -chdir=iac output -json database_endpoints  # Aurora endpoints
terraform -chdir=iac output db_writer_endpoint        # host behind db.<domain>
terraform -chdir=iac output maintenance_page_url      # S3 static website URL
terraform -chdir=iac output -json ecs_clusters        # cluster per region
terraform -chdir=iac output -json ecs_services        # service name per region and color
```

---

## 6. Pipeline 2: build and deploy (blue-green)

File: `ci/app-deploy-ci.yml`. Runs on `main` only.

| Job | When | What it does |
| --- | --- | --- |
| `app:build` | Automatic | Builds `app/`, pushes tag `<commit SHA>` to both regional ECR repos |
| `deploy:standby` | Automatic, after build | Deploys that tag to the standby color, waits until ECS is stable, runs a smoke test on the test listener |
| `deploy:switch` | Manual | Moves the production listener to the tested color |
| `deploy:rollback` | Manual | Moves the production listener back to the other color |

### How to operate a normal release

1. Merge to `main`.
2. Wait for `app:build` and `deploy:standby`. Both colors now run: the live
   color has the old image, the standby color has the new image.
3. Test the standby color by hand if you want:
   `https://<alb-dns>:8443/` from `output.test_listener_urls`.
4. Start `deploy:switch`. Traffic moves in seconds. Both colors stay warm.
5. To go back, start `deploy:rollback`. It moves the listener to the other
   color, which still has the previous image.

The image tags persist in Terraform state, so a later `iac:apply` does not
change the deployed images.

### From a terminal

```bash
export TF_STATE_BUCKET=... TF_STATE_REGION=... TF_STATE_LOCK_TABLE=...
IMAGE_TAG=<commit SHA> ./scripts/bluegreen.sh deploy
./scripts/bluegreen.sh switch
./scripts/bluegreen.sh rollback
```

---

## 7. Pipeline 3: maintenance page (manual switch)

File: `ci/maintenance-ci.yml`.

| Job | When | What it does |
| --- | --- | --- |
| `maintenance:publish` | Manual | Builds `maintenance/`, pushes `:maintenance-<SHA>` and `:maintenance` to both ECR repos |
| `maintenance:toggle` | Manual | Flips `maintenance_mode`, applies, waits for both maintenance services, then checks both production listeners |

### How to operate

1. **Before maintenance:** run `maintenance:toggle`. The production listener of
   each ALB forwards to the maintenance target group. Blue, green, autoscaling
   and CloudFront do not change.
2. **After maintenance:** run `maintenance:toggle` again. The production
   listener goes back to the live color.
3. **To change the page text:** edit `maintenance/index.html`, then run
   `maintenance:publish` and `maintenance:toggle` (twice: on, then off).

`scripts/maintenance.sh on` and `scripts/maintenance.sh off` do the same from a
terminal and do not depend on the current mode.

The page exists twice on purpose:

- S3 static website (`output.maintenance_page_url`), a user-editable copy
  uploaded by Terraform.
- A small nginx image served by one always-warm ECS task per region. An ALB
  cannot send traffic to an S3 website endpoint, so the ALB uses this task.

A normal `iac:apply`, `deploy:standby`, `deploy:switch` or `db:failover` keeps
the current mode, so it does not switch the page off.

---

## 8. Error page and status rule

The error page is separate from the maintenance page. It starts by itself.

| Condition | Result |
| --- | --- |
| Status 200, 404 or 401 | Sent to the user unchanged |
| Any other status from the app | `302` redirect to `/error?code=<status>` |
| 403, 500, 502, 503 or 504 from the edge or the origin | CloudFront shows `/error` with the same status |

- `app/handler.js` holds the rule. `/health` is not redirected, so the ALB
  health check keeps the real status.
- `/error` serves `app/error.html`. The page shows the code from `?code=`.
- `iac/modules/cdn` adds `custom_error_response` blocks for statuses that never
  reach the app (for example a WAF block).

---

## 9. Failover: what happens and what you do

### 9.1 Automatic, no action

| Event | What AWS does | Time |
| --- | --- | --- |
| ECS task stops or fails its health check | ECS starts a new task | About 1 to 2 minutes |
| One availability zone fails | ALB uses its nodes in the other zone; ECS replaces tasks in the other zone; Aurora promotes its instance in the other zone; Redis promotes its replica | About 1 to 5 minutes |
| One region returns 5xx to CloudFront | CloudFront sends the request to the other origin | Seconds to 30 seconds |
| Redis primary node fails inside a region | Replica is promoted. The app reads PostgreSQL during the gap | Under 1 minute |
| Application error | Redirect to the error page | Immediate |

The cache is never a blocker: a cache error, a timeout or a cold cache sends the
read to PostgreSQL.

### 9.2 One zone failure: check the result

```bash
# ECS: two colors up, 4+ tasks per service
aws ecs describe-services --region eu-west-1 --cluster webapp-prod-primary \
  --services webapp-prod-primary-blue webapp-prod-primary-green \
  --query 'services[].{name:serviceName,desired:desiredCount,running:runningCount}'

# ALB targets: both target groups healthy
aws elbv2 describe-target-health --region eu-west-1 \
  --target-group-arn <blue-or-green-target-group-arn>

# Aurora: writer and reader in the cluster
aws rds describe-db-clusters --region eu-west-1 \
  --db-cluster-identifier webapp-prod-primary \
  --query 'DBClusters[0].{Status:Status,Members:DBClusterMembers[].DBInstanceIdentifier}'

# Redis: nodes and their zones
aws elasticache describe-replication-groups --region eu-west-1 \
  --replication-group-id webapp-prod-primary-redis \
  --query 'ReplicationGroups[0].{Status:Status,Nodes:NodeGroups[0].NodeGroupMembers}'
```

No action is needed if the running task count is at or above the minimum, both
target groups are healthy, and the writer is in the region that has capacity.

### 9.3 Whole primary region failure

What stays up by itself:

- CloudFront and the edge WAF.
- The region 2 ALB, its WAF, its certificate and its 4+ ECS tasks per color.
- The region 2 Redis cache.
- **Reads** from the region 2 Aurora copy.

What stops:

- **Writes.** The region 2 Aurora cluster is read-only until it is promoted.
  AWS does not promote a cross-region writer by itself with a stable endpoint,
  so this step is manual.

Run book:

```bash
# 1. Look at the current state
sh scripts/db-failover.sh status

# 2. Promote region 2 and move db.<domain> to the new writer
#    (GitLab: run the manual job db:failover)
sh scripts/db-failover.sh promote

# 3. Restart the region 2 services so they resolve the new writer
aws ecs update-service --region us-west-2 --cluster webapp-prod-secondary \
  --service webapp-prod-secondary-blue --force-new-deployment
aws ecs update-service --region us-west-2 --cluster webapp-prod-secondary \
  --service webapp-prod-secondary-green --force-new-deployment

# 4. Check the site
curl -sS https://www.example.com/health
```

`db-failover.sh promote` runs `aws rds failover-global-cluster`, waits for the
global cluster to settle, reads the new writer endpoint, and runs
`terraform apply -var db_writer_endpoint_override=<new writer>`. It keeps the
live color and the maintenance mode as they are.

### 9.4 Planned move of the writer (test or maintenance)

```bash
sh scripts/db-failover.sh switchover
```

This is the same flow as `promote`, but it uses
`aws rds switchover-global-cluster`, which moves the writer without data loss.
Run it during low traffic.

### 9.5 After the old primary region comes back

1. The old cluster returns as a read-only member of the global cluster.
2. Run pipeline 1: `iac:apply`. It rebuilds region 1 with the current settings.
3. Optional: run `sh scripts/db-failover.sh switchover` to put the writer back
   in the usual region. This moves `db.<domain>` again.
4. Run pipeline 2 if you changed the application during the incident.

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

Backups run every hour with a copy to region 2. Daily backups are kept 35 days.
Aurora automatic backups also run with a 35 day retention.

### 9.7 Resiliency summary

| Part | Zone failure | Region 1 failure |
| --- | --- | --- |
| CloudFront | No effect | Automatic failover to region 2 |
| ALB + WAF | No effect (2 zones) | Region 2 takes over |
| ECS | Tasks replaced in the other zone | Region 2 keeps its tasks, CPU scaling adds more |
| Redis | Replica promoted | Region 2 has its own cache |
| Aurora | 2 instances, one per zone | Manual promotion with `db:failover` |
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

Each ECS task gets `REDIS_HOST` (local region), `REDIS_PORT`, `REDIS_TLS=true`,
`REDIS_KEY_PREFIX` and `CACHE_TTL_SECONDS`.

### How to use the cache in code

```js
const result = await cache.getOrSet(`user:${id}`, 60, () => queryDatabase(id));
// result.value is the data, result.cache is HIT, MISS or BYPASS
```

Put this helper around every slow PostgreSQL read. The demo app uses it on
`/api/info`:

| Endpoint | Result |
| --- | --- |
| `/api/info` | Cached JSON, header `X-Cache: HIT`, `MISS` or `BYPASS` |
| `/api/cache` | State of the cache: connected, hits, misses, errors |
| `/health` | Always live, never cached, used by the ALB |

### Rules

- Never cache writes. Write to PostgreSQL, then delete the key.
- Keep the time to live short for data that changes often.
- The cache is per region. A failover starts with a cold cache, which is safe.
- If Redis is down, the site keeps working. Delete the cache only if you must.

The client does not verify the ElastiCache certificate by default, because the
tasks do not have the AWS CA bundle. Set `REDIS_TLS_VERIFY=true` and add the
bundle to the image if you want verification.

---

## 11. Scaling

- `TF_VAR_ecs_min_tasks` (default 4) and `TF_VAR_ecs_max_tasks` (default 12) set
  the floor and the ceiling per color per region. Terraform rejects a minimum
  below 4.
- Target tracking on average CPU (default 60%) scales between those values.
- `TF_VAR_ecs_task_cpu` and `TF_VAR_ecs_task_memory` set the task size.
- Load doubles in the surviving region after a failover. CPU scaling adds tasks
  up to `ecs_max_tasks`.

---

## 12. Database notes

- `synchronous_commit = on` on both instance parameter groups: every commit
  waits for the local writer log.
- Aurora Global Database copies storage to region 2 in the background. AWS does
  not offer a strict two-region synchronous commit for Aurora or RDS. Expect a
  lag of milliseconds to about one second. The alarm
  `AuroraGlobalDBReplicationLag` warns above 2 seconds.
- Both regions write through the stable name `db.<domain>`, which points at the
  current writer. Region 2 reads through `db-secondary.<domain>`.
- The master password is created and kept in Secrets Manager. The ECS execution
  role can read it in its own region.
- The secondary cluster is read-only until you promote it.

---

## 13. Cost warning

Both colors run 4 tasks in both regions: 16 Fargate tasks at the floor. Add two
ALBs, two NAT gateways per region, 4 Aurora instances, 4 Redis nodes,
CloudFront, S3 and backups.

To lower the bill:

- Set `nat_gateway_count = 1`. You accept that a zone failure stops egress.
- Lower `ecs_max_tasks`.
- Use a smaller `cache_node_type` for development.
- Set `db_instance_count = 2` if you need zone failover; do not go lower in
  production.

---

## 14. Troubleshooting

| Symptom | Check |
| --- | --- |
| Pipeline fails in `assume-role` | OIDC provider trust, `AWS_ROLE_ARN`, `id_tokens` block |
| `iac:apply` fails on a resource | Read the first error in the job log. Fix, then rerun |
| `deploy:standby` fails the smoke test | CloudWatch logs `/ecs/<name>-<color>`, target health on the test target group |
| `deploy:switch` moved traffic but the old version shows | CloudFront cache. Check `X-Cache` or add a cache invalidation |
| Maintenance page does not show | `maintenance:publish` ran? Production listener tags show `Color=maintenance`? |
| 5xx from the app | Open `/error` rules. Check the redirect code in the `Location` header |
| Slow reads | `/api/cache` shows `BYPASS`? Check the Redis endpoint and security group |
| Aurora writes fail after a failover | Run `db-failover.sh status`. The `db.<domain>` record must point at the writer |
| DNS points at the wrong database | Run `iac:apply`; it keeps the current `db_writer_endpoint_override` |

---

## 15. What is not checked here

The Terraform passes `terraform fmt -check` and `terraform validate`, and the
scripts pass a syntax check. The stack was not applied to a real AWS account.
Plan-time and API-time details may need a small change on the first run, for
example:

- the Aurora engine version in your account,
- the `AuroraGlobalDBReplicationLag` metric dimensions,
- the ElastiCache node type and engine version in your region,
- CloudFront error responses and the ALB maintenance switch,
- the failover timing of your Aurora global cluster.
