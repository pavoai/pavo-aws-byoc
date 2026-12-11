# Network and egress

## Inside your VPC

- **Nodes and pods:** nodes use your routable node subnets; pods use the
  non-routable pod subnets through VPC CNI custom networking. Pod traffic that
  leaves the VPC uses the node's address.
- **Data stores** (RDS, Redis, EFS) sit in the node subnets behind their own
  security groups, which admit the EKS cluster security group. RDS is not
  publicly accessible.
- **No VPC endpoints from Pavo.** Stage 1 creates none, and stage 3 runs with
  `enable_vpc_endpoints = false`. AWS API calls go through your central
  endpoints or your egress. The stack can add an S3 gateway endpoint
  (`S3GatewayRouteTableIds`) and a Snowflake PrivateLink endpoint.

## Outbound from the node subnets

The required destinations are listed in
`pavo-byok-aws/onboarding/deployment-guide.md`, "Outbound access": the
Omnistrate control plane, Pavo's artifact store, `ghcr.io` for the agent, AWS
APIs and Entra. Others depend on settings:

| Destination | Why | Controlled by |
|---|---|---|
| Let's Encrypt | Public TLS certificates for the ingress | `standard` posture only |
| Elastic Cloud | Search, when `es_mode = "cloud"` | `es_mode` |
| Grafana Cloud | Metrics and dashboards, when `grafana_mode = "cloud"` | `grafana_mode` |
| Temporal Cloud | Workflow engine, when `temporal_mode = "cloud"` | `temporal_mode` |
| Pavo identity service (`auth.pavoai.com`) | Sign-in, when `zitadel_mode = "cloud"` | `zitadel_mode` |
| Pavo alert endpoint | Forwarding of sanitised alert metadata | `pavo_app_alerts_enabled` |
| Your alert webhook | Alerts to your own channel | `customer_alert_webhook_url` |
| HubSpot | Contact sync on sign-up and login | `hubspot_enabled` (off by default) |
| Langfuse | LLM tracing: exports prompts and completions | `langfuse_enabled` (off by default) |
| E2B sandboxes | Sandbox-backed agent sessions | `e2b_api_key` (empty by default) |
| Google Cloud Storage | Sandboxes mount a data bucket with gcsfuse | `sandbox_gcsfuse_enabled` (off by default) |

The complete list of external services the application can reach, with each
one's default and its behaviour on strict, is the table in
[data-handled.md](data-handled.md#what-leaves-your-account).

## `strict`

The pavo-instance chart adds one egress NetworkPolicy, `pavo-strict-egress`,
to the instance namespace (`charts/pavo-instance/templates/strict-egress.yaml`).
It selects every pod, has `policyTypes: [Egress]`, and allows exactly the
rules `terraform-omnistrate-aws/network_policies.tf` computes, so everything
else is denied:

- the node and pod subnet CIDRs, on all ports and protocols. This reaches the
  data stores, and covers same-namespace pod-to-pod traffic and DNS;
- the AWS-managed S3 prefix list for the region, on all ports and protocols;
- the cluster's Kubernetes service CIDR, on all ports and protocols, which is
  how pods reach the Kubernetes API;
- one rule per entry of the stack's `StrictEgressExtraDestinations`, opening
  only that CIDR and only its listed TCP ports (for example an on-premises
  database);
- TCP 443 to any address (`strict_internet_egress`), for AWS APIs and SaaS
  sources through your endpoints or egress.

The instance metadata address on port 80 is outside every rule, unless an
extra destination you add covers it. The policy is
enforced by the cell's VPC CNI (`enableNetworkPolicy`, `pavo-byok-aws/cell/eks.tf`).

- **Scope:** the policy covers the instance namespace only, not the whole
  cell. Platform namespaces (`kube-system`, `cert-manager`, `external-secrets`,
  `elastic-system`, `pavo-observability`) are outside it.
- **Load balancer:** internal, with an ACM certificate requested by
  `pavo-cert-aws/`. Under `strict` the cell boundary denies creating an
  internet-facing load balancer.
- **Operator consoles:** Kibana, the Temporal UI and Grafana sit on that
  internal load balancer behind a generated password. There is no SSO in front
  of them; reaching them needs network access from your prefix lists plus the
  password.
- **Helm profile:** on strict the `aws-strict-profile` layers in Pavo's plan
  override stored portal values on every render: the API gateway runs with
  HubSpot and Langfuse off and the Brevo, HubSpot and Langfuse keys empty; the
  worker runs Bedrock-only (`llmCloudOnly`, Bedrock Titan embeddings) with
  Slack notifications off, the `pavo_custom` computer backend, and the OpenAI,
  Bedrock bearer, E2B, MicroVM, Slack, Parallel, Amplitude, Sumble, Gemini and
  Modal keys empty and the sandbox GCS mount disabled; onboarding runs Bedrock
  embeddings with the OpenAI, Bedrock bearer and Langfuse keys empty, and the
  knowledge service with the OpenAI and Bedrock bearer keys empty.
- **Prerequisites:** a strict instance fails at plan time unless it was
  created with `es_mode`, `grafana_mode`, `temporal_mode`, `zitadel_mode` =
  `self_hosted` and `redis_security_phase = enforced` (`strict_profile.tf`).
- **Not covered:** the public DNS record is still published; it points at the
  internal load balancer. See the `network_posture` description in
  `terraform-omnistrate-aws/variables.tf`.

## Inbound

Traffic enters through the NLB in `lb_subnet_ids` and the `pavo-nginx`
ingress class. The NLB's security group, `<cell>-ingress`, admits 80/443 only
from your `ingress_source_prefix_list_ids` and the cluster primary security
group; the same lists reach the private EKS API on 443. With `strict` the NLB
is internal and serves an ACM certificate; with `standard` it is
internet-facing, still limited to the prefix lists, and serves Let's Encrypt
certificates. Let's Encrypt validates with an HTTP-01 challenge on port 80,
which reaches the NLB only from addresses in your prefix lists.
