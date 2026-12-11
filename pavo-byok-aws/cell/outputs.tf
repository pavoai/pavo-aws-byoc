output "cluster_name" {
  value = module.eks.cluster_name
}

output "cluster_arn" {
  value = module.eks.cluster_arn
}

output "cluster_primary_security_group_id" {
  description = "Node and pod SG. Data stores admit it by reference."
  value       = module.eks.cluster_primary_security_group_id
}

output "oidc_provider_arn" {
  description = "IRSA provider for Pavo workload roles."
  value       = module.eks.oidc_provider_arn
}

output "pod_subnets_by_zone" {
  description = "ENIConfig per zone: pods on a node in that zone get IPs from this subnet."
  value       = { for zone, ids in local.pod_subnets_by_zone : zone => ids[0] }
}

output "node_role_arn" {
  value = aws_iam_role.node.arn
}

output "agent_installer_instance_id" {
  description = "Debug a cell stuck in PENDING with: aws ec2 get-console-output --instance-id <id>"
  value       = aws_instance.agent_installer.id
}

# --- Inputs of the cell Helm resources and pavoInfra (BYOK) ---
output "eso_role_arn" {
  value = aws_iam_role.eso.arn
}

output "lb_controller_role_arn" {
  value = aws_iam_role.lb_controller.arn
}

output "ingress_security_group_id" {
  description = "ingress-nginx NLB frontend SG."
  value       = aws_security_group.ingress.id
}

output "lb_resource_tags" {
  description = "ingress-nginx's aws-load-balancer-additional-resource-tags value. Never empty: the controller rejects an empty one."
  value       = join(",", [for k, v in local.cell_tags : "${k}=${v}"])
}

output "efs_csi_role_arn" {
  description = "pavoInfra efs_csi_node_role_arn: the EFS file system policy names it."
  value       = aws_iam_role.efs_csi.arn
}

output "vpc_id" {
  value = local.vpc_id
}

output "vpc_cidr_block" {
  description = "Observability egress NetworkPolicy: in-VPC Kubernetes API access."
  value       = data.aws_vpc.cell.cidr_block
}

output "service_ipv4_cidr" {
  description = "Observability egress NetworkPolicy: the API server's Service ClusterIP."
  value       = module.eks.cluster_service_cidr
}

output "region" {
  value = var.region
}

output "account_id" {
  value = data.aws_caller_identity.current.account_id
}

output "oidc_issuer" {
  description = "pavoInfra eks_oidc_provider: the issuer without its scheme."
  value       = local.oidc_issuer
}
