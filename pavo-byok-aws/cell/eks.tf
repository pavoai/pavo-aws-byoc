locals {
  node_subnet_ids      = [for s in split(",", var.node_subnet_ids) : trimspace(s) if trimspace(s) != ""]
  pod_subnet_ids       = [for s in split(",", var.pod_subnet_ids) : trimspace(s) if trimspace(s) != ""]
  admin_principal_arns = [for s in split(",", var.admin_principal_arns) : trimspace(s) if trimspace(s) != ""]
  # Immutable after create; the customer stack scopes cell IAM writes to it.
  iam_path             = "/pavo-cell/"
  permissions_boundary = "arn:${data.aws_partition.current.partition}:iam::${data.aws_caller_identity.current.account_id}:policy/${var.permissions_boundary_name}"

  vpc_id = data.aws_subnet.node[local.node_subnet_ids[0]].vpc_id

  resource_tags = { for kv in split(",", var.resource_tags) :
    trimspace(split("=", kv)[0]) => trimspace(join("=", slice(split("=", kv), 1, length(split("=", kv))))) if trimspace(kv) != ""
  }
  # Provider default tags reach Terraform resources only; nodes, their volumes
  # and ENIs, pod ENIs, PVs and the NLB get these through the paths below.
  cell_tags = merge(local.resource_tags, {
    "pavo.ai/cell"          = var.cell_name
    "omnistrate-deployment" = var.deployment_id
  })

  # ENIConfig names are zone names (ENI_CONFIG_LABEL_DEF below).
  pod_subnets_by_zone = { for s in data.aws_subnet.pod : s.availability_zone => s.id... }

  node_volume = {
    encrypted             = true
    kms_key_id            = var.kms_key_arn
    volume_type           = "gp3"
    delete_on_termination = true
  }

  # Pinned so a cellInfra run (e.g. a prefix-list modify) never upgrades the
  # add-ons or rolls the nodes. Bump all three together: add-ons from
  # aws eks describe-addon-versions --kubernetes-version <v>; Bottlerocket
  # release from /aws/service/bottlerocket/aws-k8s-<v>/<arch>/latest/image_version.
  kubernetes_version = "1.36"
  addon_versions = {
    vpc-cni            = "v1.23.3-eksbuild.3"
    kube-proxy         = "v1.36.0-eksbuild.71"
    coredns            = "v1.14.7-eksbuild.42"
    aws-ebs-csi-driver = "v1.69.0-eksbuild.1"
    aws-efs-csi-driver = "v4.0.0-eksbuild.1"
  }
  bottlerocket_release_version = "1.70.0-59b0684a"
}

data "aws_partition" "current" {}
data "aws_caller_identity" "current" {}

data "aws_subnet" "pod" {
  for_each = toset(local.pod_subnet_ids)
  id       = each.value
}

data "aws_subnet" "node" {
  for_each = toset(local.node_subnet_ids)
  id       = each.value

  lifecycle {
    postcondition {
      condition     = alltrue([for s in data.aws_subnet.pod : s.vpc_id == self.vpc_id])
      error_message = "Every pod subnet must be in the node subnets' VPC ${self.vpc_id}."
    }
    postcondition {
      condition     = length(lookup(local.pod_subnets_by_zone, self.availability_zone, [])) == 1
      error_message = "Zone ${self.availability_zone} (node subnet ${self.id}) needs exactly one pod subnet."
    }
  }
}

data "aws_vpc" "cell" {
  id = local.vpc_id
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name                = var.cell_name
  kubernetes_version  = local.kubernetes_version
  vpc_id              = local.vpc_id
  subnet_ids          = local.node_subnet_ids
  deletion_protection = var.deletion_protection

  # Private only. The agent dials out, and the installer VM runs inside the VPC.
  endpoint_public_access  = false
  endpoint_private_access = true
  # This SG is on the control-plane ENIs only; the primary SG would also open nodes and pods.
  security_group_additional_rules = {
    customer_networks_443 = {
      description     = "Customer networks to the API"
      protocol        = "tcp"
      from_port       = 443
      to_port         = 443
      type            = "ingress"
      prefix_list_ids = local.ingress_prefix_list_ids
    }
  }

  authentication_mode = "API"
  # The customer role that runs this module never calls the Kubernetes API.
  enable_cluster_creator_admin_permissions = false
  access_entries = merge(
    # Keyed by ARN so reordering the list doesn't recreate entries.
    { for arn in toset(local.admin_principal_arns) : "admin-${arn}" => {
      principal_arn       = arn
      policy_associations = { admin = { policy_arn = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy", access_scope = { type = "cluster" } } }
    } },
    {
      agent-installer = {
        principal_arn       = aws_iam_role.installer.arn
        policy_associations = { admin = { policy_arn = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy", access_scope = { type = "cluster" } } }
      }
    },
  )

  iam_role_name                 = "${var.cell_name}-cluster"
  iam_role_use_name_prefix      = false
  iam_role_path                 = local.iam_path
  encryption_policy_path        = local.iam_path
  iam_role_permissions_boundary = local.permissions_boundary

  create_kms_key    = false
  encryption_config = { provider_key_arn = var.kms_key_arn }
  # Needs the key policy's CloudWatch Logs statement (README "Cell KMS key").
  cloudwatch_log_group_kms_key_id = var.kms_key_arn

  # ENIConfigs set no securityGroups, so pod ENIs inherit the node's: the
  # cluster primary SG, which RDS/Redis/EFS admit by reference.
  create_node_security_group = false

  addons = { for name, a in {
    vpc-cni = {
      before_compute           = true
      service_account_role_arn = aws_iam_role.vpc_cni.arn
      configuration_values = jsonencode({
        enableNetworkPolicy = "true"
        env = {
          AWS_VPC_K8S_CNI_CUSTOM_NETWORK_CFG = "true"
          ENI_CONFIG_LABEL_DEF               = "topology.kubernetes.io/zone"
          # Custom networking takes the primary ENI out of the pod pool; without
          # prefixes small nodes run out of IPs below kubelet max-pods.
          ENABLE_PREFIX_DELEGATION = "true"
          WARM_PREFIX_TARGET       = "1"
          ADDITIONAL_ENI_TAGS      = jsonencode(local.cell_tags)
        }
        eniConfig = {
          create  = true
          region  = var.region
          subnets = { for zone, ids in local.pod_subnets_by_zone : zone => { id = ids[0] } }
        }
      })
    }
    # aws-node reaches the API through the kubernetes Service, so nodes need
    # kube-proxy to go Ready.
    kube-proxy = { before_compute = true }
    coredns    = {}
    # Host network: the node plugin reads IMDS at hop limit 1 to count each
    # node's ENIs and volumes. It is privileged on the host anyway. The EFS
    # node holds host port 9809, so the registrar health port moves.
    aws-ebs-csi-driver = {
      service_account_role_arn = aws_iam_role.ebs_csi.arn
      configuration_values = jsonencode({
        controller = { extraVolumeTags = local.cell_tags }
        node       = { hostNetwork = true, metadataSources = "imds" }
        sidecars   = { nodeDriverRegistrar = { healthPort = 9811 } }
      })
    }
    aws-efs-csi-driver = { service_account_role_arn = aws_iam_role.efs_csi.arn }
  } : name => merge(a, { addon_version = local.addon_versions[name] }) }

  eks_managed_node_groups = {
    for name, g in var.node_groups : name => {
      ami_type                       = g.ami_type
      use_latest_ami_release_version = false
      ami_release_version            = local.bottlerocket_release_version
      instance_types                 = g.instance_types
      min_size                       = g.min_size
      max_size                       = g.max_size
      desired_size                   = g.desired_size
      subnet_ids                     = local.node_subnet_ids
      # The BYOK plan's charts select their pool by this label.
      labels = merge(g.labels, { "pavo.ai/node-pool" = name })
      taints = g.taints

      # Instances, their volumes and primary ENIs.
      launch_template_tags = local.cell_tags

      create_iam_role                       = false
      iam_role_arn                          = aws_iam_role.node.arn
      attach_cluster_primary_security_group = true
      create_security_group                 = false

      # Hop limit 1: only host-network pods get an IMDS token, so other pods
      # can't use the node role.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }

      # Bottlerocket: xvda = OS, xvdb = containers. Both on the cell key, so the
      # account-wide EBS default needs no change.
      block_device_mappings = {
        xvda = { device_name = "/dev/xvda", ebs = merge(local.node_volume, { volume_size = 4 }) }
        xvdb = { device_name = "/dev/xvdb", ebs = merge(local.node_volume, { volume_size = g.data_volume_gb }) }
      }
    }
  }
}

resource "aws_iam_role" "node" {
  name                 = "${var.cell_name}-node"
  path                 = local.iam_path
  permissions_boundary = local.permissions_boundary
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy_attachment" "node" {
  for_each = toset([
    "AmazonEKSWorkerNodePolicy",
    "AmazonEC2ContainerRegistryPullOnly",
  ])
  role       = aws_iam_role.node.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/${each.value}"
}

# IRSA for the add-ons.
locals {
  oidc_issuer = replace(module.eks.cluster_oidc_issuer_url, "https://", "")
  irsa_service_accounts = {
    vpc_cni = ["kube-system:aws-node"]
    ebs     = ["kube-system:ebs-csi-controller-sa"]
    efs     = ["kube-system:efs-csi-controller-sa", "kube-system:efs-csi-node-sa"]
    # The agent's in-cell Terraform pods run as the agent's service account.
    agent_terraform = ["${var.agent_namespace}:${local.agent_service_account}"]
    # Helm add-ons (addons_iam.tf).
    eso           = ["external-secrets:external-secrets"]
    lb_controller = ["kube-system:aws-load-balancer-controller"]
  }
}

data "aws_iam_policy_document" "irsa_trust" {
  for_each = local.irsa_service_accounts

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [module.eks.oidc_provider_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "${local.oidc_issuer}:sub"
      values   = [for sa in each.value : "system:serviceaccount:${sa}"]
    }
  }
}

resource "aws_iam_role" "vpc_cni" {
  name                 = "${var.cell_name}-vpc-cni"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["vpc_cni"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "vpc_cni" {
  role       = aws_iam_role.vpc_cni.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/AmazonEKS_CNI_Policy"
}

resource "aws_iam_role" "ebs_csi" {
  name                 = "${var.cell_name}-ebs-csi"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["ebs"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"
}

# PVCs on the cell key (StorageClass kmsKeyId).
moved {
  from = aws_iam_role_policy.ebs_csi_kms[0]
  to   = aws_iam_role_policy.ebs_csi_kms
}

resource "aws_iam_role_policy" "ebs_csi_kms" {
  name = "cell-kms"
  role = aws_iam_role.ebs_csi.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = ["kms:CreateGrant", "kms:ListGrants", "kms:RevokeGrant"]
        Resource  = var.kms_key_arn
        Condition = { Bool = { "kms:GrantIsForAWSResource" = "true" } }
      },
      {
        Effect   = "Allow"
        Action   = ["kms:Encrypt", "kms:Decrypt", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource = var.kms_key_arn
      },
    ]
  })
}

resource "aws_iam_role" "efs_csi" {
  name                 = "${var.cell_name}-efs-csi"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["efs"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_iam_role_policy_attachment" "efs_csi" {
  role       = aws_iam_role.efs_csi.name
  policy_arn = "arn:${data.aws_partition.current.partition}:iam::aws:policy/service-role/AmazonEFSCSIDriverPolicy"
}
