# Pavo customer onboarding (AWS, your VPC)

Pavo runs in your AWS account, in a VPC you own. Pavo builds a private EKS cluster in your subnets and runs the application on it. Nodes use routable addresses; pods use non-routable ones. The load balancer is internal: users reach Pavo over your network and sign in with Microsoft Entra ID. Model calls go only to Amazon Bedrock in your account, and code the agent runs stays inside the cluster.

Pavo's control plane (Omnistrate) calls AWS APIs in your account through two IAM roles that you create and that it assumes with web identity (no keys). Each role has a permissions boundary that you can review in the template.

## What we exchange

| Pavo sends you | You send Pavo |
|---|---|
| CloudFormation template `pavo-byok.yaml` and the `Subject` value | AWS account ID and region |
| SAML values: Entity ID and Reply URL | VPC ID; node, pod and load balancer subnet IDs |
| The Pavo URL | KMS key ARN |
| | Entra Federation Metadata XML |
| | Managed prefix list IDs of the networks users and admins connect from |
| | Optional: IAM principals that need cluster-admin |
| | Optional: your standard resource tags |

## Before you start

**Account.** A dedicated AWS account for Pavo. One Pavo deployment per account.

**VPC** (DNS resolution and DNS hostnames on), in the Pavo account or shared to it from another account with AWS RAM:

| Subnets | Count | Size (tested) | Notes |
|---|---|---|---|
| Node | 3, one per AZ | /26 each | Routable. Avoid `use1-az3` (EKS doesn't support it). Data stores (RDS, ElastiCache, EFS) also use these. |
| Pod | 3, one in each node-subnet AZ | /21 each | Non-routable (for example 100.64.0.0/10). Local route only: pod traffic leaving the VPC uses the node's address. |
| Load balancer | 3 | /28 each | Internal. |

If you use custom DHCP DNS, forward the EKS private endpoint zone to the VPC resolver.

**Source networks.** IPv4 managed prefix lists holding the ranges users and administrators connect from, in the Pavo account or shared to it with AWS RAM. Only they (and Pavo's own nodes and pods) reach the load balancer (ports 80 and 443) and the EKS API (443). At least one list is required; to open the load balancer to every address, list `0.0.0.0/0` explicitly. Each list's max entries counts against the security group rule quota (60 inbound rules by default): twice for the load balancer, once for the API.

**Outbound access from the node subnets:**
- Omnistrate control plane: `*.omnistrate.cloud`. It uses mutual TLS, so exempt it from TLS inspection.
- Pavo images and Helm charts: ECR in `us-east-1` and `us-east-2`, and S3 in `us-east-2` (ECR image layers). Pulled on every release and whenever a node starts. The agent install's tools come from the same store.
- Omnistrate agent: `ghcr.io`.
- AWS APIs (STS, EKS, EC2, ECR, S3, Bedrock, KMS, Secrets Manager, SSM, RDS, ElastiCache, EFS, ELB): through your central endpoints or the internet; Pavo creates no endpoints in the VPC. Pavo's pods also reach AWS APIs and SaaS sources (e.g. Snowflake, GitHub) directly on TCP 443, under either posture.
- Entra: `login.microsoftonline.com`.

**TLS inspection.** If your firewall inspects TLS, exempt `*.amazonaws.com`, `*.omnistrate.cloud` and `ghcr.io`: the Omnistrate connection uses mutual TLS, and the cluster's AWS components can't trust a custom CA certificate.

**KMS key.** A symmetric customer-managed key in the same region, with alias `alias/pavo-<name>`. Its key policy must:
- delegate to the account (`arn:aws:iam::<account-id>:root`), so IAM policies grant use;
- allow `AWSServiceRoleForAutoScaling` `kms:Encrypt`, `kms:Decrypt`, `kms:ReEncrypt*`, `kms:GenerateDataKey*`, `kms:DescribeKey` and `kms:CreateGrant`. Node volumes are launched through that role;
- allow SNS to deliver into the key-encrypted SQS queues:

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
- allow CloudWatch Logs to encrypt the EKS control-plane log group:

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

**Bedrock.** In the Pavo account and region, accept the Anthropic model agreement once for Claude Sonnet 4.6 (Bedrock console → Model catalog), or with the CLI:

```bash
aws bedrock list-foundation-model-agreement-offers --model-id anthropic.claude-sonnet-4-6
aws bedrock create-foundation-model-agreement --model-id anthropic.claude-sonnet-4-6 --offer-token <token>
```

Pavo also uses Amazon Titan Text Embeddings V2, which needs no agreement.

## Steps

### 1. Deploy the CloudFormation stack
Pavo sends the template and the `Subject` value. Deploy it in the Pavo account and region:

```bash
aws cloudformation deploy --region <region> --stack-name pavo-byok \
  --template-file pavo-byok.yaml \
  --capabilities CAPABILITY_NAMED_IAM CAPABILITY_AUTO_EXPAND \
  --parameter-overrides Subject=<from Pavo> VpcId=<vpc-id> KmsKeyArn=<key-arn> NetworkPosture=strict
```

Under `strict`, Pavo's workloads reach the VPC, any address on TCP 443, and the destinations you list. List those outside the VPC on other ports (/16 or narrower), such as an on-premises database:

```bash
StrictEgressExtraDestinations='[{"cidr":"<CIDR>","ports":[5432],"description":"on-prem Postgres"}]'
```

For the SageMaker connector, also set `ConnectorAssumableRoleArns` ([SageMaker connector](#sagemaker-connector)).

The stack creates:
- **Cell role** (`omnistrate-pavo-byok-cell`): builds the EKS cluster, node groups, add-ons and IAM roles named `pavo-*` in your VPC, plus the `pavo-*-agent-install` secret (the agent's client key, encrypted with your key; of the roles Pavo creates, only the agent installer reads it). Instances and security groups can be created only in `VpcId`. Every role it creates must carry the `omnistrate-pavo-cell-boundary` boundary.
- **Instance role** (`omnistrate-pavo-byok-instance`): creates Pavo's data stores and workload roles. Every role it creates must carry the `pavo-permission-boundary-shared` boundary. It cannot change the cluster's roles.
- `/pavo` SSM parameters that the instance reads.

Neither role can edit itself or its boundary. Tell Pavo when the stack is complete.

### 2. Pavo deploys
Pavo creates the deployment with your subnets and key. It takes about an hour. Nothing is needed from you unless Pavo asks.

### 3. Network access
Route your users to the load balancer subnets (Direct Connect, Transit Gateway or VPN), from addresses in your source prefix lists. Entries you add to those lists apply at once. The Pavo URL is a public DNS name that resolves to the load balancer's private addresses. Its certificate is issued by Amazon.

### 4. Entra SSO
1. **Enterprise applications → New application → Create your own application.** Name it `Pavo` and choose Non-gallery.
2. **Single sign-on → SAML.** Set the **Identifier** and **Reply URL** from Pavo's values. Leave everything else empty.
3. **Attributes & Claims:** send `Email`, `FirstName` and `LastName`, with no namespace (your federation guide's standard names). If you use other names, send them to Pavo and we map them.
4. Optional: **Token encryption.** From your network, save Pavo's certificate from the Entity ID URL (the only `X509Certificate` in that XML):

   ```bash
   { echo '-----BEGIN CERTIFICATE-----'; curl -s <entity-id-url> | sed -n 's/.*<X509Certificate[^>]*>\([^<]*\)<.*/\1/p' | fold -w 64; echo '-----END CERTIFICATE-----'; } > pavo-encryption.cer
   ```

   Then **Token encryption → Import** `pavo-encryption.cer` → **Activate**.
5. **Users and groups:** assign who may use Pavo.
6. Send Pavo the **Federation Metadata XML** (from SAML Certificates).

Pavo applies the metadata. Users then open the Pavo URL and click **Continue with Microsoft**. Their account is created on first login.

## SageMaker connector
Optional. Put the read-only role's exact ARN in `ConnectorAssumableRoleArns`, as `["arn:aws:iam::<account>:role/<name>"]`. Pavo's workload role can assume only the roles listed there, and only with a Pavo-issued external ID. Choose the role name in advance, so the ARN goes in at the first deploy.

Pavo reaches the SageMaker API on port 443, through your central `sagemaker.api` endpoint if you have one, otherwise your internet egress. Pavo creates no SageMaker endpoint in this VPC.

## Later
- **Add or remove users:** use the Entra app's Users and groups.
- **Your signing certificate rotates:** send Pavo the new metadata XML.
- **Upgrades:** Pavo rolls out new versions through the control plane; nothing is needed from you.
- **Permission changes:** Pavo sends an updated template with a diff for your review. You update the `pavo-byok` stack.
- **Offboarding:** Pavo deletes the deployment, which removes everything it created. You then delete the `pavo-byok` stack.
