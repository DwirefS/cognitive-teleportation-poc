# EKS Cluster for cognitive-teleportation-poc
# Kubernetes 1.29 with managed node groups
# System node group: m5.xlarge, 2 nodes (minimum for HA)
# GPU node group: p4d.24xlarge, 0-2 nodes with NVIDIA GPU labels

# IAM role for EKS cluster
resource "aws_iam_role" "eks_cluster_role" {
  name              = "${local.project_name}-eks-cluster-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "eks.amazonaws.com"
        }
      }
    ]
  })

  tags = local.common_tags
}

# Attach required EKS cluster policy
resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
  role       = aws_iam_role.eks_cluster_role.name
}

# Attach VPC resource controller policy for security groups for pods (SGPP)
resource "aws_iam_role_policy_attachment" "eks_vpc_resource_controller" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSVPCResourceController"
  role       = aws_iam_role.eks_cluster_role.name
}

# Security group for EKS cluster control plane
resource "aws_security_group" "eks_cluster" {
  name        = "${local.project_name}-eks-cluster-sg"
  description = "Security group for EKS cluster control plane"
  vpc_id      = aws_vpc.main.id

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-eks-cluster-sg"
    }
  )
}

# Allow worker nodes to communicate with cluster control plane
resource "aws_security_group_rule" "eks_cluster_ingress_from_nodes" {
  type              = "ingress"
  from_port         = 443
  to_port           = 443
  protocol          = "tcp"
  cidr_blocks       = local.private_subnet_cidrs
  security_group_id = aws_security_group.eks_cluster.id
  description       = "Allow nodes to communicate with cluster"
}

# EKS Cluster
resource "aws_eks_cluster" "main" {
  name            = "${local.project_name}-eks"
  version         = var.kubernetes_version
  role_arn        = aws_iam_role.eks_cluster_role.arn
  enabled_cluster_log_types = [
    "api",
    "audit",
    "authenticator",
    "controllerManager",
    "scheduler"
  ]

  vpc_config {
    subnet_ids              = concat(aws_subnet.public[*].id, aws_subnet.private[*].id)
    endpoint_private_access = true
    endpoint_public_access  = true
    security_groups         = [aws_security_group.eks_cluster.id]
  }

  depends_on = [
    aws_iam_role_policy_attachment.eks_cluster_policy,
    aws_iam_role_policy_attachment.eks_vpc_resource_controller,
  ]

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-eks-cluster"
    }
  )
}

# CloudWatch Log Group for EKS cluster logs
resource "aws_cloudwatch_log_group" "eks_cluster_logs" {
  name              = "/aws/eks/${aws_eks_cluster.main.name}/cluster"
  retention_in_days = 30

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-eks-cluster-logs"
    }
  )
}

# Security group for EKS nodes
resource "aws_security_group" "eks_nodes" {
  name        = "${local.project_name}-eks-nodes-sg"
  description = "Security group for EKS worker nodes"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port       = 0
    to_port         = 65535
    protocol        = "tcp"
    self            = true
    description     = "Allow nodes to communicate with each other"
  }

  ingress {
    from_port   = 0
    to_port     = 65535
    protocol    = "udp"
    self        = true
    description = "Allow nodes to communicate with each other"
  }

  ingress {
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    self        = true
    description = "Allow ICMP between nodes"
  }

  ingress {
    from_port       = 443
    to_port         = 443
    protocol        = "tcp"
    security_groups = [aws_security_group.eks_cluster.id]
    description     = "Allow cluster control plane to communicate with nodes"
  }

  ingress {
    from_port       = 1025
    to_port         = 65535
    protocol        = "tcp"
    security_groups = [aws_security_group.eks_cluster.id]
    description     = "Allow cluster control plane to communicate with nodes (ephemeral)"
  }

  # Allow pods to talk to each other across private subnets
  ingress {
    from_port   = 0
    to_port     = 65535
    protocol    = "tcp"
    cidr_blocks = local.private_subnet_cidrs
    description = "Allow traffic from private subnets"
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound traffic"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-eks-nodes-sg"
    }
  )
}

# IAM role for EKS node groups
resource "aws_iam_role" "eks_node_role" {
  name              = "${local.project_name}-eks-node-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "ec2.amazonaws.com"
        }
      }
    ]
  })

  tags = local.common_tags
}

# Attach required policies for worker nodes
resource "aws_iam_role_policy_attachment" "eks_worker_node_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy"
  role       = aws_iam_role.eks_node_role.name
}

resource "aws_iam_role_policy_attachment" "eks_cni_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEK_CNI_Policy"
  role       = aws_iam_role.eks_node_role.name
}

resource "aws_iam_role_policy_attachment" "eks_registry_policy" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly"
  role       = aws_iam_role.eks_node_role.name
}

# Allow SSM access to nodes for troubleshooting
resource "aws_iam_role_policy_attachment" "eks_ssm_managed_instance_core" {
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
  role       = aws_iam_role.eks_node_role.name
}

# System Node Group - m5.xlarge, 2 nodes (HA configuration)
resource "aws_eks_node_group" "system" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.project_name}-system-ng"
  node_role_arn   = aws_iam_role.eks_node_role.arn
  subnet_ids      = aws_subnet.private[*].id
  version         = var.kubernetes_version

  scaling_config {
    desired_size = var.system_node_group_desired_size
    max_size     = 4
    min_size     = 2
  }

  instance_types = [var.system_node_group_instance_type]

  disk_size = 50

  labels = {
    Environment = local.environment
    NodeType    = "system"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-system-node-group"
    }
  )

  depends_on = [
    aws_iam_role_policy_attachment.eks_worker_node_policy,
    aws_iam_role_policy_attachment.eks_cni_policy,
    aws_iam_role_policy_attachment.eks_registry_policy,
    aws_iam_role_policy_attachment.eks_ssm_managed_instance_core,
  ]

  # Ensure controlled rolling updates
  update_config {
    max_unavailable_percentage = 33
  }

  lifecycle {
    create_before_destroy = true
  }
}

# GPU Node Group - p4d.24xlarge with NVIDIA GPU labels
# Auto-scaling enabled for burst workloads
resource "aws_eks_node_group" "gpu" {
  cluster_name    = aws_eks_cluster.main.name
  node_group_name = "${local.project_name}-gpu-ng"
  node_role_arn   = aws_iam_role.eks_node_role.arn
  subnet_ids      = aws_subnet.private[*].id
  version         = var.kubernetes_version

  scaling_config {
    desired_size = var.gpu_node_group_desired_size
    max_size     = var.gpu_node_group_max_size
    min_size     = var.gpu_node_group_min_size
  }

  instance_types = [var.gpu_node_group_instance_type]

  # p4d.24xlarge comes with 8x NVIDIA A100 GPUs
  disk_size = 100

  labels = {
    Environment       = local.environment
    NodeType          = "gpu"
    "workload/gpu"    = "true"
    "nvidia.com/gpu"  = "true"
  }

  # Taint GPU nodes to schedule workloads explicitly
  taints = [
    {
      key    = "nvidia.com/gpu"
      value  = "true"
      effect = "NoSchedule"
    }
  ]

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-gpu-node-group"
    }
  )

  depends_on = [
    aws_iam_role_policy_attachment.eks_worker_node_policy,
    aws_iam_role_policy_attachment.eks_cni_policy,
    aws_iam_role_policy_attachment.eks_registry_policy,
    aws_iam_role_policy_attachment.eks_ssm_managed_instance_core,
  ]

  # Controlled rolling updates to minimize workload disruption
  update_config {
    max_unavailable_percentage = 10
  }

  lifecycle {
    create_before_destroy = true
  }
}

# IRSA (IAM Roles for Service Accounts) - Enable OIDC provider
# This allows pods to assume IAM roles for fine-grained access control
data "tls_certificate" "eks_oidc" {
  url = aws_eks_cluster.main.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks_oidc" {
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks_oidc.certificates[0].sha1_fingerprint]
  url             = aws_eks_cluster.main.identity[0].oidc[0].issuer

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-eks-oidc"
    }
  )
}

# Example: IAM role for an application service account (for FSxN access)
resource "aws_iam_role" "eks_pod_role_fsx" {
  name              = "${local.project_name}-eks-pod-fsx-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Federated = aws_iam_openid_connect_provider.eks_oidc.arn
        }
        Condition = {
          StringEquals = {
            "${replace(aws_iam_openid_connect_provider.eks_oidc.url, "https://", "")}:sub" = "system:serviceaccount:default:fsx-app"
            "${replace(aws_iam_openid_connect_provider.eks_oidc.url, "https://", "")}:aud" = "sts.amazonaws.com"
          }
        }
      }
    ]
  })

  tags = local.common_tags
}

# Policy for FSxN access (basic example)
resource "aws_iam_role_policy" "eks_pod_fsx_policy" {
  name   = "${local.project_name}-eks-pod-fsx-policy"
  role   = aws_iam_role.eks_pod_role_fsx.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = [
          "fsx:DescribeFileSystems",
          "fsx:DescribeStorageVirtualMachines",
          "fsx:DescribeVolumes",
          "fsx:ListTagsForResource"
        ]
        Resource = "*"
      }
    ]
  })
}
