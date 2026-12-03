# Cheapest AWS hosting for on-demand container Examples

Research for [#3](https://github.com/oli-roboter/architecture-monorepo/issues/3) (map: [#1](https://github.com/oli-roboter/architecture-monorepo/issues/1)).

- **Pricing checked:** 2026-12-03.
- **Region assumed:** `us-east-1` (US East, N. Virginia), the cheapest common reference. `eu-central-1` (Frankfurt) figures are given where they were fetched; there, compute and storage cost about 10–20 % more.
- **Price sources:** AWS's own machine-readable price lists. These are the [AWS Price List bulk API](https://docs.aws.amazon.com/awsaccountbilling/latest/aboutv2/using-ppslong.html) offer files (`https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/<Service>/current/us-east-1/index.json`) and the JSON that the public pricing pages load (`b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/...`). They are linked as **[PL:Service]** below. The prose facts come from the official pricing pages and docs linked in each row.

## Recommendation

**Default: one EC2 instance per deployed Example, running the Example's own `compose.yaml` with Docker Compose.** Use a Graviton `t4g` instance, Spot by default with an on-demand fallback variable. Put it in a public subnet with one public IPv4 address. Use no NAT gateway and no load balancer. Pull images from a public registry (GHCR) or ECR.

- **Cost:** about **$0.02/h on Spot or $0.04/h on-demand** in `us-east-1`, all-in, for a typical system-level Example (several Services plus Postgres and a broker in about 3 GB RAM). That is roughly a third to a seventh of the Fargate equivalent. When torn down, it costs **$0**, apart from registry storage and the Terraform state bucket.
- **Parity:** this gives the strongest parity with local. The *same file* and the *same images* run in both places, so the cloud adds no second orchestration description per Example.
- **Teardown:** it makes automatic teardown simple ([#4](https://github.com/oli-roboter/architecture-monorepo/issues/4)). There is a single compute resource. An OS-level `shutdown` timer plus `instance_initiated_shutdown_behavior = "terminate"` gives a self-destruct backstop even if the laptop is gone.

**Exception: ECS on Fargate (with Fargate Spot where possible).** Use it only for Examples whose **Pattern is about the orchestrator itself**, such as independent scaling of Services, service discovery or rolling deploys. This follows the standing rule "managed cloud services only where the Pattern is about them". Otherwise its fixed costs (per-task public IPv4, ALB or NAT) dominate a short demo.

**Rejected:** App Runner, because it has been closed to new customers since 2026-04-30. Lightsail container services, because of weak Compose parity, a cost no lower than EC2, and only one public container.

## Reference workload used for the numbers

A system-level Example with **6 containers**: 4 Services + PostgreSQL + a message broker. That is about 3 GB RAM in total, idle-to-light demo load, and a 20 GB disk.

## Comparison: cost per demo hour (`us-east-1`)

| Option | Compute | Fixed / hidden costs while running | **≈ $/h total** | Idle after teardown |
|---|---|---|---|---|
| **EC2 `t4g.medium` (2 vCPU, 4 GiB), Spot, Docker Compose** | $0.0144 Spot (snapshot) | 1 public IPv4 $0.005; 20 GB gp3 $0.0022 | **≈ $0.022** | $0 |
| **EC2 `t4g.medium`, on-demand, Docker Compose** | $0.0336 | same as above | **≈ $0.041** | $0 |
| EC2 `t3.medium` (x86) on-demand, Docker Compose | $0.0416 | same as above | ≈ $0.049 | $0 |
| Lightsail *instance* 4 GB, Docker Compose | $0.03225 incl. public IPv4 | (bundle includes disk + transfer) | ≈ $0.032 | $0 if deleted |
| ECS Fargate, 6 tasks × 0.25 vCPU / 0.5 GB, x86, public subnets, **no ALB** | 6 × $0.01234 = $0.074 | 6 public IPv4 = $0.030; CloudWatch Logs $0.50/GB ingested | ≈ $0.104 | $0 |
| same, **Fargate Spot** (up to 70 % off compute) | ≥ $0.022 | same as above | ≈ $0.052+ | $0 |
| same, **ARM64** on-demand | 6 × $0.009875 = $0.059 | same as above | ≈ $0.089 | $0 |
| ECS Fargate x86 **+ internet-facing ALB** | $0.074 | 6 task IPv4 $0.030 + ALB $0.0225 + ≥1 LCU $0.008 + ALB IPv4 (≥2 AZ) $0.010 | **≈ $0.145** | $0 |
| ECS Fargate in private subnets + **NAT gateway** | $0.074 | NAT $0.045/h + $0.045/GB processed, plus ALB as above | ≈ $0.18+ | $0 |
| ECS Express Mode | Fargate, 1 vCPU / 2 GB default per service | shared ALB + Fargate costs (no Express surcharge) | ≥ Fargate + ALB | $0 |
| Lightsail container service, 1 × Large node (2 vCPU, 4 GB) | $0.1075 | HTTPS endpoint + 500 GB transfer included | ≈ $0.108 | $0 only if the service is **deleted** |
| App Runner | $0.064/vCPU-h + $0.007/GB-h | per Service; one container per service | n/a | **closed to new customers** |

How the rows were built:

- **Fargate per-task price.** x86 is 0.25 × $0.04048 + 0.5 × $0.004445 = $0.012343/h. ARM is 0.25 × $0.03238 + 0.5 × $0.00356 = $0.009875/h. [PL:AmazonECS]
- **EBS.** 20 GB × $0.08 / 730 h = $0.0022/h. [ebs.json](https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ebs.json)
- **Spot prices** are a single snapshot from the [Spot pricing page data](https://website.spot.ec2.aws.a2z.com/spot.js). They float, so treat them as indicative.

A **month of demos** (say 20 one-hour demos) costs about **$0.45 on EC2 Spot, $0.80 on EC2 on-demand, or $2.90 on Fargate with an ALB**. At these levels a forgotten environment matters more than the choice of platform. A forgotten EC2 on-demand box costs about $30/month; a forgotten Fargate + ALB stack costs about $105/month. This is why the teardown in [#4](https://github.com/oli-roboter/architecture-monorepo/issues/4) is the real cost control.

## Hidden fixed costs, one by one

| Item | Price (`us-east-1`) | Applies to | Source |
|---|---|---|---|
| Public IPv4 address | $0.005/h, in-use or idle, billed per second with a 60 s minimum | every EC2 instance with a public IP, **every Fargate task with `assignPublicIp`**, every ALB node | [VPC pricing](https://aws.amazon.com/vpc/pricing/); [PL:AmazonVPC](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonVPC/current/us-east-1/index.json) (`USE1-PublicIPv4:InUseAddress` 0.005); Fargate page: "You will also incur a charge for the public IPv4 addresses associated with your Amazon ECS Tasks" ([Fargate pricing](https://aws.amazon.com/fargate/pricing/)) |
| NAT gateway | $0.045/h + $0.045/GB processed (rate shown for US East (Ohio); the `us-east-1` row was not retrieved directly, so verify) | only if tasks or instances sit in private subnets | [VPC pricing](https://aws.amazon.com/vpc/pricing/) |
| Application Load Balancer | $0.0225/h + $0.008 per LCU-hour (partial hours count as full hours) | Fargate or ECS behind an ALB; ECS Express Mode | [PL:AWSELB](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSELB/current/us-east-1/index.json); [ELB pricing](https://aws.amazon.com/elasticloadbalancing/pricing/) |
| ECR private storage | $0.10/GB-month; transfer to EC2 or Fargate in the same Region is free; new accounts get 500 MB/month free for one year | the registry, if ECR is used | [PL:AmazonECR](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECR/current/us-east-1/index.json); [ECR pricing](https://aws.amazon.com/ecr/pricing/) |
| ECR Public | 50 GB/month storage always free; pulls to AWS compute carry no bandwidth charge | alternative registry | [ECR pricing](https://aws.amazon.com/ecr/pricing/) |
| GHCR (GitHub Container Registry) | free for public packages; "Container image storage and bandwidth for the Container registry is currently free" | alternative registry, which suits a public repo | [GitHub Packages billing](https://docs.github.com/en/billing/concepts/product-billing/github-packages) |
| CloudWatch Logs | $0.50/GB ingested (Standard), $0.03/GB-month stored | Fargate with the `awslogs` driver (effectively required to see logs); optional on EC2, where `docker compose logs` over SSM is enough | [PL:AmazonCloudWatch](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonCloudWatch/current/us-east-1/index.json); [CloudWatch pricing](https://aws.amazon.com/cloudwatch/pricing/) |
| EBS gp3 | $0.08/GB-month (Frankfurt $0.0952), billed per second with a 60 s minimum; 3,000 IOPS / 125 MB/s included | EC2 root volume | [ebs.json](https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ebs.json); [EBS pricing](https://aws.amazon.com/ebs/pricing/) |
| Fargate ephemeral storage | the first 20 GB per task is included | Fargate | [Fargate pricing](https://aws.amazon.com/fargate/pricing/) |

## Option details

### 1. EC2 + Docker Compose (recommended default)

- **Price.** `t4g.small` costs $0.0168/h, `t4g.medium` $0.0336/h, `t4g.large` $0.0672/h, `t3.medium` $0.0416/h. Frankfurt: `t4g.medium` $0.0384/h. ([EC2 on-demand pricing](https://aws.amazon.com/ec2/pricing/on-demand/), data: [us-east-1 JSON](https://b0.p.awsstatic.com/pricing/2.0/meteredUnitMaps/ec2/USD/current/ec2-ondemand-without-sec-sel/US%20East%20(N.%20Virginia)/Linux/index.json), published 2026-12-01.) Spot snapshot: `t4g.medium` $0.0144/h in `us-east-1` and $0.0133/h in `eu-central-1` ([Spot data](https://website.spot.ec2.aws.a2z.com/spot.js)).
- **Billing granularity.** Linux is billed "by the hour or second (minimum of 60 seconds)" ([EC2 on-demand pricing](https://aws.amazon.com/ec2/pricing/on-demand/)). A 1-hour demo costs exactly 1 hour.
- **Terraform.** `aws_instance` supports `instance_market_options` for Spot. The default interruption behaviour is `terminate` and the default request type is `one-time`. It also supports `instance_initiated_shutdown_behavior`, which defaults to `stop` for EBS-backed instances; set it to `terminate` so an in-guest `shutdown` deletes the instance ([Terraform `aws_instance`](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/instance)). Bootstrap goes through `user_data`: install Docker, then pull images and `docker compose up -d`. The whole stack is a minimal VPC with 1 public subnet and an internet gateway, a security group, an instance profile (for ECR pulls and SSM) and the instance. These are all quick-to-create, free-at-rest resources.
- **Multi-Service.** All Services, the database and the broker are containers on one host's Compose network, exactly as they are locally. The database is a container with ephemeral data, which is acceptable for demos and keeps the "same images" rule.
- **Parity.** The highest of all options: the identical `compose.yaml`, plus a cloud override file only where needed (e.g. image tags, a public port).
- **Caveats:**
  - **Spot.** It can be interrupted with a 2-minute notice, and capacity can be unavailable. Keep an `on_demand = true` switch.
  - **Architecture.** `t4g` is ARM64, so images must be built for `linux/arm64` (or multi-arch). That is native on Apple-silicon laptops. On x86 CI, use `docker buildx` multi-platform builds, or use `t3` instead.
  - **Burstable CPU.** `t` instances use CPU credits. That is fine for demos, but sustained load tests would need `m7g`/`c7g` (on-demand $0.0816 / $0.0725 per hour).
  - **Single host.** It cannot honestly demonstrate cross-host scaling or failure. That is the trigger for the Fargate exception.

### 2. ECS on Fargate / Fargate Spot (exception for orchestrator-centric Patterns)

- **Price.** x86 costs $0.04048 per vCPU-h and $0.004445 per GB-h; ARM costs $0.03238 and $0.00356 ([PL:AmazonECS](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonECS/current/us-east-1/index.json), published 2026-11-25). Frankfurt x86 costs $0.04656 and $0.00511. Billing is "per second with a 1-minute minimum". The smallest task is 0.25 vCPU / 0.5 GB. Fargate Spot is "up to a 70% discount" ([Fargate pricing](https://aws.amazon.com/fargate/pricing/)).
- **Fargate Spot behaviour.** It gives a 2-minute warning via SIGTERM and an EventBridge event. "Fargate doesn't replace Spot capacity with on-demand capacity", and "a service with only one task is interrupted until capacity is available" ([ECS docs: Fargate capacity providers](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/fargate-capacity-providers.html)).
- **Hidden costs.** Every task needs a route to pull images. That means either a public IPv4 per task ($0.005/h each) or private subnets plus a NAT gateway ($0.045/h) or VPC endpoints. A stable entry point usually means an ALB (about $0.04/h with LCU and its IPv4 addresses). Logs go to CloudWatch.
- **Terraform.** Use `aws_ecs_cluster`, `aws_ecs_task_definition`, and `aws_ecs_service` with `capacity_provider_strategy` (`FARGATE` / `FARGATE_SPOT`) ([Terraform `aws_ecs_service`](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_service)). Service-to-service discovery needs Service Connect or Cloud Map.
- **Parity.** Lower. Each Example needs a *second* description of its topology (task definitions) next to `compose.yaml`, which can drift. The images are the same; the wiring is not.

### 3. ECS Express Mode (successor AWS suggests for App Runner)

- **What it is.** "a Fargate-based ECS service with a unique accessible URL, load balancer with SSL/TLS, auto scaling policies, monitoring, and networking components". There is "no additional charge"; you pay for Fargate, the ALB, CloudWatch and data transfer. It "Shares Application Load Balancers across multiple Express Mode services" ([ECS Express Mode docs](https://docs.aws.amazon.com/AmazonECS/latest/developerguide/express-service-overview.html)).
- **Terraform.** `aws_ecs_express_gateway_service` takes one `primary_container`. Defaults are `cpu` 1024 and `memory` 2048, and `cpu_architecture` can be `X86_64` or `ARM64`. Deleting it removes the "load balancers, target groups, etc." it created ([Terraform `aws_ecs_express_gateway_service`](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/ecs_express_gateway_service)).
- **Verdict.** It is aimed at stateless HTTP web apps and APIs, with one container per service. It is fine for exposing a single Service quickly. It is not cheaper than plain Fargate, and it is a poor fit for a database or broker.

### 4. Lightsail

**Container service:**

- **Price.** Nano $7, Micro $10, Small $15, Medium $40, Large $80 and XLarge $160 per node per month ([Lightsail pricing](https://aws.amazon.com/lightsail/pricing/)). The hourly rates are Medium $0.0538/h and Large $0.1075/h ([PL:AmazonLightsail](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonLightsail/current/us-east-1/index.json)).
- **Billing.** "You are charged for your container service whether it's enabled or disabled … You must delete your container service to stop being charged".
- **Limits.** A deployment can have up to 10 container entries, and "Only one container in a deployment can be made publicly accessible". The public endpoint is HTTPS-only. Containers reach each other via `<service>.service.local:<port>`. Images come from a public registry or are pushed to the service ([Lightsail container services docs](https://docs.aws.amazon.com/lightsail/latest/userguide/amazon-lightsail-container-services.html)).
- **Terraform.** The `aws_lightsail_container_service_deployment_version` resource "Terraform cannot destroy". Deleting the service is what stops cost ([Terraform resource](https://registry.terraform.io/providers/hashicorp/aws/latest/docs/resources/lightsail_container_service_deployment_version)).
- **Verdict.** It costs more than EC2 for the same RAM, its Compose parity is weak, and its HTTPS URL is the one perk.

**Instance** (a VM, which could run Docker Compose like option 1):

- **Price.** The 4 GB bundle costs $0.03225/h including public IPv4; the 2 GB bundle $0.01612/h ([PL:AmazonLightsail](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AmazonLightsail/current/us-east-1/index.json)).
- **Verdict.** It is a credible near-tie with EC2 on-demand, but it has no Spot option. It is also a separate product with its own networking and IAM model rather than the standard VPC/EC2 one. This was not investigated further.

### 5. App Runner (excluded)

- **Price.** $0.064/vCPU-h and $0.007/GB-h. Paused or idle provisioned instances bill for memory ([App Runner pricing](https://aws.amazon.com/apprunner/pricing/); [PL:AWSAppRunner](https://pricing.us-east-1.amazonaws.com/offers/v1.0/aws/AWSAppRunner/current/us-east-1/index.json)).
- **Availability.** AWS states App Runner is no longer open to new customers starting 2026-04-30. Existing customers continue, there will be no new features, and the recommended migration path is ECS Express Mode ([App Runner availability change](https://docs.aws.amazon.com/apprunner/latest/dg/apprunner-availability-change.html)).

## Qualitative comparison

| | EC2 + Compose | Fargate (+Spot) | Express Mode | Lightsail containers |
|---|---|---|---|---|
| Same `compose.yaml` locally and in the cloud | **yes** | no (task definitions) | no | no |
| Multi-Service + DB + broker | yes, one host | yes, one task each | awkward (HTTP-first) | yes, ≤10 containers on one node size |
| Terraform | mature (`aws_instance`) | mature | new resource | deployment version not destroyable |
| Hidden fixed costs | 1 IPv4 | IPv4 per task, ALB or NAT, logs | ALB, IPv4, logs | none extra, but billed until deleted |
| Self-teardown backstop without the laptop | in-guest `shutdown` → terminate | needs a scheduler / Lambda | needs a scheduler / Lambda | needs a scheduler / Lambda |
| Shows real distributed behaviour | no (one host) | **yes** | partly | no |

The deploy and teardown times were **not measured or sourced**. Measure them in the throwaway first Example (map item "Checking the spec"). Expected order of magnitude: minutes for all options, with ALB and NAT creation the slowest parts.

## Open trade-offs for the human to decide

1. **Spot vs on-demand default.** Spot halves the cost (about $0.02 vs $0.04/h), but a demo can be interrupted with 2 minutes' notice. The absolute saving is cents per demo. The suggestion is Spot by default with a one-variable on-demand switch, or simply on-demand for predictability.
2. **ARM (Graviton) vs x86.** ARM is about 20 % cheaper on both EC2 and Fargate, but CI must build `linux/arm64` (multi-arch) images.
3. **Region.** `us-east-1` is cheapest. `eu-central-1` is about 15 % dearer but closer if the audience is in Europe.
4. **Registry.** GHCR public suits a public repo, is free, and is already next to CI. ECR private costs $0.10/GB-month but keeps pulls inside AWS and uses IAM instead of tokens. ECR Public is free up to 50 GB.
5. **Where the Fargate exception line sits.** Which Patterns (e.g. microservices scaling, saga with independent deploys) justify Fargate's extra cost and second topology description? This could be decided per Pattern in the catalogue ([#5](https://github.com/oli-roboter/architecture-monorepo/issues/5)).
6. **Entry point and HTTPS.** The cheapest setup is the instance's public IP or DNS name over HTTP. HTTPS with a nice URL needs either a reverse-proxy container (e.g. Caddy with Let's Encrypt, so no ALB) or an ALB with ACM. This belongs to the "URLs, domains and HTTPS" item.
7. **IPv6-only to drop the last IPv4 charge ($0.005/h).** It is possible in principle, but every image registry and client would have to support IPv6. This was not investigated, and is probably not worth it at about $0.12 per 24 h.

## Newly surfaced questions

- Does the Example contract need a **cloud override file** convention (e.g. `compose.aws.yaml`) for image tags, ports and the absence of bind mounts?
- **Multi-arch image builds** in CI, if Graviton is chosen. This affects the CI design item and [#2](https://github.com/oli-roboter/architecture-monorepo/issues/2).
- Should the Terraform structure ([#8](https://github.com/oli-roboter/architecture-monorepo/issues/8)) provide **two deploy "targets"** (a Compose-on-EC2 module and an ECS module) that an Example opts into?
