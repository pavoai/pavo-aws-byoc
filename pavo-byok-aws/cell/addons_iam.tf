# IRSA roles for the cell add-ons the plan installs as Helm resources.

# ESO controller's ambient identity, as pavo-bootstrap-aws/main.tf: the IRSA
# annotation injects AWS_STS_REGIONAL_ENDPOINTS=regional for its STS calls.
# Secret reads go through per-instance roles behind namespaced SecretStores, so
# this role grants nothing; the Deny overrides key policies naming it.
resource "aws_iam_role" "eso" {
  name                 = "pavo-eso-${var.cell_name}"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["eso"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_iam_role_policy" "eso" {
  name = "pavo-eso-policy-${var.cell_name}"
  role = aws_iam_role.eso.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid      = "DenySecretRead"
      Effect   = "Deny"
      Action   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret", "kms:Decrypt"]
      Resource = "*"
    }]
  })
}

# AWS Load Balancer Controller, for ingress-nginx's NLB (the aws-load-balancer-*
# Service annotations). Network Load Balancer path only: no ALB, WAF, Shield or
# Cognito actions. The cell boundary caps it to EC2 and ELB anyway.
resource "aws_iam_role" "lb_controller" {
  name                 = "${var.cell_name}-lb-controller"
  path                 = local.iam_path
  assume_role_policy   = data.aws_iam_policy_document.irsa_trust["lb_controller"].json
  permissions_boundary = local.permissions_boundary
}

resource "aws_iam_role_policy" "lb_controller" {
  name = "nlb"
  role = aws_iam_role.lb_controller.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "Read"
        Effect   = "Allow"
        Action   = ["ec2:Describe*", "ec2:GetSecurityGroupsForVpc", "elasticloadbalancing:Describe*"]
        Resource = "*"
      },
      {
        Sid       = "CreateLoadBalancers"
        Effect    = "Allow"
        Action    = ["elasticloadbalancing:CreateLoadBalancer", "elasticloadbalancing:CreateTargetGroup"]
        Resource  = "*"
        Condition = { StringEquals = { "aws:RequestTag/elbv2.k8s.aws/cluster" = var.cell_name } }
      },
      {
        # The controller tags load balancers, target groups and listeners at create.
        Sid    = "ManageOwnLoadBalancers"
        Effect = "Allow"
        Action = [
          "elasticloadbalancing:DeleteLoadBalancer", "elasticloadbalancing:ModifyLoadBalancerAttributes",
          "elasticloadbalancing:SetSecurityGroups", "elasticloadbalancing:SetSubnets",
          "elasticloadbalancing:CreateListener", "elasticloadbalancing:DeleteListener",
          "elasticloadbalancing:ModifyListener", "elasticloadbalancing:ModifyListenerAttributes",
          "elasticloadbalancing:AddListenerCertificates", "elasticloadbalancing:RemoveListenerCertificates",
          "elasticloadbalancing:DeleteTargetGroup",
          "elasticloadbalancing:ModifyTargetGroup", "elasticloadbalancing:ModifyTargetGroupAttributes",
          "elasticloadbalancing:RegisterTargets", "elasticloadbalancing:DeregisterTargets",
        ]
        Resource  = "*"
        Condition = { StringEquals = { "aws:ResourceTag/elbv2.k8s.aws/cluster" = var.cell_name } }
      },
      {
        # AddTags matches aws:ResourceTag on the tags it adds, so a ResourceTag
        # condition alone would let it tag a foreign resource into scope.
        Sid      = "TagOwnLoadBalancers"
        Effect   = "Allow"
        Action   = ["elasticloadbalancing:AddTags", "elasticloadbalancing:RemoveTags"]
        Resource = "*"
        Condition = {
          StringEquals = { "aws:ResourceTag/elbv2.k8s.aws/cluster" = var.cell_name }
          Null         = { "aws:RequestTag/elbv2.k8s.aws/cluster" = "true" }
        }
      },
      {
        Sid      = "TagLoadBalancersOnCreate"
        Effect   = "Allow"
        Action   = "elasticloadbalancing:AddTags"
        Resource = "*"
        Condition = {
          StringEquals = { "aws:RequestTag/elbv2.k8s.aws/cluster" = var.cell_name }
          Null         = { "elasticloadbalancing:CreateAction" = "false" }
        }
      },
      {
        # Security groups the controller creates for a load balancer that names none.
        Sid       = "CreateSecurityGroup"
        Effect    = "Allow"
        Action    = "ec2:CreateSecurityGroup"
        Resource  = "arn:${data.aws_partition.current.partition}:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:security-group/*"
        Condition = { StringEquals = { "aws:RequestTag/elbv2.k8s.aws/cluster" = var.cell_name } }
      },
      {
        Sid      = "CreateSecurityGroupInCellVpc"
        Effect   = "Allow"
        Action   = "ec2:CreateSecurityGroup"
        Resource = data.aws_vpc.cell.arn
      },
      {
        Sid       = "TagSecurityGroupOnCreate"
        Effect    = "Allow"
        Action    = "ec2:CreateTags"
        Resource  = "arn:${data.aws_partition.current.partition}:ec2:*:*:security-group/*"
        Condition = { StringEquals = { "ec2:CreateAction" = "CreateSecurityGroup" } }
      },
      {
        # Only its own groups, never data-store or customer SGs in the VPC.
        Sid    = "ManageOwnSecurityGroups"
        Effect = "Allow"
        Action = [
          "ec2:DeleteSecurityGroup", "ec2:AuthorizeSecurityGroupIngress", "ec2:RevokeSecurityGroupIngress",
          "ec2:CreateTags", "ec2:DeleteTags",
        ]
        Resource  = "arn:${data.aws_partition.current.partition}:ec2:*:*:security-group/*"
        Condition = { StringEquals = { "aws:ResourceTag/elbv2.k8s.aws/cluster" = var.cell_name } }
      },
      {
        Sid       = "ServiceLinkedRole"
        Effect    = "Allow"
        Action    = "iam:CreateServiceLinkedRole"
        Resource  = "*"
        Condition = { StringEquals = { "iam:AWSServiceName" = "elasticloadbalancing.amazonaws.com" } }
      },
    ]
  })
}
