# Permissions

## Principals

| Principal | Created by | What it can do | Where to read it |
|---|---|---|---|
| Cell role `omnistrate-pavo-byok-cell` | The stack | Runs stage 1: EKS, node groups, add-ons, and IAM roles under `/pavo-cell/` named `pavo-*`, each with the cell boundary. Instances and security groups only in `VpcId` | `pavo-byok.yaml` (`CellTerraformRole`); `pavo-byok-aws/README.md`, "Customer stack" |
| Instance role `omnistrate-pavo-byok-instance` | The stack | Runs `pavo-cert-aws` and stage 3: data stores and workload roles. Can't change anything under `/pavo-cell/` | `pavo-byok.yaml` (`InstanceTerraformRole`, `InstanceRunnerPolicy1`/`2`, `InstanceGuardPolicy`) |
| Cluster and node roles | Stage 1 | Node role: EKS worker and ECR pull only; IMDS hop limit 1 keeps pods that don't use host networking off it | `pavo-byok-aws/cell/eks.tf` |
| Add-on IRSA roles (VPC CNI, EBS CSI, EFS CSI, Load Balancer Controller) | Stage 1 | What each add-on needs; the Load Balancer Controller is limited to the NLB path | `pavo-byok-aws/cell/eks.tf`, `addons_iam.tf` |
| External Secrets role (cell) | Stage 1 | **Denies** Secrets Manager and KMS reads; secret reads go through the per-instance role | `pavo-byok-aws/cell/addons_iam.tf` |
| Agent installer role | Stage 1 | Reads its install secret; cluster-admin access entry to install the agent | `pavo-byok-aws/cell/agent.tf`, `eks.tf` |
| Agent Terraform role `<cell>-agent-terraform` | Stage 1 | No AWS permissions; `AmazonEKSViewPolicy` access entry (cluster-wide, read-only) for the agent's Terraform executor | `pavo-byok-aws/cell/agent_terraform.tf` |
| External Secrets role (instance) | Stage 3 | Reads only this instance's RDS master secret(s) and decrypts via Secrets Manager on the cell key. Namespaced SecretStore `pavo-aws-sm` | `terraform-omnistrate-aws/main.tf` (`aws_iam_role.eso`) |
| Workload role (IRSA) | Stage 3 | What the application pods need: Bedrock, the instance's S3 buckets, SES, SNS, SQS, the cell key, Lambda MicroVM actions and `lambda:PassNetworkConnector` (the workload boundary allows them only on `standard`), and `sts:AssumeRole` into connector roles. No `rds-db:connect` and no `elasticache:Connect` | `terraform-omnistrate-aws/main.tf` (`pavo_permissions`) |
| KEDA role | Stage 3 | Reads SQS queue attributes to scale workers | `terraform-omnistrate-aws/main.tf` (`keda_sqs`) |
| Elasticsearch snapshot role | Stage 3, `es_mode = "self_hosted"` | Reads and writes the snapshot bucket, with the cell key | `terraform-omnistrate-aws/elasticsearch_snapshots.tf` |
| Identity provisioner role | Stage 3, `zitadel_mode = "self_hosted"` | Reads and writes its state bucket, with the cell key | `terraform-omnistrate-aws/zitadel_provision.tf` |

Neither Terraform role can edit itself or its boundary.

## The permission boundaries

Both are in the stack, so you review and own them.

- **Cell boundary** `omnistrate-pavo-cell-boundary`: every role stage 1
  creates must carry it. What it allows and denies is listed in
  `pavo-byok-aws/README.md`, "Customer stack".
- **Workload boundary** `pavo-permission-boundary-shared`: the instance role
  can create `pavo-*` and `keda-*` roles only with this boundary attached
  (`InstanceRunnerPolicy1`) and can't change such a role that lacks it
  (`InstanceGuardPolicy`), so a role's effective permissions are the
  intersection of its own policy and the boundary. The boundary and the
  instance role's runner policy are generated from
  `pavo-bootstrap-aws/policy-statements.json` into the marked blocks of
  `pavo-byok.yaml`; `NetworkPosture` selects the posture-only statements.

## Kubernetes RBAC

- Neither stack role has cluster access. Stage 1 grants its creator none
  (`enable_cluster_creator_admin_permissions = false`), and stage 3 creates no
  Kubernetes objects (`kubernetes_owner = "helm"`).
- Access entries: cluster-admin for the agent installer role and the
  principals you list in `cluster_admin_principal_arns` (optional); read-only
  view for `<cell>-agent-terraform`.
- Kubernetes objects come from Helm releases the agent applies. The agent's
  own permissions come from Omnistrate's install kit, which is not in this
  copy.
- With self-hosted identity, the setup and provisioner Jobs run under their own
  service accounts with namespaced Roles whose rules are name-scoped to the
  objects they write; create cannot be name-scoped in Kubernetes
  (`charts/pavo-instance/templates/zitadel-setup.yaml`, `zitadel-provision.yaml`).

## Image admission

The cell installs no image-signature admission controller. Pavo's Helm
releases pull their images from Pavo's artifact store, and the control is the
pin: third-party images by digest in
`scripts/artifact-plane/artifact-plane-config.json`, and Pavo's own service
images by tag in `image-values/<service>/image-values.yaml`, resolved to a
digest when Pavo publishes them to the artifact store. Compare with
`kubectl get pods -A -o jsonpath='{..image}'`.

Other images: the EKS managed add-ons (VPC CNI, kube-proxy, CoreDNS, EBS and
EFS CSI) come from AWS's add-on registries, the agent from `ghcr.io`, and, when
Pavo alerts are on, the alert sanitizer from `ghcr.io/pavoai`.

Pavo's service images are signed keyless at `ghcr.io`. To verify one yourself:

```bash
cosign verify ghcr.io/pavoai/<service>@sha256:<digest> \
  --certificate-oidc-issuer https://accounts.google.com \
  --certificate-identity cloud-build-<service>@<central_ci_project_id>.iam.gserviceaccount.com
```

Ask your Pavo contact for `central_ci_project_id`.
