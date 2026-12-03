# Research: automatic teardown of an Example after a time limit set by an environment variable

Ticket: [#4](https://github.com/oli-roboter/architecture-monorepo/issues/4) (child of map [#1](https://github.com/oli-roboter/architecture-monorepo/issues/1)).
Researched 2026-12-03 against AWS and HashiCorp primary documentation. Prices are list prices quoted from AWS pricing pages on that date.

## Question

How can an **Example** that was deployed on demand to AWS with Terraform (run from a laptop, remote state) **tear itself down** once a time limit has passed? The time limit comes from an **environment variable**. Teardown has to be reliable and cheap, and it has to work with the laptop closed.

## Recommendation (gist)

**When `terraform apply` runs, it creates a one-time EventBridge Scheduler schedule (`at(...)`) whose time is `deploy time + $TEARDOWN_AFTER`. When the schedule fires, it calls CodeBuild `StartBuild` directly as a universal target, with no Lambda in between. CodeBuild then runs `terraform destroy` against the same S3 remote state key the laptop used.** The CodeBuild project and its IAM role are deployed once, in a small shared "platform bootstrap" stack next to the state bucket. They cost nothing while idle.

Add a **safety net**:
1. A recurring "sweep" schedule re-runs destroy for any Example whose recorded expiry is in the past.
2. An EventBridge rule on CodeBuild `FAILED` sends an email through SNS.
3. An AWS Budgets alert acts as the last line of defence.

Tag-based reaping and instance self-termination are rejected as the primary mechanism. Both bypass Terraform state, and neither covers every kind of resource.

## How the environment variable reaches the deployed schedule

1. The developer sets, for example, `TEARDOWN_AFTER=2h`. The task runner exports it as `TF_VAR_teardown_after`, or the variable can simply be named so the env var already matches. Terraform reads any `TF_VAR_<name>` environment variable into the declared `variable "<name>"` and ignores env vars that match no declared variable ([Terraform: input variables, environment variables](https://developer.hashicorp.com/terraform/language/values/variables)).
2. The deploy time is pinned in state with `time_static` (hashicorp/time provider). It "keeps a locally sourced UTC timestamp stored in the Terraform state", which avoids the perpetual diff that `timestamp()` causes ([time_static docs](https://github.com/hashicorp/terraform-provider-time/blob/main/docs/resources/static.md)). Do not use `timestamp()` or `plantimestamp()` directly. `timestamp()` "will change every second" and causes a diff on every run ([timestamp](https://developer.hashicorp.com/terraform/language/functions/timestamp)), and `plantimestamp()` "changes during every plan operation" ([plantimestamp](https://developer.hashicorp.com/terraform/language/functions/plantimestamp)).
3. Expiry = `timeadd(time_static.deployed.rfc3339, var.teardown_after)`. `timeadd(timestamp, duration)` accepts durations such as `"10m"` ([timeadd](https://developer.hashicorp.com/terraform/language/functions/timeadd)).
4. Format it for Scheduler with `formatdate("YYYY-MM-DD'T'hh:mm:ss", local.expiry)` ([formatdate](https://developer.hashicorp.com/terraform/language/functions/formatdate)). Scheduler's one-time syntax is `at(yyyy-mm-ddThh:mm:ss)`, evaluated in UTC or in a given IANA time zone, and it fires with 60-second precision ([Scheduler schedule types](https://docs.aws.amazon.com/scheduler/latest/UserGuide/schedule-types.html)). The Terraform `aws_scheduler_schedule` resource's `schedule_expression_timezone` defaults to `UTC` ([provider docs](https://github.com/hashicorp/terraform-provider-aws/blob/main/website/docs/r/scheduler_schedule.html.markdown)).
5. The same expiry is also written to (a) a Terraform `output` (for the sweep) and (b) an `expires-at` tag on every resource through the provider's `default_tags`. `default_tags` applies to all resources that implement `tags`, **except `aws_autoscaling_group`** ([AWS provider docs](https://github.com/hashicorp/terraform-provider-aws/blob/main/website/docs/index.html.markdown)).

Sketch (illustrative, not tested):

```hcl
variable "teardown_after" { type = string }            # from TF_VAR_teardown_after
resource "time_static" "deployed" {}
locals { expiry = timeadd(time_static.deployed.rfc3339, var.teardown_after) }

resource "aws_scheduler_schedule" "teardown" {
  name                = "teardown-${var.example_name}"
  schedule_expression = "at(${formatdate("YYYY-MM-DD'T'hh:mm:ss", local.expiry)})"
  flexible_time_window { mode = "OFF" }
  target {
    arn      = "arn:aws:scheduler:::aws-sdk:codebuild:startBuild"
    role_arn = var.scheduler_role_arn                    # from bootstrap stack
    input    = jsonencode({
      ProjectName   = "example-teardown"
      SourceVersion = var.git_sha
      EnvironmentVariablesOverride = [
        { Name = "EXAMPLE_DIR", Value = var.example_dir, Type = "PLAINTEXT" },
        { Name = "STATE_KEY",   Value = var.state_key,   Type = "PLAINTEXT" },
      ]
    })
    retry_policy { maximum_event_age_in_seconds = 86400 }
  }
}
output "expires_at" { value = local.expiry }
```

Notes on the mechanics:
- **No Lambda glue is needed.** A universal target calls any non-read-only AWS API with ARN `arn:aws:scheduler:::aws-sdk:<service>:<apiAction>`. Only read-only prefixes (`get`, `list`, `describe`, …) are unsupported, so `codebuild:startBuild` is allowed ([universal targets](https://docs.aws.amazon.com/scheduler/latest/UserGuide/managing-targets-universal.html)). Scheduler does **not validate universal-target `Input` when the schedule is created**. A bad payload fails on every invocation ([DLQ page](https://docs.aws.amazon.com/scheduler/latest/UserGuide/configuring-schedule-dlq.html)), so the teardown path needs a smoke test.
- `StartBuild` takes per-build `sourceVersion` (for GitHub: commit, branch, tag or PR), `environmentVariablesOverride`, `sourceTypeOverride`/`sourceLocationOverride` (including `S3` and `NO_SOURCE`) and `timeoutInMinutesOverride` (5 to 2160 minutes) ([StartBuild API](https://docs.aws.amazon.com/codebuild/latest/APIReference/API_StartBuild.html)). CodeBuild can clone a **public** GitHub repository without credentials ([create project](https://docs.aws.amazon.com/codebuild/latest/userguide/create-project.html)), and this repo is public.
- Leave `action_after_completion` at `NONE` (valid values are `NONE | DELETE`, per the [CreateSchedule API](https://docs.aws.amazon.com/scheduler/latest/APIReference/API_CreateSchedule.html)). The schedule belongs to the Example's own state, so `terraform destroy` deletes it. Letting Scheduler delete it would create drift. Completed one-time schedules still count against quota until deleted ([schedule types](https://docs.aws.amazon.com/scheduler/latest/UserGuide/schedule-types.html)), so destroy also handles that cleanup.
- **Re-applying does not move the deadline.** `time_static` only changes when it is replaced. To have every apply (or a new `TEARDOWN_AFTER`) reset the clock, put `teardown_after` (or the commit) into `time_static.triggers` ([time_static docs](https://github.com/hashicorp/terraform-provider-time/blob/main/docs/resources/static.md)). See the open trade-offs.

## Interaction with remote Terraform state

- The CodeBuild job runs `terraform init` against the **same S3 backend and key** as the laptop, then `terraform destroy`. That command "deprovisions all objects managed by a Terraform configuration" and is an alias for `terraform apply -destroy` ([destroy](https://developer.hashicorp.com/terraform/cli/commands/destroy)). State and reality stay consistent, so the laptop sees an empty state afterwards and there is no drift and no orphaned state.
- **Locking.** Turn on S3-native locking (`use_lockfile = true`). It is opt-in, and DynamoDB locking "is deprecated and will be removed in a future minor version" ([S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3)). The teardown role needs `s3:GetObject`/`PutObject` on the state object, `s3:ListBucket` on the bucket, and `GetObject`/`PutObject`/`DeleteObject` on the `.tflock` file (same page). If the laptop is mid-apply when the schedule fires, destroy cannot take the lock, and "if state locking fails, Terraform does not continue" ([state locking](https://developer.hashicorp.com/terraform/language/state/locking)). Use `-lock-timeout` and let the sweep retry. A **stale lock** left by a crashed laptop blocks teardown until someone runs `terraform force-unlock` ([force-unlock](https://developer.hashicorp.com/terraform/cli/commands/force-unlock)). That case has to raise an alert, not be retried silently.
- **Configuration version.** Destroy needs the Example's Terraform configuration (providers, backend, modules) as well as the state. Passing the commit SHA in `sourceVersion` destroys with the exact config that was applied, but only if that commit was **pushed**. Deploying from uncommitted or unpushed changes would break this. The alternative is to upload the Example's Terraform directory to S3 during apply and use an `S3` source override ([StartBuild API](https://docs.aws.amazon.com/codebuild/latest/APIReference/API_StartBuild.html)). See the trade-offs.
- **Bootstrap stack separation.** The CodeBuild project, its role, the scheduler execution role, the SNS topic and the sweep schedule must **not** be in an Example's state. Otherwise destroy would delete the role it is running under. They belong in a long-lived bootstrap stack with the state bucket. That fits the map's later "CI button" idea too, because the same project could run `apply`.

## Options compared

| | A. Scheduler → CodeBuild `terraform destroy` (**recommended**) | B. Scheduler → Lambda running `terraform destroy` | C. Tag/expiry reaper (Tagging API + per-service deletes) | D. Instance self-termination |
|---|---|---|---|---|
| Works with laptop closed | Yes | Yes | Yes | Yes |
| Uses Terraform state, so no drift | **Yes** | Yes | **No**: resources are deleted behind Terraform's back, and state still lists them | **No**, and an ASG would replace the instance |
| Coverage | Everything in the Example's state | Same | Only tagged resources: `GetResources` "does not return untagged resources" ([GetResources](https://docs.aws.amazon.com/resourcegroupstagging/latest/APIReference/API_GetResources.html)). Every resource type needs its own delete call and ordering | Only the one EC2 instance. Serverless or managed Examples have no instance. NAT gateways, load balancers, RDS etc. are untouched |
| Run-time limit | Up to 36 h (`timeoutInMinutes` 5 to 2160, default 60) ([create project](https://docs.aws.amazon.com/codebuild/latest/userguide/create-project.html)) | Lambda maximum is 900 s ([Lambda timeout](https://docs.aws.amazon.com/lambda/latest/dg/configuration-timeout.html)). A slow destroy is killed mid-run, leaving partial state and a held lock | n/a | n/a |
| Extra code to maintain | One buildspec (`init` + `destroy`) | A container image bundling the Terraform binary, plus handler code | A reaper that knows how to delete each resource type in dependency order | User-data timer per instance (`shutdown` + `InstanceInitiatedShutdownBehavior=terminate`; the default on shutdown is *stop*, not terminate ([EC2 shutdown behavior](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/Using_ChangingInstanceInitiatedShutdownBehavior.html))) |
| Marginal cost per teardown | A few build minutes (see Cost) | Fractions of a cent | Fractions of a cent | Zero |
| Verdict | Primary | Rejected: 15-minute cliff | Use as **detector/alert only** | Rejected as a general mechanism. At most an extra guard inside an EC2-based Example |

CodeBuild's own *Lambda compute* mode doesn't help either. It "doesn't support … custom build timeouts … or runtimes longer than 15 minutes", and it cannot run Docker ([CodeBuild on Lambda](https://docs.aws.amazon.com/codebuild/latest/userguide/lambda.html)). Use EC2 compute (`BUILD_GENERAL1_SMALL` or ARM small) for destroy.

AWS Budgets actions are not a teardown mechanism. They can apply an IAM policy or SCP, or target specific EC2/RDS instances, but they cannot delete arbitrary resources ([budget actions](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-controls.html)).

## Cost

| Item | Price | Expected use |
|---|---|---|
| EventBridge Scheduler | 14,000,000 invocations/month free, then $1.00 per million ([EventBridge pricing](https://aws.amazon.com/eventbridge/pricing/)) | 1 per deploy plus the sweep: about $0 |
| CodeBuild (EC2 on-demand) | Free tier of 100 build minutes/month on `general1.small` or `arm1.small`; the page's worked example uses $0.005/min for general1.small ([CodeBuild pricing](https://aws.amazon.com/codebuild/pricing/)) | about 2–10 min per teardown, depending on the Example. An hourly sweep in CodeBuild (720 builds/month) would use up the free tier, so keep the sweep cheap (below) |
| Lambda (if used for the sweep check) | 1M requests and 400,000 GB-s/month free; $0.20 per million requests ([Lambda pricing](https://aws.amazon.com/lambda/pricing/)) | about $0 |
| AWS Budgets | Monitoring free; first two action-enabled budgets free, then $0.10/day each ([Budgets pricing](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/)) | $0 |
| Idle bootstrap stack | CodeBuild project, IAM roles, schedules: no idle charge (pay-per-use per the pages above) | $0, plus pennies for the state bucket and logs |

So the teardown mechanism itself costs essentially nothing. The real cost risk is an Example that **fails** to tear down.

## Failure modes and safety net

| What fails | What is left running | Detection / mitigation |
|---|---|---|
| Scheduler cannot invoke `StartBuild` (IAM, bad `Input`, throttling) | The whole Example | Retry policy up to 185 attempts / 86,400 s ([RetryPolicy](https://docs.aws.amazon.com/scheduler/latest/APIReference/API_RetryPolicy.html)), then a **DLQ** (SQS) receives the failed event ([DLQ](https://docs.aws.amazon.com/scheduler/latest/UserGuide/configuring-schedule-dlq.html)). The sweep catches it anyway. |
| Build starts but `destroy` fails (dependency error, lock held, provider error, timeout) | Whatever was not yet destroyed. State still records it accurately, so a rerun is safe | EventBridge rule on `CodeBuild Build State Change` / `FAILED` sends to SNS email ([build notifications](https://docs.aws.amazon.com/codebuild/latest/userguide/sample-build-notifications.html)). The sweep reruns destroy. |
| Stale state lock from a crashed laptop | The whole Example | Destroy fails and the alert fires. A human runs `force-unlock` ([force-unlock](https://developer.hashicorp.com/terraform/cli/commands/force-unlock)). |
| Apply failed half-way, before the schedule resource was created | Partially created resources with no teardown scheduled | Create the schedule early (no dependencies on Example resources). The **sweep** keys off state objects in the bucket, not off schedules. |
| Resources created outside Terraform, or untagged | Those resources | Not catchable by state. A tag report (`GetResources` filtered on the Example's tag) plus Resource Explorer `tag:none` for untagged ones ([GetResources](https://docs.aws.amazon.com/resourcegroupstagging/latest/APIReference/API_GetResources.html)) as an **alert only**. |
| Everything above fails | Unknown | AWS Budgets cost alert (free) as the last line ([Budgets pricing](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/)). |

**Sweep design (recommended):** a recurring Scheduler schedule (for example every 6 h or daily) triggers a tiny check that lists the state objects in the bucket and reads each one's `expires_at` output. It starts the teardown CodeBuild build only for overdue, non-empty states. Doing the check in Lambda, or in a single short CodeBuild run, keeps it inside the free tiers above. Because the sweep reuses the same `terraform destroy` path, it stays state-consistent. It is a retry of the primary mechanism, not a second, divergent deleter.

## Open trade-offs for the human to decide

1. **Config source for destroy:** git commit SHA (simple, needs a pushed commit, and forbids deploying dirty trees) vs. uploading the Terraform directory to S3 during apply (works for local edits, adds a moving part).
2. **Does re-apply extend the deadline?** Fixed at first deploy (`time_static` without triggers) vs. reset on each apply or each change of `TEARDOWN_AFTER` (`triggers`). Should a maximum cap also be enforced (for example, reject `TEARDOWN_AFTER > 24h` with a `validation` block)?
3. **Default value** of `TEARDOWN_AFTER` when unset: refuse to deploy, or a default such as `2h`?
4. **Blast radius of the teardown role:** the CodeBuild role must be able to delete anything any Example creates. Options are broad admin-like permissions vs. permissions bounded by a tag condition or a permissions boundary (safer, more upkeep). A dedicated AWS account for demos would limit the damage either way.
5. **Sweep cadence vs. cost:** hourly (tighter guarantee, needs the cheap Lambda check) vs. daily (simpler, worst-case overrun about one day).
6. **Free-tier assumptions:** the free-tier figures above come from the pricing pages. Confirm how they apply to this specific account, since AWS free-tier terms differ by account age and plan.

## Sources

- EventBridge Scheduler: [schedule types](https://docs.aws.amazon.com/scheduler/latest/UserGuide/schedule-types.html), [CreateSchedule API](https://docs.aws.amazon.com/scheduler/latest/APIReference/API_CreateSchedule.html), [RetryPolicy](https://docs.aws.amazon.com/scheduler/latest/APIReference/API_RetryPolicy.html), [universal targets](https://docs.aws.amazon.com/scheduler/latest/UserGuide/managing-targets-universal.html), [DLQ](https://docs.aws.amazon.com/scheduler/latest/UserGuide/configuring-schedule-dlq.html), [pricing](https://aws.amazon.com/eventbridge/pricing/)
- CodeBuild: [StartBuild API](https://docs.aws.amazon.com/codebuild/latest/APIReference/API_StartBuild.html), [create project](https://docs.aws.amazon.com/codebuild/latest/userguide/create-project.html), [Lambda compute limits](https://docs.aws.amazon.com/codebuild/latest/userguide/lambda.html), [build notifications](https://docs.aws.amazon.com/codebuild/latest/userguide/sample-build-notifications.html), [pricing](https://aws.amazon.com/codebuild/pricing/)
- Lambda: [timeout](https://docs.aws.amazon.com/lambda/latest/dg/configuration-timeout.html), [pricing](https://aws.amazon.com/lambda/pricing/)
- Resource Groups Tagging API: [GetResources](https://docs.aws.amazon.com/resourcegroupstagging/latest/APIReference/API_GetResources.html)
- EC2: [terminate instances](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/terminating-instances.html), [instance-initiated shutdown behavior](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/Using_ChangingInstanceInitiatedShutdownBehavior.html)
- AWS Budgets: [actions](https://docs.aws.amazon.com/cost-management/latest/userguide/budgets-controls.html), [pricing](https://aws.amazon.com/aws-cost-management/aws-budgets/pricing/)
- Terraform: [input variables / `TF_VAR_`](https://developer.hashicorp.com/terraform/language/values/variables), [S3 backend](https://developer.hashicorp.com/terraform/language/backend/s3), [state locking](https://developer.hashicorp.com/terraform/language/state/locking), [destroy](https://developer.hashicorp.com/terraform/cli/commands/destroy), [force-unlock](https://developer.hashicorp.com/terraform/cli/commands/force-unlock), [timestamp](https://developer.hashicorp.com/terraform/language/functions/timestamp), [plantimestamp](https://developer.hashicorp.com/terraform/language/functions/plantimestamp), [timeadd](https://developer.hashicorp.com/terraform/language/functions/timeadd), [formatdate](https://developer.hashicorp.com/terraform/language/functions/formatdate)
- Terraform providers: [aws_scheduler_schedule](https://github.com/hashicorp/terraform-provider-aws/blob/main/website/docs/r/scheduler_schedule.html.markdown), [AWS provider `default_tags`](https://github.com/hashicorp/terraform-provider-aws/blob/main/website/docs/index.html.markdown), [time_static](https://github.com/hashicorp/terraform-provider-time/blob/main/docs/resources/static.md)
