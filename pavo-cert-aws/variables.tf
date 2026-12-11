variable "aws_region" {
  description = "Cell region (certificate must live in the NLB's region)."
  type        = string
}

variable "instance_id" {
  description = "Omnistrate instance ID; tag only."
  type        = string
}

variable "eks_cluster_name" {
  description = "Cell cluster (hc-*); names the /pavo/cells/<cluster> gate path."
  type        = string
}

variable "require_cell_bootstrap" {
  description = "Strict posture: require pavo-bootstrap-aws on the cell, which creates the ACM interface endpoint an in-cell runner needs. false when this runs from Omnistrate's control plane (BYOK), outside the VPC."
  type        = bool
  default     = true
}

variable "customer_name" {
  description = "Customer identifier; derives <customer_name>.<base_domain> hostnames."
  type        = string
}

variable "resource_tags" {
  description = "Customer tags for every AWS resource: comma-separated key=value pairs. Pavo's keys win on collision."
  type        = string
  default     = ""
  validation {
    condition = alltrue([for kv in split(",", var.resource_tags) : trimspace(kv) == "" || (
      can(regex("^[A-Za-z0-9 +._:/@-]{1,128}=[A-Za-z0-9 +._:/=@-]{0,256}$", trimspace(kv))) && !startswith(lower(trimspace(kv)), "aws:")
    )])
    error_message = "resource_tags: comma-separated key=value pairs, AWS tag characters only, no aws: keys."
  }
}

variable "base_domain" {
  description = "Fallback base domain when app_domain is empty."
  type        = string
  default     = "pavoai.dev"
}

variable "app_domain" {
  description = "Frontend host; API at api.<app_domain>. Empty derives <customer_name>.<base_domain>."
  type        = string
  default     = ""
  validation {
    condition     = var.app_domain == "" || can(regex("^[a-z0-9.-]+\\.[a-z]{2,}$", var.app_domain))
    error_message = "app_domain must be a bare DNS name (no scheme, no trailing dot)."
  }
}

variable "auth_hostname" {
  description = "Self-hosted Zitadel host. Empty derives auth.<customer_name>.<base_domain>."
  type        = string
  default     = ""
}

variable "observability_grafana_host" {
  description = "Grafana is served at grafana.<this>. Empty adds no Grafana name."
  type        = string
  default     = ""
  validation {
    condition     = var.observability_grafana_host == "" || can(regex("^[a-z0-9.-]+\\.[a-z]{2,}$", var.observability_grafana_host))
    error_message = "observability_grafana_host must be a bare DNS name (no scheme, no trailing dot)."
  }
}

variable "network_posture" {
  description = "standard | strict. Only strict requests the edge certificate."
  type        = string
  default     = "standard"
  validation {
    condition     = contains(["standard", "strict"], var.network_posture)
    error_message = "network_posture must be either \"standard\" or \"strict\"."
  }
}
