# Requirements

This file holds the instructions that you supplied for this solution. The text
in the quote blocks is your text, copied without change. Each round adds to the
rounds before it.

## Round 1: blue-green in the IaC

> i have an additional requirement from the previous prompt , the deployment pipeline follows a blue-green strategy by using using two Target Groups (Blue = Live, Green = Staging/Replacement) and two ALB Listeners (Production listener + Test listener).
>
> make sure to implement this in the IAC pipeline as well.

## Round 2: the platform and the pipelines

> i need to build an IAC pipeline for a AWS solution:
> a node.js website which runs on AWS ECS - 2 instances in 2 different regions , connected by an ALB and WAF, it needs a CDN as well from AWS itself. It will need certificates baked in to IAC pipeline. It needs a postresql database solution with a primary and secondary setup in two different regions with a synchronous commit capability , along with a hourly backup.
>
> the iac pipeline should have the option of scaling out to more instances , minimum no. of instances is 4 for AWS ECS per region
>
> we need a second deplyment pipeline  as well, which performs build and deploy from a gitlab branch - main branch
>
> the deployment pipeline follows a blue-green strategy by using using two Target Groups (Blue = Live, Green = Staging/Replacement) and two ALB Listeners (Production listener + Test listener).
>
> make sure to implement this in the IAC pipeline as well.
>
> these pipelines should work in gitlab CI

## Round 3: maintenance page pipeline

> i also want a small additional pipeline to run , which will display a small maintenance page from a static web app solution from AWS, this switch should operate from the ALB level
> the maintenance page is user controllable and when someone runs this pipeline it switches to the maintenance page, when they rerun it- it will switch back to the live website

## Round 4: error page rule

> i need a logic such that any other status other than 200 or 404 or 401 should always redirect a special custom error page, and the maintenance page is something that i switch one manually during routine maintenance

## Round 5: resiliency and Redis cache

> now do a final resiliency check:
> AWS services in failure in one region should still keep the website running 100% , including database , ECS , ALB etc.
>
> i need a new redis cache layer added on top of the PostgreSQL setup to cache queries and other data to speed up DB response

## Round 6: documentation

> update the README.md file with all instructions to operate the pipelines, and add details of failover and the tech stack used and the function of each element

> create a new file called REQUIREMENTS.md with all the instructions that was supplied by me to create this solution

---

## Where each requirement is met

| Requirement | Where |
| --- | --- |
| Node.js website on AWS ECS | `app/`, `iac/modules/ecs-app` |
| 2 instances in 2 different regions | Region 1 `eu-west-1` and region 2 `us-west-2`, one ECS cluster in each |
| ALB and WAF | `iac/modules/alb-waf`, one ALB and one WAF per region |
| CDN from AWS | `iac/modules/cdn` (CloudFront, plus an edge WAF) |
| Certificates baked into the IaC | `iac/modules/acm`: one per ALB region, one in `us-east-1` for CloudFront |
| PostgreSQL primary and secondary in two regions | `iac/modules/aurora-global`: Aurora PostgreSQL global database |
| Synchronous commit | `synchronous_commit = on` on both parameter groups. Cross-region copy is storage based, see the README note |
| Hourly backup | `aws_backup_plan` rule `hourly` with a copy to the region 2 vault |
| Scale out, minimum 4 per region | `ecs_min_tasks = 4` with validation, `ecs_max_tasks = 12`, target tracking on CPU |
| Deployment pipeline from `main` | `ci/app-deploy-ci.yml`: `app:build`, `deploy:standby`, `deploy:switch`, `deploy:rollback` |
| Blue-green with two target groups and two listeners | `iac/modules/alb-waf`: `blue`, `green`, listener 443 (production), listener 8443 (test) |
| Pipelines work in GitLab CI | `.gitlab-ci.yml` with `ci/templates.yml`, `ci/iac-ci.yml`, `ci/app-deploy-ci.yml`, `ci/maintenance-ci.yml` |
| Maintenance page as a static web app, switch at the ALB | `maintenance/`, `iac/modules/maintenance-page` (S3 static website), maintenance target group on the production listener |
| Run the pipeline again to switch back | `scripts/maintenance.sh toggle` and the `maintenance:toggle` job |
| Status other than 200, 404, 401 shows a custom error page | `app/handler.js` redirect to `/error`, `app/error.html`, CloudFront `custom_error_response` |
| Maintenance page is a manual switch | `maintenance_mode` default `false`; only pipeline 3 changes it |
| Region failure keeps the site running | CloudFront failover, per-region ECS/ALB/WAF/ACM/ECR/Redis, Aurora promotion run book |
| Redis cache in front of PostgreSQL | `iac/modules/elasticache`, `app/cache.js` |
| Operation guide, failover, tech stack, function of each element | `README.md` |
