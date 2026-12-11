# AWS identity for Terraform the agent runs inside the cell. Its tf-executor
# pods use the agent's service account, so the installer annotates that account
# with this role. It has no AWS permissions: its access entry gives view on the
# cluster, and EKS auth (aws eks get-token) needs none.
locals {
  agent_service_account = yamldecode(base64decode(var.agent_helm_values_base64)).serviceAccount.name
}

resource "aws_iam_role" "agent_terraform" {
  name                 = "${var.cell_name}-agent-terraform"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["agent_terraform"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_eks_access_entry" "agent_terraform" {
  cluster_name  = module.eks.cluster_name
  principal_arn = aws_iam_role.agent_terraform.arn
}

resource "aws_eks_access_policy_association" "agent_terraform" {
  cluster_name  = module.eks.cluster_name
  principal_arn = aws_iam_role.agent_terraform.arn
  policy_arn    = "arn:${data.aws_partition.current.partition}:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"

  access_scope {
    type = "cluster"
  }

  depends_on = [aws_eks_access_entry.agent_terraform]
}
