# pavo-byok-aws

BYOK cell on AWS: Pavo's Terraform builds the customer's EKS cluster, and
Omnistrate runs that Terraform and deploys onto the cluster (BYOC on-prem
model). Pattern: [omnistrate-community/terraform-byok](https://github.com/omnistrate-community/terraform-byok),
with EKS in place of a k3s VM.

Why: on a BYOC cell Omnistrate builds EKS and overwrites the vpc-cni add-on,
and it has no pod-subnet concept. Here the cluster is ours, so pods get
non-routable IPs (e.g. 100.64.0.0/10) apart from node IPs.

## How it runs

1. `cellInfra` (internal, `deploymentTarget.account: ControlPlane`) runs `cell/`
   on Omnistrate's provisioner (Pavo account 493807289773) as the customer's
   role, via web identity (`terraformExecutionIdentity`). The provisioner is
   outside the customer network, so `cell/` uses AWS APIs only.
2. `cell/` creates:
   - EKS with a private-only endpoint in the node subnets;
   - vpc-cni with custom networking, one ENIConfig per zone pointing at that
     zone's pod subnet, no security groups (pods inherit node SGs), prefix
     delegation and network policy;
   - vpc-cni and EBS/EFS CSI add-ons on IRSA; the node role keeps only
     worker and ECR pull policies, and IMDS hop limit 1 keeps pods off it.
     The EBS node plugin, already privileged on the host, runs on host
     network to read IMDS for its attach limit;
   - Bottlerocket managed node groups on the cluster primary SG, with volumes
     on the cell CMK;
   - the ingress NLB's only SG, `<cell>-ingress`: 80/443 from
     `ingress_source_prefix_list_ids` and the cluster primary SG (in-cell
     callers such as capability-proxy use the public hosts); outbound only to
     the cluster primary SG, which admits it on the NodePort range. The LB
     controller can't change the cluster primary SG. The lists are
     required. The same lists reach the API on 443 through the module's
     cluster SG, which only the control-plane ENIs carry;
   - a t4g.micro installer VM.
3. The installer VM (node subnet, cluster primary SG) installs the agent
   through the private endpoint, then stops itself. The cell moves to `RUNNING`.
4. Helm resources deploy through the agent. `pavoCert` and `pavoInfra` run on
   the control plane as the instance role, AWS APIs only.

`cell/` re-applies on every modify; the installer VM runs once. Agent upgrades
go through the control plane.

## Customer requirements

- **Subnets:**
  - Node subnet IDs: routable.
  - Pod subnet IDs: non-routable, exactly one per node-subnet zone, in the
    same VPC.
  - Zones are derived from the IDs, and the plan fails on a mismatch.
  - Load balancer subnet IDs: internal (strict) or public (standard), passed
    as `lb_subnet_ids`. Under `standard` the NLB is internet-facing; the
    prefix lists below still limit who reaches it.
- **Source networks:** required IPv4 managed prefix lists, owned or shared
  through RAM, passed as `ingress_source_prefix_list_ids`. Each reference
  counts its max entries against the SG rule quota: twice on `<cell>-ingress`
  (80 and 443), once on the cluster SG.
- **Egress:** node subnets reach the hosts listed in
  [onboarding/deployment-guide.md](onboarding/deployment-guide.md) → *Outbound access*:
  - the agent's control-plane endpoint;
  - Pavo's store (ECR and S3 in `us-east-2`; us-east-1 central endpoints don't
    serve it): every chart and image, plus the agent installer's helm and
    kubectl;
  - `ghcr.io` for the Omnistrate agent;
  - AWS APIs and SaaS sources, from Pavo's pods on TCP 443 (also under
    `strict`, via `strict_internet_egress`).
- **DNS:**
  - VPC DNS support and DNS hostnames are on.
  - With custom DHCP DNS, forward the EKS private endpoint zone to the VPC
    resolver.
- **Cell name:** `pavo-cell`, the BYOC on-prem account's `--cluster-name`
  and the stack's `CellName` default. One cell per account.
- **Customer stack:** `customer-setup/pavo-byok.yaml`, one CloudFormation stack.
  It holds the cell role, the instance role, the cell boundary, the workload
  boundary, `/pavo` SSM parameters, and optional S3 gateway and Snowflake
  endpoints.
  - Cell Terraform creates, changes, deletes and passes only IAM roles,
    policies and instance profiles under path `/pavo-cell/` named
    `pavo-*`. A path is fixed at create, so existing customer
    roles (path `/`) are out of reach. It also manages the cluster's IAM OIDC
    provider; providers have no path, so it creates them only tagged
    `pavo.ai/cell=<CellName>` and changes or deletes only those.
  - Each such role must carry the stack's `omnistrate-pavo-cell-boundary`
    policy as its permissions boundary. The boundary allows only the actions
    of the policies the cell roles carry (EKS cluster, worker node, CNI, EBS
    and EFS CSI, ECR pull, LB controller), denies EC2 writes outside
    `VpcId`, and allows KMS use only on the cell key, with grants only to AWS
    services. EBS, load balancer, listener, security-group and EFS access-point
    changes and deletes reach only the cell's own resources (tags
    `managed_by=pavo`, `elbv2.k8s.aws/cluster=<CellName>`, the EKS cluster SG);
    an existing load balancer can't be tagged into the cell. Security groups are
    created only in `VpcId`. Volumes must be encrypted. Under `strict`, no internet-facing load balancer. No IAM writes
    beyond service-linked roles, no SSM, Secrets Manager only for the agent
    installer to read its install secret, data access only
    to Pavo's EFS file systems, no reading other instances' user data or the
    account's own ECR.
  - The cell role launches only Amazon-owned AMIs with encrypted volumes, and
    uses the cell key only through EC2 and EKS. On the cluster SG EKS creates,
    it can only add and remove inbound rules.
  - The instance role can't modify anything under `/pavo-cell/`, the cell's
    own IAM, nor any `pavo-*`/`keda-*` role without the workload boundary.
  - The two Terraform roles (`omnistrate-pavo-byok-*`) and the cell boundary
    sit outside the `pavo-*` prefix, so Terraform can't edit them. An explicit
    deny on `policy/pavo-permission-boundary-*` protects the workload boundary.
  - The cell role and the roles it creates make instances and security groups
    only in `VpcId`; the instance role can create security groups in any VPC.
    EKS has no VPC condition key, so clusters and node groups are limited by
    name only.
- **Cell KMS key (required):** `KmsKeyArn` in the stack and `cell_kms_key_arn`
  in the plan, the same key. Pass the key ARN
  (`arn:aws:kms:<region>:<account>:key/<id>`); the stack and the cell reject
  alias ARNs. The key needs:
  - an alias matching `alias/pavo-*`: the instance role's KMS statements are
    conditioned on `kms:ResourceAliases`. Without it, EBS volumes are created
    and deleted at once and PVCs stay `Pending`;
  - a key policy that allows `AWSServiceRoleForAutoScaling` `kms:Encrypt`,
    `Decrypt`, `ReEncrypt*`, `GenerateDataKey*`, `DescribeKey` and
    `CreateGrant`. Managed node groups launch through that role;
  - this key-policy statement, so SNS can deliver into the CMK-encrypted SQS
    queues (only a key policy can name a service principal):

    ```json
    {
      "Sid": "AllowSNSToSQSUnderCellKey",
      "Effect": "Allow",
      "Principal": { "Service": "sns.amazonaws.com" },
      "Action": ["kms:GenerateDataKey", "kms:Decrypt"],
      "Resource": "*",
      "Condition": { "StringEquals": { "aws:SourceAccount": "<account-id>" } }
    }
    ```

  - this key-policy statement, so the EKS control-plane log group
    (`/aws/eks/<CellName>/cluster`) is encrypted with the key:

    ```json
    {
      "Sid": "CloudWatchLogsEksClusterLogs",
      "Effect": "Allow",
      "Principal": { "Service": "logs.<region>.amazonaws.com" },
      "Action": ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"],
      "Resource": "*",
      "Condition": { "ArnLike": { "kms:EncryptionContext:aws:logs:arn": "arn:aws:logs:<region>:<account-id>:log-group:/aws/eks/pavo-*" } }
    }
    ```

  The key policy must also delegate to account root (the AWS default).

## Onboarding

Steps: [onboarding/deployment-guide.md](onboarding/deployment-guide.md).

The customer deploys the stack with the `Subject` Pavo sends:

```bash
aws cloudformation deploy --stack-name pavo-byok \
  --template-file pavo-byok-aws/customer-setup/pavo-byok.yaml \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --parameter-overrides Subject=<subject> VpcId=<vpc-id> KmsKeyArn=<key-arn> \
    NetworkPosture=<standard|strict> [ExistingOIDCProviderArn=<arn>]
```

An account holds one IAM OIDC provider per issuer. If one exists already (for
example, Omnistrate-managed), pass `ExistingOIDCProviderArn` and add the
audience first:

```bash
aws iam add-client-id-to-open-id-connect-provider \
  --open-id-connect-provider-arn <arn> --client-id https://kubernetes.default.svc
```

## Limits

- The agent's Helm values (its client key) and registry credentials sit in the
  `<cell>-agent-install` secret for the cell's life, encrypted with the cell
  key. Reading it takes `secretsmanager:GetSecretValue` plus `kms:Decrypt` on
  that key. Omnistrate's Terraform state for `cellInfra` also holds them.
- Deleting the deployment runs `terraform destroy` on `cellInfra`. Omnistrate
  then marks the cleanup of the cell as failed. To start over, delete the BYOC
  on-prem account instance.
