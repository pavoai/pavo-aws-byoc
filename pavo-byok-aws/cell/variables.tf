variable "deployment_id" {
  description = "Omnistrate instance ID ($sys.id)."
  type        = string
}

variable "cell_name" {
  description = "EKS cluster name = the BYOC on-prem account's --cluster-name. Prefixes every IAM role, which the customer role is scoped to (pavo-*)."
  type        = string

  validation {
    # Longest derived IAM name is "<cell_name>-agent-installer" (64 max).
    condition     = can(regex("^pavo-[a-z0-9-]{1,30}[a-z0-9]$", var.cell_name))
    error_message = "cell_name must start with pavo-, be 7-36 lowercase letters, digits or hyphens, and not end with a hyphen."
  }
}

variable "region" {
  description = "AWS region of the customer VPC."
  type        = string
}

variable "node_subnet_ids" {
  description = "Comma-separated customer subnets for nodes and the EKS control plane ENIs (routable range)."
  type        = string

  validation {
    # EKS needs subnets in at least two zones.
    condition = length([for s in split(",", var.node_subnet_ids) : s if trimspace(s) != ""]) >= 2 && alltrue([
      for s in split(",", var.node_subnet_ids) : trimspace(s) == "" || can(regex("^subnet-[0-9a-f]+$", trimspace(s)))
    ])
    error_message = "node_subnet_ids needs at least two subnet IDs (subnet-...)."
  }
}

variable "pod_subnet_ids" {
  description = "Comma-separated customer subnets for pod IPs (non-routable range, e.g. 100.64.0.0/10). Exactly one per node-subnet zone."
  type        = string

  validation {
    condition = length([for s in split(",", var.pod_subnet_ids) : s if trimspace(s) != ""]) >= 1 && alltrue([
      for s in split(",", var.pod_subnet_ids) : trimspace(s) == "" || can(regex("^subnet-[0-9a-f]+$", trimspace(s)))
    ])
    error_message = "pod_subnet_ids needs at least one subnet ID (subnet-...)."
  }
}

variable "kms_key_arn" {
  description = "Cell CMK (cell_kms_key_arn) for EKS secrets and node EBS volumes. Key requirements: README."
  type        = string

  validation {
    # Key ARN, not alias: the boundary and key grants match the key ARN only.
    condition     = can(regex("^arn:aws[a-z-]*:kms:[a-z0-9-]+:[0-9]{12}:key/[A-Za-z0-9-]+$", var.kms_key_arn))
    error_message = "kms_key_arn must be a KMS key ARN (arn:...:key/<id>, not an alias)."
  }
}

variable "permissions_boundary_name" {
  description = "Managed policy from the customer stack (fixed name there). Every role this module creates carries it; the customer role can't create one without it."
  type        = string
  default     = "omnistrate-pavo-cell-boundary"
}

variable "ingress_source_prefix_list_ids" {
  description = "Comma-separated managed prefix lists (IPv4, owned or shared) of the networks users and admins connect from. Only they, plus the cell's own nodes and pods, reach the ingress NLB on 80/443; they also reach the EKS API on 443. Required: a list holding 0.0.0.0/0 is the only way to open the NLB to everyone."
  type        = string

  validation {
    condition     = length([for s in split(",", var.ingress_source_prefix_list_ids) : s if trimspace(s) != ""]) > 0
    error_message = "ingress_source_prefix_list_ids needs at least one prefix list ID."
  }
}

variable "deletion_protection" {
  description = "EKS deletion protection. Set false before deleting the deployment."
  type        = bool
  default     = true
}

variable "admin_principal_arns" {
  description = "Comma-separated IAM principals that get cluster-admin access entries (customer ops, Pavo break-glass). The API is private: they connect from ingress_source_prefix_list_ids."
  type        = string
  default     = ""
}

variable "node_groups" {
  description = "EKS managed node groups, Bottlerocket. Every group spans all node subnets."
  type = map(object({
    instance_types = list(string)
    ami_type       = optional(string, "BOTTLEROCKET_x86_64")
    min_size       = number
    max_size       = number
    desired_size   = number
    data_volume_gb = optional(number, 100)
    labels         = optional(map(string), {})
    taints = optional(map(object({
      key    = string
      value  = optional(string)
      effect = string
    })), {})
  }))
  # Keys are the pavo.ai/node-pool label values the BYOK plan selects.
  default = {
    general     = { instance_types = ["t3.2xlarge"], min_size = 2, max_size = 6, desired_size = 2 }
    exec-runner = { instance_types = ["m5.4xlarge"], min_size = 1, max_size = 2, desired_size = 1 }
  }

  validation {
    # eks.tf pins a Bottlerocket release.
    condition     = alltrue([for g in var.node_groups : startswith(g.ami_type, "BOTTLEROCKET_")])
    error_message = "node_groups ami_type must be a BOTTLEROCKET_* type."
  }
}

variable "agent_chart_repository" {
  description = "$sys.deploymentCell.customerDeploymentCell.agent.chart.repository"
  type        = string
}

variable "agent_chart_version" {
  description = "$sys.deploymentCell.customerDeploymentCell.agent.chart.version"
  type        = string
}

variable "agent_namespace" {
  description = "$sys.deploymentCell.customerDeploymentCell.agent.namespace"
  type        = string
  default     = "dataplane-agent"
}

variable "agent_release_name" {
  description = "$sys.deploymentCell.customerDeploymentCell.agent.releaseName"
  type        = string
  default     = "dp-agent"
}

variable "agent_helm_values_base64" {
  description = "$sys.deploymentCell.customerDeploymentCell.agent.helmValuesBase64. Holds the agent's client key."
  type        = string
  sensitive   = true
}

variable "agent_registry_host" {
  description = "Private agent registry host. Empty = public registry; the other agent_registry_* are then ignored."
  type        = string
  default     = ""
}

variable "agent_registry_username" {
  description = "Username for helm registry login to agent_registry_host (the install kit's install.sh)."
  type        = string
  default     = ""
}

variable "agent_registry_password" {
  description = "Password for that login. Reaches the installer through the agent install secret, not user data."
  type        = string
  default     = ""
  sensitive   = true
}

variable "agent_registry_docker_config_json_base64" {
  description = "Base64 .dockerconfigjson for the agent's image pull secret. Reaches the installer through the agent install secret."
  type        = string
  default     = ""
  sensitive   = true
}

variable "agent_registry_pull_secret_name" {
  description = "Name of the image pull secret the agent chart references, created in agent_namespace."
  type        = string
  default     = ""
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

  validation {
    condition     = length(distinct([for kv in split(",", var.resource_tags) : trimspace(split("=", kv)[0]) if trimspace(kv) != ""])) == length([for kv in split(",", var.resource_tags) : trimspace(split("=", kv)[0]) if trimspace(kv) != ""])
    error_message = "resource_tags: each key at most once."
  }

  validation {
    # The customer stack reads managed_by=pavo as an instance-owned role and denies the cell role writes to it.
    condition     = !contains([for kv in split(",", var.resource_tags) : trimspace(split("=", kv)[0]) if trimspace(kv) != ""], "managed_by")
    error_message = "resource_tags: managed_by is reserved for Pavo."
  }
}
