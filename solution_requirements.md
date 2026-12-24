# Solution Requirements

This document outlines the mandatory architectural, infrastructure, and CI/CD requirements for the Node.js web application solution on AWS.

---

## 1. Core Architecture & Hosting

### Compute & Scaling
* **Application:** Node.js website deployed on **AWS ECS**.
* **Multi-Region Setup:** Deployed across **2 separate AWS regions** for high availability.
* **Scaling:** 
  * Minimum of **4 ECS instances/tasks per region**. *(Note: Ensure minimum baseline accounts for the initial 2-region requirement).*
  * The IaC pipeline must support scaling out to additional instances as needed.

### Networking, Security & Edge
* **Load Balancing:** Connected via an **Application Load Balancer (ALB)** in each region.
* **Security:** Protected by **AWS WAF** (Web Application Firewall).
* **CDN:** Fronted by **Amazon CloudFront** (AWS native CDN).
* **SSL/TLS Certificates:** Certificates must be provisioned and baked directly into the Infrastructure as Code (IaC) pipeline.

### Data & Caching Layer
* **Database:** **PostgreSQL** configured with a **Primary and Secondary** setup across the 2 different regions.
  * **Replication:** Must support **synchronous commit** capability.
  * **Backups:** Automated **hourly backups** must be configured.
* **Caching:** A **Redis cache layer** deployed on top of the PostgreSQL setup to cache queries and frequently accessed data, improving database response times.

---

## 2. High Availability & Disaster Recovery
* **Regional Failover:** A failure of AWS services in one region (including Database, ECS, ALB, etc.) must not take the site offline; the website must continue running at **100% availability** from the surviving region.

---

## 3. Error Handling & Maintenance Mode

### Custom Error Handling
* **Status Code Logic:** Implement routing/error-handling logic such that any HTTP status code **other than `200`, `404`, or `401`** automatically redirects to a custom error page.

### Manual Maintenance Page
* **Hosting:** Static web app solution hosted on AWS (e.g., S3/CloudFront or static ALB fixed response).
* **Control Mechanism:** Managed at the **ALB level** via a dedicated, user-controllable pipeline.
  * **First run:** Switches traffic to the maintenance page.
  * **Rerun (Toggle):** Switches traffic back to the live website.

---

## 4. CI/CD Pipelines (GitLab CI)
All pipelines must be built to run in **GitLab CI**.

### 1. Infrastructure as Code (IaC) Pipeline
* Provisions all core AWS infrastructure (ECS, ALB, WAF, CloudFront, PostgreSQL, Redis, Certificates).
* Must include parameters/options to scale out ECS instances (minimum 4 per region).
* Must provision the Blue-Green deployment resources (Target Groups and ALB Listeners).

### 2. Application Deployment Pipeline
* **Trigger:** Builds and deploys from the GitLab `main` branch.
* **Strategy:** **Blue-Green deployment** using:
  * **Two Target Groups:** `Blue` (Live) and `Green` (Staging/Replacement).
  * **Two ALB Listeners:** Production Listener and Test Listener.

### 3. Maintenance Mode Pipeline
* A small, standalone pipeline to toggle the ALB between the live application and the static maintenance page during routine maintenance.