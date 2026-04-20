# VPN Gateway for cross-cloud connectivity
# Enables secure connectivity between AWS and Azure (PoC alternative to AWS Direct Connect)
# Supports both site-to-site VPN and client VPN configurations

# VPN Gateway attached to VPC
resource "aws_vpn_gateway" "main" {
  count           = var.enable_vpn_gateway ? 1 : 0
  vpc_id          = aws_vpc.main.id
  amazon_side_asn = var.vpn_bgp_asn

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-vpn-gateway"
    }
  )
}

# Enable route propagation to private route tables
resource "aws_vpn_gateway_route_propagation" "private" {
  count           = var.enable_vpn_gateway ? 2 : 0
  vpn_gateway_id  = aws_vpn_gateway.main[0].id
  route_table_id  = aws_route_table.private[count.index].id
}

# Customer Gateway for Azure VPN endpoint
# This represents the Azure VPN gateway on the customer side
resource "aws_customer_gateway" "azure" {
  count      = var.enable_vpn_gateway ? 1 : 0
  type       = "ipsec.1"
  bgp_asn    = 65001  # Azure typically uses 65001
  ip_address = "203.0.113.1"  # Replace with actual Azure VPN public IP


  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-azure-cgw"
    }
  )
}

# VPN Connection between AWS and Azure
resource "aws_vpn_connection" "azure" {
  count              = var.enable_vpn_gateway ? 1 : 0
  type               = "ipsec.1"
  customer_gateway_id = aws_customer_gateway.azure[0].id
  vpn_gateway_id      = aws_vpn_gateway.main[0].id
  static_routes_only  = false  # Use dynamic routing (BGP)

  # VPN tunnel options for redundancy
  tunnel1_phase1_dh_group_numbers       = [2, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24]
  tunnel1_phase1_encryption_algorithms  = ["AES128", "AES256"]
  tunnel1_phase1_integrity_algorithms   = ["SHA1", "SHA2-256", "SHA2-384", "SHA2-512"]
  tunnel1_phase2_dh_group_numbers       = [2, 5, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24]
  tunnel1_phase2_encryption_algorithms  = ["AES128", "AES256"]
  tunnel1_phase2_integrity_algorithms   = ["SHA1", "SHA2-256", "SHA2-384", "SHA2-512"]
  tunnel1_phase1_negotiation_action      = "start"
  tunnel1_rekey_fuzz_percentage          = 100
  tunnel1_rekey_margin_time_seconds      = 540
  tunnel1_replay_window_size              = 1024
  tunnel1_dpd_action                      = "restart"
  tunnel1_dpd_timeout_action              = "restart"
  tunnel1_dpd_timeout_seconds             = 30
  tunnel1_isakmp_phase1_encryption_algorithm = ["AES128", "AES256"]
  tunnel1_isakmp_phase1_hash_algorithm    = ["SHA1", "SHA2-256"]

  tunnel2_phase1_dh_group_numbers       = [2, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24]
  tunnel2_phase1_encryption_algorithms  = ["AES128", "AES256"]
  tunnel2_phase1_integrity_algorithms   = ["SHA1", "SHA2-256", "SHA2-384", "SHA2-512"]
  tunnel2_phase2_dh_group_numbers       = [2, 5, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24]
  tunnel2_phase2_encryption_algorithms  = ["AES128", "AES256"]
  tunnel2_phase2_integrity_algorithms   = ["SHA1", "SHA2-256", "SHA2-384", "SHA2-512"]
  tunnel2_phase1_negotiation_action      = "start"
  tunnel2_rekey_fuzz_percentage          = 100
  tunnel2_rekey_margin_time_seconds      = 540
  tunnel2_replay_window_size              = 1024
  tunnel2_dpd_action                      = "restart"
  tunnel2_dpd_timeout_action              = "restart"
  tunnel2_dpd_timeout_seconds             = 30
  tunnel2_isakmp_phase1_encryption_algorithm = ["AES128", "AES256"]
  tunnel2_isakmp_phase1_hash_algorithm    = ["SHA1", "SHA2-256"]

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-azure-vpn-connection"
    }
  )

  depends_on = [aws_vpn_gateway.main]
}

# VPN Connection route for Azure CIDR
resource "aws_vpn_connection_route" "azure_cidr" {
  count                  = var.enable_vpn_gateway ? 1 : 0
  destination_cidr_block = var.azure_cidr
  vpn_connection_id      = aws_vpn_connection.azure[0].id
}

# Enable VPN gateway route propagation to automatically create routes
resource "aws_vpn_gateway_route_propagation" "private_azure" {
  count           = var.enable_vpn_gateway && length(aws_vpn_connection.azure) > 0 ? 1 : 0
  vpn_gateway_id  = aws_vpn_gateway.main[0].id
  route_table_id  = aws_route_table.private[0].id
}

# CloudWatch monitoring for VPN connection
resource "aws_cloudwatch_metric_alarm" "vpn_tunnel1_down" {
  count               = var.enable_vpn_gateway ? 1 : 0
  alarm_name          = "${local.project_name}-vpn-tunnel1-down"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = "2"
  metric_name         = "TunnelState"
  namespace           = "AWS/VPN"
  period              = "300"
  statistic           = "Average"
  threshold           = 1
  alarm_description   = "Alert when VPN Tunnel 1 is down"
  treat_missing_data  = "breaching"

  dimensions = {
    VpnId   = aws_vpn_connection.azure[0].id
    TunnelNumber = "1"
  }

  tags = local.common_tags
}

resource "aws_cloudwatch_metric_alarm" "vpn_tunnel2_down" {
  count               = var.enable_vpn_gateway ? 1 : 0
  alarm_name          = "${local.project_name}-vpn-tunnel2-down"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = "2"
  metric_name         = "TunnelState"
  namespace           = "AWS/VPN"
  period              = "300"
  statistic           = "Average"
  threshold           = 1
  alarm_description   = "Alert when VPN Tunnel 2 is down"
  treat_missing_data  = "breaching"

  dimensions = {
    VpnId   = aws_vpn_connection.azure[0].id
    TunnelNumber = "2"
  }

  tags = local.common_tags
}

# CloudWatch Logs for VPN connection debugging
resource "aws_cloudwatch_log_group" "vpn_logs" {
  count             = var.enable_vpn_gateway ? 1 : 0
  name              = "/aws/vpn/${local.project_name}"
  retention_in_days = 30

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-vpn-logs"
    }
  )
}

# EC2 Instance for VPN testing (optional, comment out if not needed)
# Useful for validating VPN connectivity and FSxN access
resource "aws_security_group" "vpn_test_sg" {
  count       = var.enable_vpn_gateway ? 1 : 0
  name        = "${local.project_name}-vpn-test-sg"
  description = "Security group for VPN testing instance"
  vpc_id      = aws_vpc.main.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]  # Restrict this in production
    description = "SSH access for testing"
  }

  ingress {
    from_port   = -1
    to_port     = -1
    protocol    = "icmp"
    cidr_blocks = ["0.0.0.0/0"]
    description = "ICMP for ping tests"
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
    description = "Allow all outbound"
  }

  tags = merge(
    local.common_tags,
    {
      Name = "${local.project_name}-vpn-test-sg"
    }
  )
}

# IAM role for VPN test instance (if you want to use Systems Manager)
resource "aws_iam_role" "vpn_test_instance_role" {
  count = var.enable_vpn_gateway ? 1 : 0
  name  = "${local.project_name}-vpn-test-instance-role"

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

resource "aws_iam_role_policy_attachment" "vpn_test_ssm" {
  count      = var.enable_vpn_gateway ? 1 : 0
  role       = aws_iam_role.vpn_test_instance_role[0].name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "vpn_test_instance_profile" {
  count = var.enable_vpn_gateway ? 1 : 0
  name  = "${local.project_name}-vpn-test-instance-profile"
  role  = aws_iam_role.vpn_test_instance_role[0].name
}

# Optional: VPN test instance (comment out if not needed)
# Uncomment to create a small EC2 instance for testing VPN and FSxN connectivity
# resource "aws_instance" "vpn_test" {
#   count                = var.enable_vpn_gateway ? 1 : 0
#   ami                  = data.aws_ami.ubuntu_latest.id
#   instance_type        = "t3.micro"
#   subnet_id            = aws_subnet.private[0].id
#   iam_instance_profile = aws_iam_instance_profile.vpn_test_instance_profile[0].name
#   security_groups      = [aws_security_group.vpn_test_sg[0].id]
#
#   root_block_device {
#     volume_type           = "gp3"
#     volume_size           = 20
#     delete_on_termination = true
#   }
#
#   user_data = base64encode(templatefile("${path.module}/vpn_test_userdata.sh", {
#     fsxn_dns = aws_fsx_ontap_file_system.main.dns_name
#   }))
#
#   tags = merge(
#     local.common_tags,
#     {
#       Name = "${local.project_name}-vpn-test-instance"
#     }
#   )
# }
