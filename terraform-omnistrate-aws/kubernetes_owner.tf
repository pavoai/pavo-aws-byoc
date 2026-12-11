# Who creates this instance's Kubernetes objects. "terraform": this module, from
# the in-cell runner (BYOC, MT). "helm": the pavo-instance chart; this module then
# creates AWS resources only and never calls the cluster API, so it can run from
# Omnistrate's control plane (BYOK).
variable "kubernetes_owner" {
  description = "Who creates the instance's Kubernetes objects: \"terraform\" (this module) or \"helm\" (the pavo-instance chart; AWS resources only here)."
  type        = string
  default     = "terraform"

  validation {
    condition     = contains(["terraform", "helm"], var.kubernetes_owner)
    error_message = "kubernetes_owner must be \"terraform\" or \"helm\"."
  }
}

variable "efs_csi_node_role_arn" {
  description = "EFS CSI node IRSA role the EFS file system policy names when kubernetes_owner = \"helm\". Terraform mode reads it from kube-system/efs-csi-node-sa."
  type        = string
  default     = ""
}

locals {
  # Multiplier on every Kubernetes/kubectl/Helm block.
  k8s = var.kubernetes_owner == "terraform" ? 1 : 0

  # Same names in both modes, so the app charts' $pavoInfra.out references hold.
  redis_auth_secret_name = "pavo-redis-auth"
  efs_storage_class_name = "efs-pavo-vpc-${var.instance_id}"
}

# Inputs of the pavo-instance chart beyond the outputs apps already use.
output "rds_port" {
  value = tostring(aws_db_instance.postgres.port)
}

output "eso_instance_role_arn" {
  value = aws_iam_role.eso.arn
}

output "eso_service_account_name" {
  value = local.eso_service_account
}

output "efs_file_system_id" {
  value = aws_efs_file_system.pavo.id
}

# Flat strings: Omnistrate substitutes outputs into Helm values as strings.
# Helm mode only: BYOC must not expose these via omctl.
output "redis_auth_token_gateway" {
  value     = var.kubernetes_owner == "helm" ? random_password.redis_auth["gateway"].result : ""
  sensitive = true
}

output "redis_auth_token_intern" {
  value     = var.kubernetes_owner == "helm" ? random_password.redis_auth["intern"].result : ""
  sensitive = true
}

output "redis_auth_token_onboarding" {
  value     = var.kubernetes_owner == "helm" ? random_password.redis_auth["onboarding"].result : ""
  sensitive = true
}

# Digest-pinned mirrored images the Kubernetes half runs (local.image).
output "image_postgres_16_alpine" {
  value = local.image.postgres_16_alpine
}

output "image_alpine_k8s" {
  value = local.image.alpine_k8s
}

output "image_zitadel" {
  value = local.image.zitadel
}

output "image_es_exporter" {
  value = local.image.es_exporter
}

output "image_curl" {
  value = local.image.curl
}

output "image_elasticsearch" {
  value = local.image.elasticsearch
}

output "image_kibana" {
  value = local.image.kibana
}

output "image_temporal_server" {
  value = local.image.temporal_server
}

output "image_temporal_admin" {
  value = local.image.temporal_admin
}

output "image_temporal_ui" {
  value = local.image.temporal_ui
}

output "image_nginx" {
  value = local.image.nginx
}

output "image_zitadel_provisioner" {
  value = local.image.zitadel_provisioner
}

output "image_temporal_codec" {
  value = local.image.temporal_codec
}

output "strict_egress_enabled" {
  value = tostring(local.strict_count == 1)
}

output "strict_egress_rules_json" {
  value = local.strict_count == 1 ? jsonencode(local.strict_egress_rules) : "[]"
}

output "observability_readiness_enabled" {
  value = tostring(local.obs_gate_count == 1)
}

output "ingress_cluster_issuer" {
  value = local.ingress_cluster_issuer
}

output "workload_instance_type" {
  value = local.workload_node_selector["node.kubernetes.io/instance-type"]
}

output "base_domain" {
  value = var.base_domain
}

# --- Elasticsearch ---
output "es_self_hosted_enabled" {
  value = tostring(local.es_self_hosted)
}

output "elasticsearch_version" {
  value = local.es_version
}

output "es_storage_class_name" {
  value = local.es_self_hosted ? local.es_storage_class : ""
}

output "es_snapshot_role_arn" {
  value = local.es_count == 1 ? aws_iam_role.es_snapshots[0].arn : ""
}

output "es_snapshot_bucket_name" {
  value = local.es_count == 1 ? aws_s3_bucket.es_snapshots[0].bucket : ""
}

output "kibana_host" {
  value = local.es_self_hosted ? local.kibana_host : ""
}

# --- Temporal ---
output "temporal_self_hosted_enabled" {
  value = tostring(local.temporal_self_hosted)
}

output "temporal_rds_master_secret_arn" {
  value = local.temporal_count == 1 ? aws_db_instance.temporal[0].master_user_secret[0].secret_arn : ""
}

output "temporal_rds_ca_pem" {
  value = local.temporal_count == 1 ? local.rds_root_ca[var.aws_region] : ""
}

output "temporal_rds_connect_addr" {
  value = local.temporal_count == 1 ? "${aws_db_instance.temporal[0].address}:${aws_db_instance.temporal[0].port}" : ""
}

output "temporal_web_host" {
  value = local.temporal_self_hosted ? local.temporal_web_host : ""
}

output "temporal_server_image_tag" {
  value = local.temporal_server_image_tag
}

output "temporal_admin_tools_image_tag" {
  value = local.temporal_admin_tools_image_tag
}

# --- Zitadel ---
output "zitadel_self_hosted_enabled" {
  value = tostring(local.zitadel_self_hosted)
}

output "zitadel_provision_role_arn" {
  value = local.zitadel_count == 1 ? aws_iam_role.zitadel_provision[0].arn : ""
}

output "zitadel_state_bucket" {
  value = local.zitadel_count == 1 ? aws_s3_bucket.zitadel_state[0].id : ""
}

output "zitadel_idp_saml_metadata_xml_base64" {
  value     = var.kubernetes_owner == "helm" ? local.saml_metadata_xml_base64_effective : ""
  sensitive = true
}

locals {
  service_cidr = one(data.aws_eks_cluster.primary.kubernetes_network_config[*].service_ipv4_cidr)
  # Kubernetes keeps the low band of the service CIDR, min(max(16, size/16), 256)
  # addresses, for static ClusterIPs; .1 is the API server, .10 kube-dns.
  service_static_band = min(max(16, pow(2, 32 - tonumber(split("/", local.service_cidr)[1])) / 16), 256)
}

# The provisioner's Terraform provider dials Zitadel's public host, so the pod
# maps that host to the Service via hostAliases. The chart can't know a dynamic
# ClusterIP at render time, so the Service gets this fixed one.
output "zitadel_service_cluster_ip" {
  value = local.zitadel_self_hosted ? cidrhost(local.service_cidr, 11 + parseint(substr(sha256(var.instance_id), 0, 6), 16) % (local.service_static_band - 11)) : ""
}

resource "terraform_data" "kubernetes_owner_guard" {
  count = 1 - local.k8s

  lifecycle {
    precondition {
      condition     = !var.efs_iam_auth_enforced || var.efs_csi_node_role_arn != ""
      error_message = "kubernetes_owner = \"helm\" with efs_iam_auth_enforced needs efs_csi_node_role_arn: the cluster's efs-csi-node-sa is not readable from here."
    }
    precondition {
      condition     = !var.aws_microvm_managed_image_enabled
      error_message = "aws_microvm_managed_image_enabled needs kubernetes_owner = \"terraform\": its publisher Job writes the release manifest this module reads back in the same apply."
    }
    # No cell readiness markers here: the BYOK plan installs ECK and the
    # observability stack as Helm resources the instance chart depends on, and
    # its cell always enforces NetworkPolicy (vpc-cni enableNetworkPolicy).
  }
}

# These gained count = local.k8s. Explicit moves keep BYOC state in place: the
# implicit move missed eso_secret_store on Terraform 1.12, and its replace
# deleted the RDS credential Secrets until ESO re-synced them.
moved {
  from = kubernetes_job_v1.create_databases
  to   = kubernetes_job_v1.create_databases[0]
}

moved {
  from = kubernetes_secret_v1.redis_auth
  to   = kubernetes_secret_v1.redis_auth[0]
}

moved {
  from = kubernetes_service_account_v1.eso
  to   = kubernetes_service_account_v1.eso[0]
}

moved {
  from = kubectl_manifest.eso_secret_store
  to   = kubectl_manifest.eso_secret_store[0]
}

moved {
  from = kubectl_manifest.external_secret_db_credentials
  to   = kubectl_manifest.external_secret_db_credentials[0]
}

moved {
  from = kubernetes_storage_class_v1.efs_pavo
  to   = kubernetes_storage_class_v1.efs_pavo[0]
}

moved {
  from = kubectl_manifest.instance_namespace
  to   = kubectl_manifest.instance_namespace[0]
}
