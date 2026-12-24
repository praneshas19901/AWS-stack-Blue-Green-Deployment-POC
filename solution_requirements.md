# Solution Requirements

This document outlines the mandatory architectural, infrastructure, and CI/CD requirements for the Node.js web application solution on AWS. Section 5 shows where each requirement is implemented, and section 6 lists the limits that need acceptance.

---

## 1. Core Architecture & Hosting

### Compute & Scaling
* **Application:** Node.js website deployed on **AWS ECS or AWS EKS**.
* **Platform switch:** The user chooses ECS **or** EKS before the IaC pipeline builds anything.
  * It is one switch for the whole installation. Mixing is not allowed: both regions, the website and the maintenance page always run on the same platform.
  * There is no silent default. Without a choice, the first IaC run must stop.
  * Later runs keep the chosen platform. A change needs an extra confirmation, because it takes the website down.
  * All other requirements in this document apply to both platforms.
* **Multi-Region Setup:** Deployed across **2 separate AWS regions** for high availability.
* **Scaling:**
  * Minimum of **4 containers (ECS tasks or EKS pods) per region** for the live color. The standby color has the same minimum, so a switch never lowers the capacity.
  * The IaC pipeline must support scaling out to additional containers as needed.

### Networking, Security & Edge
* **Load Balancing:** Connected via an **Application Load Balancer (ALB)** in each region.
* **Security:** Protected by **AWS WAF** (Web Application Firewall).
  * The ALBs must accept traffic only from CloudFront, health checks and approved networks, so that users cannot bypass the CDN.
* **CDN:** Fronted by **Amazon CloudFront** (AWS native CDN).
* **SSL/TLS Certificates:** Certificates must be provisioned and baked directly into the Infrastructure as Code (IaC) pipeline.

### Data & Caching Layer
* **Database:** **PostgreSQL** configured with a **Primary and Secondary** setup across the 2 different regions.
  * **Replication:** Must support **synchronous commit** capability (see section 6).
  * **Backups:** Automated **hourly backups** must be configured.
  * **Credentials:** The password must not be in code, CI variables or Terraform state, and must be available in both regions.
* **Caching:** A **Redis cache layer** deployed on top of the PostgreSQL setup to cache queries and frequently accessed data, improving database response times.

---

## 2. High Availability & Disaster Recovery
* **Regional Failover:** A failure of AWS services in one region (including Database, ECS or EKS, ALB, etc.) must not take the site offline; the website must continue running at **100% availability** from the surviving region (see section 6).
* **Operations during a failure:** Database promotion, deployment of an existing image and the maintenance switch must work from the surviving region, without the Terraform state.

---

## 3. Error Handling & Maintenance Mode

### Custom Error Handling
* **Status Code Logic:** Implement routing/error-handling logic such that any HTTP status code **other than `200`, `404`, or `401`** automatically redirects to a custom error page.
* The error page must also be shown when no region can answer.

### Manual Maintenance Page
* **Hosting:** Static web app solution hosted on AWS (e.g., S3/CloudFront or static ALB fixed response).
* **Control Mechanism:** Managed at the **ALB level** via a dedicated, user-controllable pipeline.
  * **First run:** Switches traffic to the maintenance page.
  * **Rerun (Toggle):** Switches traffic back to the live website.
* The page must answer on every path and must not be cached.

---

## 4. CI/CD Pipelines (GitLab CI)
All pipelines must be built to run in **GitLab CI**.

General rules:
* An infrastructure change reaches AWS only through the manual `iac:apply` job, which applies the reviewed plan.
* An infrastructure apply must not change the live color, the running images or the maintenance mode. The only exception is a confirmed change between ECS and EKS, which removes the running containers.
* A failed job can be retried without moving traffic in the wrong direction.

### 1. Infrastructure as Code (IaC) Pipeline
* Must offer the ECS or EKS switch (section 1) and show the chosen platform before the plan.
* Provisions all core AWS infrastructure (ECS or EKS, ALB, WAF, CloudFront, PostgreSQL, Redis, Certificates).
* Must include parameters/options to scale out the containers (minimum 4 per region).
* Must provision the Blue-Green deployment resources (Target Groups and ALB Listeners).

### 2. Application Deployment Pipeline
* **Trigger:** Builds and deploys from the GitLab `main` branch, to the platform that the IaC pipeline built.
* **Strategy:** **Blue-Green deployment** using:
  * **Two Target Groups:** `Blue` and `Green`. One is live, the other is the standby. The roles change with each release.
  * **Two ALB Listeners:** Production Listener and Test Listener.
* **Test before traffic:** The new image must pass a check of its version on the Test Listener in both regions before production traffic moves.
* **Rollback:** Returns to the release that was live before the last switch, also when a newer image is already on the standby.

### 3. Maintenance Mode Pipeline
* A small, standalone pipeline to toggle the ALB between the live application and the static maintenance page during routine maintenance. It must not depend on a build, a deployment or an apply, and it must work the same on ECS and EKS.

---

## 5. Implementation Status

"Implemented" means that the code is in this repository. The platform has not been deployed to an AWS account yet, so the last column shows what to confirm on the first deployment. Only the platform that you choose needs its checks.

| Requirement | Where | Status | Confirm on AWS |
| --- | --- | --- | --- |
| ECS or EKS switch, no mixing | `COMPUTE_PLATFORM`, `scripts/choose-platform.sh`, `iac/compute.tf` | Implemented | The plan shows only the chosen platform |
| ECS in 2 regions, 4+ tasks | `iac/modules/ecs-app`, `ecs_min_tasks` | Implemented | Running task count |
| EKS in 2 regions, 4+ pods | `iac/modules/eks-app`, `k8s/`, `ecs_min_tasks` | Implemented | Running pod count, pods healthy in the ALB |
| Scale out | `ecs_max_tasks`, CPU scaling on both platforms | Implemented | Load test |
| ALB and WAF per region | `iac/modules/alb-waf` | Implemented | WAF metrics in both regions |
| ALB closed for direct access | Security groups in `iac/modules/alb-waf` | Implemented | Requests from another network time out |
| CloudFront | `iac/modules/cdn` | Implemented | Failover of pages and of `/api/*` |
| Certificates in IaC | `iac/modules/acm` | Implemented | DNS validation |
| PostgreSQL primary and secondary | `iac/modules/aurora-global` | Implemented | Reads in region 2, writes from both regions |
| Synchronous commit | Aurora parameter groups | Partly, see section 6 | |
| Database credentials | Secrets Manager with a copy in region 2, write-only arguments | Implemented | The password is not in the state file |
| Hourly backups | AWS Backup plan, copy to region 2 | Implemented | A test restore |
| Redis cache | `iac/modules/elasticache`, `app/cache.js` | Implemented | `X-Cache: HIT` on `/api/info` |
| Regional failover | CloudFront, Route 53, `scripts/db-failover.sh`, `REGION_KEYS` | Partly, see section 6 | Failover exercise |
| Error page rule | `app/handler.js`, `iac/modules/cdn` | Implemented | WAF block shows the page |
| Maintenance page and toggle | `ci/maintenance-ci.yml`, `scripts/maintenance.sh` | Implemented | Toggle on and off |
| IaC pipeline | `ci/iac-ci.yml` | Implemented | First apply |
| Blue-green pipeline | `ci/app-deploy-ci.yml`, `scripts/bluegreen.sh` | Implemented | Deploy, switch, rollback |

### Checks done so far

| Check | Result |
| --- | --- |
| Pipeline files against the GitLab CI schema, YAML and shell linters | Passed |
| Terraform format, and arguments against the AWS provider definitions | Passed |
| Deploy, switch, bad image, rollback, maintenance and platform switch, on ECS and on EKS | Passed with an AWS emulator. `kubectl` and `helm` were mocked |
| Kubernetes objects against the 1.36 schema (not the target group bindings) | Passed |
| Database failover script | Passed with a mock |
| Application with PostgreSQL and Redis, and the unit tests | Passed |
| `terraform validate`, `terraform plan` and the image builds | **Not done yet.** The first pipeline run does them |
| A run on GitLab, AWS or a real EKS cluster | **Not done yet** |

---

## 6. Limits That Need Acceptance

The first two requirements cannot be met in full with the chosen AWS services. The requirement owner must accept the limit or change the design.

1. **Synchronous commit across regions.** Commits are synchronous inside the writer region (three availability zones). Aurora Global Database copies to the second region asynchronously, normally in less than one second. A sudden loss of the writer region can lose the last writes.
2. **100% availability.** No AWS service promises 100%. After the loss of region 1:
   * Pages and reads continue from region 2 after a failover of seconds (pages) to about 2 minutes (`/api/*`).
   * **Writes stop until a person runs the `db-promote` pipeline.** This is manual on purpose, because it can lose data.
3. **Change between ECS and EKS.** There is no mixing, so the old platform goes before the new one serves traffic. The website and the maintenance page are down from `iac:apply` until `deploy:switch`. Plan at least one hour. The first choice causes no such downtime.
4. **New database password.** Requests that need a new database connection fail from `iac:apply` until the next `deploy:switch`.
