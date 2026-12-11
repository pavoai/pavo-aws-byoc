# Pavo on AWS (your VPC): code for security review

This repository is a **read-only copy** of the CloudFormation, Terraform and
Helm charts that Pavo uses to deploy into your AWS account, published so your
security team can review it. It is generated from Pavo's private source
repository. Nothing here is consumed directly: it isn't used by the installer,
by Omnistrate, or by any release.

- Snapshot of private commit `676bc6912127`, published 2026-12-11T19:00:49Z.
- `PROVENANCE.json` lists the SHA-256 of every file and the commit it came from.
- Pull requests and issues aren't accepted here. To report a security issue,
  see [SECURITY.md](SECURITY.md).

## The modules

| Module | Applied by | Files |
|---|---|---|
| [`pavo-byok-aws/`](pavo-byok-aws/) | customer (stack); omnistrate (cell/) | 11 |
| [`pavo-cert-aws/`](pavo-cert-aws/) | omnistrate | 4 |
| [`terraform-omnistrate-aws/`](terraform-omnistrate-aws/) | omnistrate | 24 |
| [`charts/`](charts/) | omnistrate (Helm) | 36 |
| [`pavo-bootstrap-aws/`](pavo-bootstrap-aws/) | not applied (policy source) | 1 |

A deployment runs them in this order:

1. **[`pavo-byok-aws/customer-setup/pavo-byok.yaml`](pavo-byok-aws/customer-setup/pavo-byok.yaml)**
   — the only thing you apply: one CloudFormation stack. It creates the two
   IAM roles Pavo's control plane assumes by web identity (no keys), the cell
   boundary and the workload boundary that the roles they create must carry,
   and SSM parameters the later stages read. Steps: [`pavo-byok-aws/onboarding/deployment-guide.md`](pavo-byok-aws/onboarding/deployment-guide.md).
2. **[`pavo-byok-aws/cell/`](pavo-byok-aws/cell/)** — applied as the stack's
   cell role. It builds the private EKS cluster in your subnets and installs
   the agent that deploys the Helm charts.
3. **[`charts/pavo-cell/`](charts/pavo-cell/)** and the cluster add-ons —
   installed by the agent.
4. **[`terraform-omnistrate-aws/`](terraform-omnistrate-aws/)** — applied as
   the stack's instance role for each Pavo instance. It creates the instance's
   data stores (RDS, ElastiCache, S3, EFS, SQS/SNS) and its IAM roles. On a
   strict instance [`pavo-cert-aws/`](pavo-cert-aws/) runs first and requests
   the ACM certificate the internal load balancer presents.
5. **[`charts/pavo-instance/`](charts/pavo-instance/)** and the application
   charts — installed by the agent.

`pavo-bootstrap-aws/policy-statements.json` is not applied: the stack's
workload boundary and instance policy are generated from it, in the marked
blocks of `pavo-byok.yaml`.

Start with [docs/review-guide.md](docs/review-guide.md).

## Reviewer guides

- [docs/architecture.md](docs/architecture.md): the stages, credentials and state.
- [docs/permissions.md](docs/permissions.md): IAM, RBAC and image admission.
- [docs/network-and-egress.md](docs/network-and-egress.md): what your VPC talks to.
- [docs/data-handled.md](docs/data-handled.md): secrets and data, and where they live.
- [docs/inputs-contract.md](docs/inputs-contract.md): every input and where its value comes from.

<!-- guarantees-statement -->
## What this repository does and doesn't guarantee

Every Terraform, template, chart, policy and script file here is byte-for-byte the file
in Pavo's private repository at the commit above. There is one exception:
`terraform-omnistrate-aws/customer-configuration.tf` is a stand-in. The real
file holds optional per-customer cost-allocation tags keyed by customer name;
the stand-in has the same shape with an empty map.

This copy is not signed, and nothing ties a running deployment to it:

- Omnistrate applies the Terraform modules from Pavo's private repository at
  apply time, so a deployment may have been applied from a commit before or
  after this snapshot.
- You apply the stack Pavo sends you; compare it with the copy here.
- With self-hosted identity, the identity Job runs from the
  `zitadel-provisioner` image, which is built separately from this copy.

This repository has no licence. You may read it; it grants no right to reuse,
modify or redistribute its contents.
