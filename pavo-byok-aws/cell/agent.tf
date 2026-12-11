# The EKS API is private, and this module runs on Omnistrate's control plane,
# outside the customer network. So a one-shot VM inside the VPC installs the
# dataplane agent, then stops itself. Same role as cloud-init in Omnistrate's
# terraform-byok k3s example. Agent upgrades go through the control plane once
# the agent is connected.
locals {
  installer_name      = "${var.cell_name}-agent-installer"
  install_secret_name = "${var.cell_name}-agent-install"
  private_agent       = var.agent_registry_host != ""

  helm_version    = "v3.22.1"
  helm_sha256     = "4c29e286b279d170fa048ddfc3e4e83dcd069ca9c52102766ba672d7149e694d" # linux-arm64
  kubectl_version = "v1.36.7"
  kubectl_sha256  = "4e83edb4cc75beae9dc7cfb42be71899d5397a7b6a2384fbe1ae163d4f544aaf" # linux-arm64

  # Both files come from Pavo's artifact store, not get.helm.sh / dl.k8s.io:
  # installer_tools in scripts/artifact-plane/artifact-plane-config.json (CI
  # keeps it equal to the pins above). One layer, fetched through the ECR API.
  tools_registry_id = "493807289773"
  tools_region      = "us-east-2"
  tools_repository  = "omnistrate/images/pavo/agent-installer-tools"
  tools_tag         = "helm-${local.helm_version}-kubectl-${local.kubectl_version}-arm64"
  helm_file         = "helm-${local.helm_version}-linux-arm64.tar.gz"

  # Omnistrate stages only .tf files, so the script lives here. Bash variables
  # are written without braces so Terraform leaves them alone.
  installer_script = <<-EOT
    #!/bin/bash
    exec > >(tee -a /var/log/pavo-agent-install.log /dev/console) 2>&1
    umask 077
    cat > /root/pavo-agent-install.sh <<'SCRIPT'
    set -euo pipefail
    trap 'echo "pavo-agent-install: failed at line $LINENO"' ERR
    work=$(mktemp -d)
    trap 'cd / && rm -rf "$work"' EXIT
    cd "$work"

    ecr() {
      aws ecr "$@" --region ${local.tools_region} --registry-id ${local.tools_registry_id} \
        --repository-name ${local.tools_repository}
    }
    layer=$(ecr batch-get-image --image-ids imageTag=${local.tools_tag} \
      --accepted-media-types application/vnd.docker.distribution.manifest.v2+json application/vnd.oci.image.manifest.v1+json \
      --query 'images[0].imageManifest' --output text \
      | python3 -c 'import json, sys; l = json.load(sys.stdin)["layers"]; assert len(l) == 1, l; print(l[0]["digest"])')
    curl -fsSL --retry 5 -o tools.tar "$(ecr get-download-url-for-layer --layer-digest "$layer" --query downloadUrl --output text)"
    tar -xf tools.tar
    echo "${local.helm_sha256}  ${local.helm_file}" | sha256sum -c -
    tar -xzf ${local.helm_file} linux-arm64/helm
    install -m 0755 linux-arm64/helm /usr/local/bin/helm
    echo "${local.kubectl_sha256}  kubectl" | sha256sum -c -
    install -m 0755 kubectl /usr/local/bin/kubectl

    export KUBECONFIG="$work/kubeconfig" HELM_REGISTRY_CONFIG="$work/registry.json"
    aws eks update-kubeconfig --region ${var.region} --name ${var.cell_name} --kubeconfig "$KUBECONFIG"
    # The access entry and the endpoint's private DNS can lag the cluster.
    for _ in $(seq 1 90); do kubectl get nodes >/dev/null 2>&1 && break; sleep 10; done
    kubectl wait --for=condition=Ready node --all --timeout=15m

    aws secretsmanager get-secret-value --region ${var.region} --secret-id ${local.install_secret_name} \
      --query SecretString --output text > install.json
    get() { python3 -c 'import json, sys; sys.stdout.write(json.load(open("install.json"))[sys.argv[1]])' "$1"; }
    get helm_values_base64 | base64 -d > values.yaml
    # In-cell Terraform runs as the agent's service account and authenticates to
    # EKS with the AWS CLI, which only the -aws executor image ships.
    sed -i 's#dataplane-tf-executor-slim:#dataplane-tf-executor-aws:#' values.yaml
    cat > irsa.yaml <<'YAML'
    serviceAccount:
      annotations:
        eks.amazonaws.com/role-arn: ${aws_iam_role.agent_terraform.arn}
    YAML
    # Same ownership label as Omnistrate's install kit.
    kubectl create namespace ${var.agent_namespace} --dry-run=client -o yaml \
      | kubectl label --local -f - omnistrate.com/managed-by=omnistrate -o yaml | kubectl apply -f -
    %{if local.private_agent}
    get registry_password \
      | helm registry login ${var.agent_registry_host} --username '${var.agent_registry_username}' --password-stdin
    get registry_docker_config_json_base64 | base64 -d > dockerconfig.json
    kubectl -n ${var.agent_namespace} create secret generic ${var.agent_registry_pull_secret_name} \
      --type=kubernetes.io/dockerconfigjson --from-file=.dockerconfigjson=dockerconfig.json \
      --dry-run=client -o yaml | kubectl apply -f -
    %{endif}
    helm upgrade --install ${var.agent_release_name} ${var.agent_chart_repository} \
      --version ${var.agent_chart_version} --namespace ${var.agent_namespace} \
      --values values.yaml --values irsa.yaml --set nameOverride=dp-agent --wait --timeout 10m
    SCRIPT

    # Each attempt re-reads the install secret and resumes a failed Helm release,
    # so a cause fixed in the customer's network or IAM recovers without a redeploy.
    for attempt in $(seq 1 72); do
      if bash /root/pavo-agent-install.sh; then
        echo "pavo-agent-install: OK"
        shutdown -h now
        exit 0
      fi
      echo "pavo-agent-install: attempt $attempt of 72 FAILED, retrying in 5 min"
      sleep 300
    done
    echo "pavo-agent-install: FAILED after 72 attempts, VM left running"
  EOT
}

# The agent's client key and registry credentials, out of user data (readable
# with ec2:DescribeInstanceAttribute, part of ReadOnlyAccess). Reading this takes
# GetSecretValue plus Decrypt on the cell key. It lives as long as the cell:
# deleted, the next run would recreate it.
resource "aws_secretsmanager_secret" "agent_install" {
  name        = local.install_secret_name
  description = "Dataplane agent install values, read once by ${local.installer_name}."
  kms_key_id  = var.kms_key_arn
  # Frees the name at once, so a deleted cell can be recreated.
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "agent_install" {
  secret_id = aws_secretsmanager_secret.agent_install.id
  secret_string = jsonencode({
    helm_values_base64                 = var.agent_helm_values_base64
    registry_password                  = var.agent_registry_password
    registry_docker_config_json_base64 = var.agent_registry_docker_config_json_base64
  })

  # Written once, like the installer's user data: Omnistrate re-renders the
  # registry token every run, and only the first boot reads it.
  lifecycle {
    ignore_changes = [secret_string]
  }
}

data "aws_ssm_parameter" "al2023_arm64" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-arm64"
}

resource "aws_iam_role" "installer" {
  name                 = local.installer_name
  path                 = local.iam_path
  permissions_boundary = local.permissions_boundary
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

resource "aws_iam_role_policy" "installer" {
  name = "install-agent"
  role = aws_iam_role.installer.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = "eks:DescribeCluster"
        Resource = "arn:${data.aws_partition.current.partition}:eks:${var.region}:${data.aws_caller_identity.current.account_id}:cluster/${var.cell_name}"
      },
      {
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer"]
        Resource = "arn:${data.aws_partition.current.partition}:ecr:${local.tools_region}:${local.tools_registry_id}:repository/${local.tools_repository}"
      },
      {
        Effect   = "Allow"
        Action   = "secretsmanager:GetSecretValue"
        Resource = aws_secretsmanager_secret.agent_install.arn
      },
      {
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = var.kms_key_arn
        Condition = { StringEquals = {
          "kms:ViaService"                  = "secretsmanager.${var.region}.amazonaws.com"
          "kms:EncryptionContext:SecretARN" = aws_secretsmanager_secret.agent_install.arn
        } }
      },
    ]
  })
}

resource "aws_iam_instance_profile" "installer" {
  name = local.installer_name
  path = local.iam_path
  role = aws_iam_role.installer.name
}

resource "aws_instance" "agent_installer" {
  ami                    = data.aws_ssm_parameter.al2023_arm64.insecure_value
  instance_type          = "t4g.micro"
  subnet_id              = local.node_subnet_ids[0]
  vpc_security_group_ids = [module.eks.cluster_primary_security_group_id] # reaches the API
  iam_instance_profile   = aws_iam_instance_profile.installer.name
  user_data_base64       = base64gzip(local.installer_script)

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required"
    http_put_response_hop_limit = 1
  }

  root_block_device {
    encrypted   = true
    kms_key_id  = var.kms_key_arn
    volume_type = "gp3"
    volume_size = 8
    tags        = local.cell_tags
  }

  tags = { Name = local.installer_name }

  # Runs once: Omnistrate re-renders the agent values (registry token) on every
  # run, and a new AMI must not reinstall the agent.
  lifecycle {
    ignore_changes = [user_data_base64, ami]
  }

  # Nodes, add-ons and the installer's access entry must exist first, and the
  # values and the role's grants before the first boot.
  depends_on = [module.eks, aws_iam_role_policy.installer, aws_secretsmanager_secret_version.agent_install]
}
