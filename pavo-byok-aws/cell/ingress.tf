locals {
  ingress_prefix_list_ids = [for s in split(",", var.ingress_source_prefix_list_ids) : trimspace(s) if trimspace(s) != ""]

  # The customer's networks, plus the cell's nodes and pods (cluster primary SG):
  # capability-proxy calls the API through its public host.
  ingress_sources = merge(
    { for id in local.ingress_prefix_list_ids : id => {
      cidr_ipv4 = null, prefix_list_id = id, referenced_security_group_id = null
    } },
    { cell = { cidr_ipv4 = null, prefix_list_id = null, referenced_security_group_id = module.eks.cluster_primary_security_group_id } },
  )

  ingress_rules = merge([for port in [80, 443] : {
    for k, s in local.ingress_sources : "${port}/${k}" => merge(s, { port = port })
  }]...)
}

# Unknown, unshared or IPv6 IDs fail the plan here. Plural data source: the
# singular one also reads entries (ec2:GetManagedPrefixListEntries, not granted).
data "aws_ec2_managed_prefix_lists" "ingress_source" {
  filter {
    name   = "prefix-list-id"
    values = local.ingress_prefix_list_ids
  }
  filter {
    name   = "address-family"
    values = ["IPv4"]
  }

  lifecycle {
    postcondition {
      condition     = length(setsubtract(local.ingress_prefix_list_ids, self.ids)) == 0
      error_message = "Not IPv4 prefix lists owned by or shared with this account: ${join(", ", setsubtract(local.ingress_prefix_list_ids, self.ids))}."
    }
  }
}

# Frontend SG of the ingress NLB (ingress-nginx aws-load-balancer-security-groups).
resource "aws_security_group" "ingress" {
  name        = "${var.cell_name}-ingress"
  description = "Ingress NLB frontend"
  vpc_id      = local.vpc_id
  tags        = { Name = "${var.cell_name}-ingress" }
}

resource "aws_vpc_security_group_ingress_rule" "ingress" {
  for_each = local.ingress_rules

  security_group_id = aws_security_group.ingress.id
  ip_protocol       = "tcp"
  from_port         = each.value.port
  to_port           = each.value.port
  prefix_list_id    = each.value.prefix_list_id
  cidr_ipv4         = each.value.cidr_ipv4

  referenced_security_group_id = each.value.referenced_security_group_id
}

# NLB to targets and health checks: nodes and pods carry the cluster primary SG.
resource "aws_vpc_security_group_egress_rule" "ingress" {
  security_group_id            = aws_security_group.ingress.id
  ip_protocol                  = "tcp"
  from_port                    = 0
  to_port                      = 65535
  referenced_security_group_id = module.eks.cluster_primary_security_group_id
}

# NLB to NodePorts and their health checks. Terraform owns this rule, so the LB
# controller needs no write access to the cluster SG that data stores trust.
resource "aws_vpc_security_group_ingress_rule" "nlb_to_nodes" {
  security_group_id            = module.eks.cluster_primary_security_group_id
  description                  = "Ingress NLB to NodePorts"
  ip_protocol                  = "tcp"
  from_port                    = 30000
  to_port                      = 32767
  referenced_security_group_id = aws_security_group.ingress.id
}
