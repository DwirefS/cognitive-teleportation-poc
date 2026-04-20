# Cognitive Teleportation PoC - Deployment Guide

## Overview

This guide provides step-by-step instructions for deploying the complete AWS infrastructure for the Cognitive Teleportation PoC, including EKS cluster, FSxN storage, and cross-cloud VPN connectivity.

## Architecture Diagram

```
┌─────────────────────────────────────────────────────────────────────────┐
│                         AWS Region (us-west-2)                         │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│  ┌──────────────────────────────────────────────────────────────────┐  │
│  │ VPC: 10.0.0.0/16                                                │  │
│  │                                                                  │  │
│  │ ┌─────────────────────┐  ┌─────────────────────────────────┐   │  │
│  │ │ Availability Zone 1 │  │ Availability Zone 2             │   │  │
│  │ ├─────────────────────┤  ├─────────────────────────────────┤   │  │
│  │ │ Public Subnet       │  │ Public Subnet                   │   │  │
│  │ │ 10.0.0.0/18        │  │ 10.0.64.0/18                    │   │  │
│  │ │ ┌──────────────┐   │  │ ┌──────────────┐                │   │  │
│  │ │ │ NAT Gateway  │   │  │ │ NAT Gateway  │                │   │  │
│  │ │ └──────────────┘   │  │ └──────────────┘                │   │  │
│  │ │ ┌──────────────┐   │  │ ┌──────────────┐                │   │  │
│  │ │ │ Internet GW  │───┼──┼─│ Internet GW  │ (shared)       │   │  │
│  │ │ └──────────────┘   │  │ └──────────────┘                │   │  │
│  │ │                    │  │                                 │   │  │
│  │ │ Private Subnet     │  │ Private Subnet                  │   │  │
│  │ │ 10.0.128.0/18     │  │ 10.0.192.0/18                   │   │  │
│  │ │ ┌──────────────────┬──┬──────────────────┐              │   │  │
│  │ │ │ EKS Node Group   │  │ EKS Node Group  │              │   │  │
│  │ │ │ (System)         │  │ (System)        │              │   │  │
│  │ │ │ m5.xlarge        │  │ m5.xlarge       │              │   │  │
│  │ │ └──────────────────┘  └──────────────────┘              │   │  │
│  │ │                                                         │   │  │
│  │ │ ┌──────────────────┐  ┌──────────────────┐             │   │  │
│  │ │ │ EKS Node Group   │  │ EKS Node Group  │             │   │  │
│  │ │ │ (GPU)            │  │ (GPU)           │             │   │  │
│  │ │ │ p4d.24xlarge     │  │ p4d.24xlarge    │ (optional)  │   │  │
│  │ │ │ (0-2 nodes)      │  │ (0-2 nodes)     │             │   │  │
│  │ │ └──────────────────┘  └──────────────────┘             │   │  │
│  │ │         │                      │                       │   │  │
│  │ │         ▼                      ▼                       │   │  │
│  │ │  ┌──────────────────────────────────────┐             │   │  │
│  │ │  │ FSx for NetApp ONTAP (Multi-AZ)      │             │   │  │
│  │ │  │ Storage: 1TB SSD                      │             │   │  │
│  │ │  │ Throughput: 512 MB/s                  │             │   │  │
│  │ │  │ SVM: NFS enabled                      │             │   │  │
│  │ │  └──────────────────────────────────────┘             │   │  │
│  │ │  ┌──────────────────────────────────────┐             │   │  │
│  │ │  │ VPN Gateway (Cross-cloud to Azure)    │             │   │  │
│  │ │  │ Destination: 10.1.0.0/16              │             │   │  │
│  │ │  └──────────────────────────────────────┘             │   │  │
│  │ │                                                         │   │  │
│  │ └─────────────────────────────────────────────────────────┘   │  │
│  │                                                                  │  │
│  └──────────────────────────────────────────────────────────────────┘  │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
              │
              │ VPN Tunnel (IPsec)
              │
┌─────────────────────────────────────────────────────────────────────────┐
│                    Azure Region (Cross-cloud PoC)                       │
│                    VNet: 10.1.0.0/16                                    │
└─────────────────────────────────────────────────────────────────────────┘
```

## Pre-Deployment Checklist

### AWS Account Setup
- [ ] AWS account with appropriate IAM permissions
- [ ] VPC quota check (need 2 NAT Gateways, various network resources)
- [ ] EC2 on-demand quota for p4d.24xlarge (if using GPU nodes)
  - Command: `aws service-quotas get-service-quota --service-code ec2 --quota-code L-88EC28F4`
- [ ] EKS quota verified
- [ ] FSx quota verified

### Tools Installation
- [ ] Terraform >= 1.6.0: `terraform version`
- [ ] AWS CLI v2: `aws --version`
- [ ] kubectl >= 1.27: `kubectl version --client`
- [ ] jq: `jq --version`
- [ ] bash >= 4.0 (for deploy.sh)

### Azure Prerequisites (for cross-cloud VPN)
- [ ] Azure subscription with VPN Gateway capability
- [ ] Azure VPN Gateway deployed or planned
- [ ] Public IP address of Azure VPN Gateway
- [ ] BGP ASN for Azure (typically 65001)
- [ ] Virtual network CIDR (default: 10.1.0.0/16)
- [ ] Network ACLs allow IPsec (port 500, 4500)

## Step 1: Prepare Local Environment

```bash
# Create working directory
mkdir -p ~/cognitive-teleportation-poc
cd ~/cognitive-teleportation-poc

# Clone or navigate to infrastructure code
cd infrastructure/aws/terraform

# Verify all files are present
ls -la
# Expected files:
# - main.tf
# - variables.tf
# - vpc.tf
# - eks.tf
# - fsxn.tf
# - vpn.tf
# - outputs.tf
# - terraform.tfvars.example
# - deploy.sh
# - README.md
```

## Step 2: Configure Variables

```bash
# Copy example configuration
cp terraform.tfvars.example terraform.tfvars

# Edit with your values
nano terraform.tfvars
# OR
vim terraform.tfvars
```

### Required Configuration (terraform.tfvars)

```hcl
# AWS region
aws_region = "us-west-2"

# Kubernetes version
kubernetes_version = "1.29"

# Sizing (start small for PoC)
system_node_group_desired_size = 2      # Minimum for HA
gpu_node_group_desired_size = 0         # Start with 0, scale as needed

# Storage sizing
fsxn_storage_capacity_gb = 1000         # 1TB
fsxn_throughput_capacity_mbps = 512     # 512 MB/s

# Enable features
enable_nat_gateway_multi_az = true      # HA across AZs
enable_vpn_gateway = true               # Cross-cloud connectivity
enable_flow_logs = true                 # Network monitoring
```

### Optional: Azure VPN Configuration

If deploying cross-cloud connectivity, also configure:

```hcl
# Azure connectivity
azure_cidr = "10.1.0.0/16"
vpn_bgp_asn = 65000                    # AWS side (typical)
```

## Step 3: Initialize Terraform

```bash
# Using deploy.sh helper
./deploy.sh init

# OR manually
terraform init

# Verify initialization
terraform version
# terraform v1.X.X
# aws provider v5.40+
```

## Step 4: Plan Deployment

Review infrastructure before applying:

```bash
# Using deploy.sh helper
./deploy.sh plan

# OR manually
terraform plan -out=tfplan

# Review the plan output (should show ~80+ resources)
# Estimated deployment time: 20-30 minutes
```

### Plan Output Analysis

Look for:
- [ ] 1 VPC with 4 subnets
- [ ] 2 NAT Gateways (if multi-AZ enabled)
- [ ] 1 EKS cluster
- [ ] 2 EKS node groups (system + GPU)
- [ ] 1 FSx for NetApp ONTAP filesystem
- [ ] 1 Storage Virtual Machine (SVM)
- [ ] 1 NFS Volume
- [ ] 1 VPN Gateway (if enabled)
- [ ] Security groups, IAM roles, etc.

## Step 5: Apply Terraform Configuration

```bash
# Using deploy.sh helper (interactive)
./deploy.sh apply

# OR manually
terraform apply tfplan

# Deployment time: 20-30 minutes
# Progress: VPC (~1 min) → NAT (~2 min) → EKS (~15 min) → FSxN (~10 min)
```

Monitor deployment:

```bash
# Watch CloudFormation stack (used by EKS)
aws cloudformation describe-stacks \
  --stack-name eksctl-cognitive-teleportation-poc-eks-cluster \
  --region us-west-2 \
  --query 'Stacks[0].StackStatus'

# Or watch logs
aws logs tail /aws/eks/cognitive-teleportation-poc-eks/cluster --follow
```

## Step 6: Configure kubectl

After deployment completes:

```bash
# Using deploy.sh helper
./deploy.sh configure-kubectl

# OR manually
aws eks update-kubeconfig \
  --region us-west-2 \
  --name cognitive-teleportation-poc-eks

# Verify connection
kubectl cluster-info
# Should output cluster endpoint and certificate authority
```

### Verify Cluster Access

```bash
# Get cluster info
kubectl cluster-info

# List nodes
kubectl get nodes -o wide
# Expected output: 2 system nodes (m5.xlarge) + optional GPU nodes

# Check node labels
kubectl get nodes --show-labels
# System nodes: NodeType=system
# GPU nodes: NodeType=gpu, workload/gpu=true, nvidia.com/gpu=true

# Check pod status
kubectl get pods -A
```

## Step 7: Set Up Storage (FSxN)

Configure Kubernetes to use FSxN for persistent storage:

```bash
# Using deploy.sh helper
./deploy.sh fsxn-setup

# OR manually - Get FSxN management IP
FSXN_IP=$(terraform output -raw fsxn_management_endpoint_ip_address)

# Create NFS StorageClass
kubectl apply -f - <<EOF
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fsxn-nfs
provisioner: nfs.csi.k8s.io
parameters:
  server: $FSXN_IP
  path: "/cognitive-volume"
  vers: "3"
  timeo: "600"
  retrans: "3"
EOF

# Create PersistentVolume
kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolume
metadata:
  name: fsxn-pv-cognitive
spec:
  capacity:
    storage: 500Gi
  accessModes:
    - ReadWriteMany
  nfs:
    server: $FSXN_IP
    path: "/cognitive-volume"
  storageClassName: fsxn-nfs
EOF
```

### Test FSxN Connectivity

```bash
# Using deploy.sh helper
./deploy.sh fsxn-test

# OR manually - Create test pod
kubectl run -it nfs-test --image=alpine:latest --rm \
  --restart=Never -- sh -c \
  "apk add nfs-utils && \
   mount -t nfs $FSXN_IP:/cognitive-volume /mnt && \
   ls -la /mnt && \
   umount /mnt"
```

## Step 8: Configure VPN (Optional - for Cross-Cloud)

### Prerequisites
- Azure VPN Gateway deployed
- Azure VPN public IP address
- Matching IPsec/BGP configuration

### Configuration Steps

1. **Update vpn.tf with Azure VPN IP**

```hcl
resource "aws_customer_gateway" "azure" {
  ip_address = "203.0.113.1"  # Replace with actual Azure VPN IP
  # ...
}
```

2. **Apply changes**

```bash
terraform apply -var="enable_vpn_gateway=true"
```

3. **Configure Azure side**
   - Create Virtual Network Gateway in Azure
   - Create Local Network Gateway pointing to AWS VPN Gateway
   - Create Connection with matching IPsec settings
   - Enable route propagation to Azure subnets

4. **Verify VPN Connection**

```bash
# Check VPN status
aws ec2 describe-vpn-connections \
  --vpn-connection-ids $(terraform output -raw vpn_connection_id) \
  --region us-west-2 \
  --query 'VpnConnections[0].State'
# Expected: available

# Test connectivity from Azure VM to FSxN
# On Azure VM:
ping <fsxn_management_endpoint_ip>
mount -t nfs <fsxn_management_endpoint_ip>:/cognitive-volume /mnt
```

## Step 9: Retrieve Important Information

```bash
# Using deploy.sh helper
./deploy.sh outputs
./deploy.sh fsxn-password

# OR manually
terraform output -json | jq '.' > outputs.json

# Get FSxN admin password
aws secretsmanager get-secret-value \
  --secret-id $(terraform output -raw fsxn_admin_password_secret_arn | awk -F: '{print $NF}') \
  --region us-west-2 \
  --query SecretString \
  --output text
```

## Step 10: Enable Kubernetes Add-ons

Install essential EKS add-ons:

```bash
# AWS VPC CNI (already installed by default)
# Verify:
kubectl get daemonset -n kube-system

# Install EBS CSI Driver (optional, for EBS volumes)
aws eks create-addon \
  --cluster-name cognitive-teleportation-poc-eks \
  --addon-name aws-ebs-csi-driver \
  --region us-west-2

# Install EFS CSI Driver (optional, if using EFS)
aws eks create-addon \
  --cluster-name cognitive-teleportation-poc-eks \
  --addon-name aws-efs-csi-driver \
  --region us-west-2
```

## Step 11: Post-Deployment Verification

Run comprehensive health checks:

```bash
# Using deploy.sh helper
./deploy.sh status

# OR manually
# Check cluster health
kubectl cluster-info
kubectl get cs

# Check nodes
kubectl get nodes -o wide

# Check pods
kubectl get pods -A

# Check storage
kubectl get pv
kubectl get pvc -A
kubectl get storageclass

# Check resource usage
kubectl top nodes
kubectl top pods -A
```

## Scale GPU Nodes (When Needed)

Start with zero GPU nodes to save costs, scale when needed:

```bash
# Using deploy.sh helper
./deploy.sh scale-gpu 1

# OR manually
terraform apply -var="gpu_node_group_desired_size=1"

# Verify GPU nodes are ready
kubectl get nodes -L workload/gpu
kubectl get nodes --show-labels | grep gpu

# Deploy GPU workload
kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: gpu-test
spec:
  containers:
  - name: nvidia-smi
    image: nvidia/cuda:12.0.0-runtime-ubuntu22.04
    command: ["nvidia-smi"]
  nodeSelector:
    workload/gpu: "true"
  tolerations:
  - key: nvidia.com/gpu
    operator: Equal
    value: "true"
    effect: NoSchedule
EOF

# Check GPU availability
kubectl logs gpu-test
```

## Monitoring and Observability

### CloudWatch
```bash
# View VPC Flow Logs
aws logs tail /aws/vpc/flow-logs/cognitive-teleportation-poc --follow

# View EKS cluster logs
aws logs tail /aws/eks/cognitive-teleportation-poc-eks/cluster --follow
```

### EKS Metrics Server
```bash
# Deploy metrics server
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

# Wait for metrics to populate (~1 minute)
sleep 60

# View node metrics
kubectl top nodes

# View pod metrics
kubectl top pods -A
```

## Troubleshooting

### EKS Cluster Issues
```bash
# Check cluster events
kubectl describe node <node-name>

# Check EKS logs
aws logs tail /aws/eks/cognitive-teleportation-poc-eks/cluster --follow

# Access node via SSM
aws ec2 describe-instances \
  --filters "Name=tag:aws:eks:cluster-name,Values=cognitive-teleportation-poc-eks" \
  --query 'Reservations[0].Instances[0].InstanceId'

aws ssm start-session --target <instance-id>
```

### FSxN Connectivity
```bash
# Test NFS from node
kubectl debug node/<node-name> -it --image=ubuntu

# Inside container:
apt-get update && apt-get install -y nfs-utils
mount -t nfs <fsxn-ip>:/cognitive-volume /mnt
ls -la /mnt
umount /mnt
```

### VPN Connection
```bash
# Check VPN tunnel status
aws ec2 describe-vpn-connections \
  --vpn-connection-ids $(terraform output -raw vpn_connection_id) \
  --region us-west-2

# Check routes
aws ec2 describe-route-tables \
  --filters "Name=tag:Name,Values=*private-rt*" \
  --region us-west-2
```

## Cost Cleanup

When no longer needed:

```bash
# Using deploy.sh helper (interactive)
./deploy.sh destroy

# OR manually
# First delete K8s resources
kubectl delete pvc --all -A
kubectl delete pv --all

# Then destroy infrastructure
terraform destroy

# Verify all resources deleted
aws ec2 describe-vpcs --vpc-ids <vpc-id>
# Should return empty or deleted status
```

## Next Steps

1. **Deploy Applications**: Use FSxN for model weights and training data
2. **Set Up CI/CD**: GitOps with ArgoCD or Flux
3. **Configure Observability**: Prometheus + Grafana stack
4. **Implement Security**: Pod Security Policies, Network Policies
5. **Optimize Costs**: Reserved Instances, Spot instances for fault-tolerant workloads
6. **Production Hardening**: See README.md production checklist

## Support Resources

- Terraform AWS Provider: https://registry.terraform.io/providers/hashicorp/aws/latest/docs
- EKS Documentation: https://docs.aws.amazon.com/eks/
- FSxN Guide: https://docs.aws.amazon.com/fsx/latest/ONTAPGuide/
- Kubernetes Docs: https://kubernetes.io/docs/

## Additional Documentation

- See `README.md` for architecture details and advanced configuration
- See `terraform.tfvars.example` for all available variables
- See individual `.tf` files for detailed comments and explanations
