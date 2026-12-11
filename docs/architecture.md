# Architecture

Pavo runs in your AWS account, in a VPC you own. You apply one CloudFormation
stack. Pavo's control plane (Omnistrate) does the rest through the two IAM
roles that stack creates, which it assumes by web identity (no keys).

## The stages

| Stage | Code | Who runs it | When | Credentials |
|---|---|---|---|---|
| 0. Stack | `pavo-byok-aws/customer-setup/pavo-byok.yaml` | You, with CloudFormation | Once, and again when Pavo sends an updated template | Your AWS credentials |
| 1. Cell | `pavo-byok-aws/cell/` | Omnistrate's control plane | Every deployment create and modify | The stack's cell role, `omnistrate-pavo-byok-cell` |
| 2. Cell add-ons | Helm releases, including `charts/pavo-cell/` | The agent in your cluster | After stage 1 | The agent |
| Edge certificate (strict only) | `pavo-cert-aws/` | Omnistrate's control plane. With a custom `app_domain`, you add one validation CNAME in your DNS during the 60-minute wait (Pavo sends name and value) | Every strict instance create, before stage 3 | The stack's instance role, `omnistrate-pavo-byok-instance` |
| 3. Instance infrastructure | `terraform-omnistrate-aws/` | Omnistrate's control plane | Every instance create, modify, upgrade or delete | The instance role |
| 4. Instance objects and applications | `charts/pavo-instance/`, ingress-nginx and the application charts | The agent | After stage 3 | The agent |

Stages 1 and 3 and the edge certificate run on Omnistrate's control plane,
outside your network (`pavo-byok-aws/README.md`, "How it runs"). Omnistrate
manages their Terraform state and reads every module output to render the
charts, sensitive outputs included. The state holds the agent's client key
and the secrets stage 3 generates ([data-handled.md](data-handled.md)).

## What each stage creates

### Stage 0: the stack

- The cell role and the instance role, each trusted only for Omnistrate's
  OIDC issuer, audience and the `Subject` Pavo sends.
- The cell boundary `omnistrate-pavo-cell-boundary`, which every role stage 1
  creates must carry, and the workload boundary
  `pavo-permission-boundary-shared`, generated from
  `pavo-bootstrap-aws/policy-statements.json` (the marked blocks in the
  template). See [permissions.md](permissions.md).
- The IAM OIDC provider for Omnistrate's issuer, unless you pass
  `ExistingOIDCProviderArn`.
- SSM parameters that stage 3 reads: `/pavo/shared/permission_boundary_arn`,
  and under `/pavo/cells/<cell>/` the connector role ARNs and extra strict
  egress destinations when you set them.
- Optional: an S3 gateway endpoint (`S3GatewayRouteTableIds`) and a Snowflake
  PrivateLink endpoint with its private hosted zone.

### Stage 1: `pavo-byok-aws/cell/`

- **EKS** with a private-only API endpoint in the node subnets; Kubernetes
  Secrets and the control-plane log group encrypted with the cell key;
  deletion protection on by default.
- **Networking:** the VPC CNI with custom networking (one ENIConfig per zone,
  pointing at that zone's pod subnet), prefix delegation and NetworkPolicy
  enforcement. Pods use the pod subnets; nodes use the node subnets.
- **Nodes:** Bottlerocket managed node groups on the cluster primary security
  group, volumes on the cell key, IMDS hop limit 1.
- **IAM** (all under `/pavo-cell/`, all with the cell boundary): the cluster
  and node roles, IRSA roles for the VPC CNI, the EBS and EFS CSI drivers,
  the AWS Load Balancer Controller and the External Secrets Operator, the
  agent installer role, and `<cell>-agent-terraform` for the agent's Terraform
  executor (no AWS permissions; read-only cluster access).
- **Ingress security group** `<cell>-ingress`, the ingress NLB's only group:
  80/443 from your prefix lists and the cluster primary group. The same lists
  reach the EKS API on 443.
- **Agent installer:** a `t4g.micro` VM in a node subnet installs the agent
  through the private endpoint, then stops itself.

### Stage 2: cell add-ons

The agent installs External Secrets Operator, the ECK operator, Stakater
Reloader, cert-manager, KEDA, the AWS Load Balancer Controller, the in-VPC
observability stack (Prometheus, Grafana, OpenTelemetry collector) and
`charts/pavo-cell/`: the `pd-balanced` and `gp3-cmk` storage classes on the
cell key, the `pavo-nginx` ingress class and cluster issuers, KEDA
authentication, and the observability objects. These releases and their images
come from Pavo's artifact store; the pins are in
`scripts/artifact-plane/artifact-plane-config.json` and `image-values/`. No
image-signature admission controller is installed
([permissions.md](permissions.md#image-admission)).

### Stage 3: `terraform-omnistrate-aws/`

Per instance, no Kubernetes objects (`kubernetes_owner = "helm"`,
`kubernetes_owner.tf`):

- **Data stores:** RDS PostgreSQL (and a second one for self-hosted Temporal),
  three ElastiCache Redis groups, an EFS file system, S3 buckets, SNS topics
  and SQS queues.
- **IAM:** a workload role for the application pods (IRSA), a KEDA role that
  reads SQS queue depth, a per-instance External Secrets role and, depending
  on mode, roles for Elasticsearch snapshots and for the identity Job.
- **Networking:** security groups for RDS, Redis and EFS. No VPC endpoints
  (`enable_vpc_endpoints = false`).
- With `es_mode = "cloud"`, an Elastic Cloud deployment and its API key.

See [inputs-contract.md](inputs-contract.md) for every input and its source.

### Stage 4: `charts/pavo-instance/`

The instance's Kubernetes objects: External Secrets that sync the database
passwords, configuration Secrets, the EFS storage class, the database-creation
Job, in-cluster Elasticsearch, Temporal and Zitadel with their setup Jobs, and,
under `strict`, the default-deny egress NetworkPolicy. An ingress-nginx
release per instance and the application charts follow.

## Modes

| Input | Values | Changes |
|---|---|---|
| `network_posture` | `standard`, `strict` | Strict: an internal load balancer with an ACM certificate (`pavo-cert-aws/`), the default-deny egress NetworkPolicy, the strict Helm profile, and self-hosted modes required at creation. The stack's `NetworkPosture` selects the posture-only boundary statements; set both to the same value |
| `es_mode` | `cloud`, `self_hosted` | Elastic Cloud deployment, or an in-cluster ECK cluster with S3 snapshots |
| `grafana_mode` | `cloud`, `self_hosted` | `cloud` also exports telemetry to Grafana Cloud; the in-VPC Prometheus/Grafana is installed either way |
| `temporal_mode` | `cloud`, `self_hosted` | Temporal Cloud, or an in-cluster Temporal with its own RDS |
| `zitadel_mode` | `cloud`, `self_hosted` | Pavo's hosted identity, or an in-cluster Zitadel |

## Teardown

One delete removes stage 3 and then stage 1. RDS and EKS deletion protection
must be turned off first; stage 3 follows the teardown controls in
`terraform-omnistrate-aws/README.md` ("Teardown contract"), for example final
snapshots. You then delete the stack. Its IAM OIDC provider is retained
(`DeletionPolicy: Retain`).
