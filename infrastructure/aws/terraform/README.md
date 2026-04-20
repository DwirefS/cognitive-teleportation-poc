# Cognitive Teleportation PoC - AWS Infrastructure as Code

Production-grade Terraform configuration for deploying a multi-AZ AWS infrastructure with EKS (Kubernetes 1.29), FSx for NetApp ONTAP, and cross-cloud VPN connectivity.

## Architecture Overview

### Network
- **VPC**: 10.0.0.0/16 across 2 availability zones
- **Public Subnets**: 10.0.0.0/18 (AZ1), 10.0.64.0/18 (AZ2) - for NAT Gateways and load balancers
- **Private Subnets**: 10.0.128.0/18 (AZ1), 10.0.192.0/18 (AZ2) - for EKS nodes and FSxN
- **NAT Gateways**: Multi-AZ deployment for HA egress

### Kubernetes (EKS)
- **Version**: 1.29 (configurable)
- **System Node Group**: 2x m5.xlarge for control plane and system pods
- **GPU Node Group**: p4d.24xlarge with NVIDIA A100 GPUs (0-2 nodes, default 1)
- **IRSA**: IAM Roles for Service Accounts enabled via OIDC provider

### Storage
- **FSx for NetApp ONTAP**: Multi-AZ deployment
  - Storage: 1TB SSD (configurable)
  - Throughput: 512 MB/s (configurable)
  - Storage VM with NFS enabled
  - Automatic daily backups (30-day retention)

### Cross-Cloud Connectivity
- **VPN Gateway**: IPsec tunnels to Azure (PoC alternative to Direct Connect)
- **BGP**: Dynamic routing for automatic route propagation
- **Route Propagation**: Automatic routes to Azure CIDR (10.1.0.0/16)

## Prerequisites

1. **AWS Account**
   - Appropriate IAM permissions (EC2, EKS, FSx, VPC, IAM, Secrets Manager)
   - VPC quota sufficient for 2 NAT Gateways and 2 ELBs
   - EC2 on-demand quota for p4d.24xlarge instances (if using GPU nodes)

2. **Tools**
   - Terraform >= 1.6.0
   - AWS CLI v2
   - kubectl >= 1.27
   - jq (for JSON processing)

3. **Azure (for cross-cloud)** (Optional)
   - Azure VPN Gateway configured
   - Public IP address of Azure VPN Gateway
   - BGP ASN (typically 65001)
   - Virtual network CIDR that doesn't overlap (10.1.0.0/16)

## File Structure

```
terraform/
├── main.tf                  # Provider config, data sources, locals
├── variables.tf             # Input variables with validation
├── vpc.tf                   # VPC, subnets, NAT gateways, route tables
├── eks.tf                   # EKS cluster, node groups, IAM, IRSA
├── fsxn.tf                  # FSx for NetApp ONTAP, SVM, volumes
├── vpn.tf                   # VPN gateway and cross-cloud connectivity
├── outputs.tf               # Outputs for integration
├── terraform.tfvars.example # Example variable values
└── README.md               # This file
```

## Quick Start

### 1. Initialize Terraform

```bash
cd infrastructure/aws/terraform
terraform init
```

### 2. Create Variables File

```bash
cp terraform.tfvars.example terraform.tfvars
```

Edit `terraform.tfvars` with your configuration:
```hcl
aws_region = "us-west-2"
kubernetes_version = "1.29"
gpu_node_group_desired_size = 1  # Set to 0 to skip GPU nodes initially
```

### 3. Plan Deployment

```bash
terraform plan -out=tfplan
```

Review the plan carefully. Expected resource count: ~80+ resources

### 4. Apply Configuration

```bash
terraform apply tfplan
```

Deployment time: 20-30 minutes (EKS cluster creation is the bottleneck)

### 5. Configure kubectl

```bash
aws eks update-kubeconfig \
  --region us-west-2 \
  --name cognitive-teleportation-poc-eks

# Verify connectivity
kubectl cluster-info
kubectl get nodes
```

## Configuration Details

### EKS Cluster

System node group runs system pods and workloads. GPU node group is tainted to require explicit scheduling:

```yaml
kubectl apply -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: gpu-test
spec:
  containers:
  - name: cuda-test
    image: nvidia/cuda:12.0.0-runtime-ubuntu22.04
  nodeSelector:
    workload/gpu: "true"
  tolerations:
  - key: nvidia.com/gpu
    operator: Equal
    value: "true"
    effect: NoSchedule
EOF
```

### FSxN Integration

FSxN is mounted via NFS. Create Kubernetes storage class:

```bash
kubectl apply -f - <<EOF
apiVersion: storage.k8s.io/v1
kind: StorageClass
metadata:
  name: fsxn-nfs
provisioner: nfs.csi.k8s.io
parameters:
  server: <fsxn_management_endpoint_ip>
  path: "/cognitive-volume"
  vers: "3"
  timeo: "600"
  retrans: "3"
EOF
```

Create a PersistentVolume:

```bash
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
    server: <fsxn_management_endpoint_ip>
    path: "/cognitive-volume"
  storageClassName: fsxn-nfs
EOF
```

Create a claim:

```bash
kubectl apply -f - <<EOF
apiVersion: v1
kind: PersistentVolumeClaim
metadata:
  name: cognitive-data-pvc
spec:
  accessModes:
    - ReadWriteMany
  storageClassName: fsxn-nfs
  resources:
    requests:
      storage: 100Gi
EOF
```

### VPN Configuration

To enable cross-cloud connectivity with Azure:

1. **Configure Azure VPN Gateway**
   - Create Azure VPN Gateway and Local Network Gateway
   - Note the public IP address

2. **Update terraform.tfvars**
   ```hcl
   azure_cidr = "10.1.0.0/16"
   vpn_bgp_asn = 65000
   enable_vpn_gateway = true
   ```

3. **Update vpn.tf**
   - Change `ip_address = "203.0.113.1"` in customer gateway to Azure VPN public IP
   - Configure matching IPsec parameters

4. **Create VPN Connection in Azure**
   - Use AWS VPN gateway public IP
   - Match BGP settings (AWS: 65000, Azure: 65001)
   - Enable route propagation

5. **Test Connectivity**
   ```bash
   # From Azure VM, ping FSxN
   ping <fsxn_management_endpoint_ip>
   
   # Mount FSxN from Azure
   sudo mount -t nfs <fsxn_management_endpoint_ip>:/cognitive-volume /mnt/fsxn
   ```

## Monitoring and Observability

### CloudWatch Monitoring
- **VPC Flow Logs**: Network traffic analysis (30-day retention)
- **EKS Control Plane Logs**: API, audit, authenticator, scheduler logs
- **FSxN Metrics**: Storage capacity, throughput, latency
- **VPN Connection**: Tunnel state, data transfer metrics

View logs:
```bash
aws logs tail /aws/eks/cognitive-teleportation-poc-eks/cluster --follow
```

### EKS Metrics
```bash
# Deploy Kubernetes metrics server
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/latest/download/components.yaml

# Get node metrics
kubectl top nodes

# Get pod metrics
kubectl top pods -A
```

### FSxN Management
```bash
# Retrieve admin password
aws secretsmanager get-secret-value \
  --secret-id cognitive-teleportation-poc-fsxn-admin-<random> \
  --region us-west-2 | jq -r '.SecretString'

# Access ONTAP system manager (via bastion or VPN)
# https://<fsxn_management_endpoint_ip>:443
```

## Scaling

### Scale GPU Nodes
```bash
terraform apply -var="gpu_node_group_desired_size=2"
```

### Scale System Nodes
```bash
terraform apply -var="system_node_group_desired_size=3"
```

### Expand FSxN Storage
```bash
terraform apply -var="fsxn_storage_capacity_gb=2000"
```

Note: FSxN requires maintenance window for storage expansion. Plan accordingly.

## Cost Optimization

### GPU Nodes
- Default: 0 nodes (set in tfvars: `gpu_node_group_desired_size = 0`)
- Use AWS Autoscaling to scale based on workload demands
- p4d.24xlarge: ~$30/hour (~$21,600/month if running continuously)

### FSxN
- 1TB storage: ~$1,200/month
- Throughput capacity (512 MB/s): Included in storage cost
- Snapshots: Free (limited to 32 per volume)
- Replication: Additional cost per backup GB transferred

### NAT Gateway
- 2x NAT Gateways: ~$64/month + data transfer charges
- Use VPC endpoint for AWS services to save NAT costs

### Recommendations
1. Start with single NAT Gateway (set `enable_nat_gateway_multi_az = false`)
2. Use Spot instances for fault-tolerant workloads
3. Enable EKS auto-scaling with reasonable limits
4. Consider Savings Plans for reserved capacity

## Troubleshooting

### EKS Node Failures
```bash
# Check node status
kubectl describe nodes <node-name>

# Check EC2 instance
aws ec2 describe-instances --filters "Name=tag:aws:eks:cluster-name,Values=cognitive-teleportation-poc-eks"

# Get node logs via SSM
aws ssm start-session --target <instance-id>
tail -f /var/log/messages
```

### FSxN Connectivity Issues
```bash
# From EKS node, test NFS connectivity
kubectl run -it nfs-test --image=centos:7 -- /bin/bash
mount -t nfs <fsxn_ip>:/ /mnt/test
```

### VPN Connection Down
```bash
# Check VPN connection status
aws ec2 describe-vpn-connections --vpn-connection-ids <vpn-connection-id>

# Check route propagation
aws ec2 describe-route-tables --filters "Name=tag:Name,Values=*private-rt*"

# Verify security groups allow BGP (179) and IPsec (500, 4500)
aws ec2 describe-security-groups --filters "Name=group-id,Values=<vpn-sg-id>"
```

## Destruction

Tear down infrastructure (irreversible):

```bash
# First, delete Kubernetes resources
kubectl delete pvc --all -A
kubectl delete pv --all

# Then destroy Terraform
terraform destroy
```

FSxN automatic backups are retained for 30 days even after deletion.

## Production Checklist

- [ ] Enable S3 backend for Terraform state (uncomment in main.tf)
- [ ] Enable MFA delete on S3 state bucket
- [ ] Configure AWS CloudTrail for compliance audit
- [ ] Set up SNS alarms for CloudWatch metrics
- [ ] Implement RBAC with `aws-auth` ConfigMap
- [ ] Deploy pod security policies
- [ ] Install EKS add-ons (vpc-cni, kube-proxy, coredns, ebs-csi)
- [ ] Configure persistent volume snapshots for FSxN
- [ ] Set up container image scanning in ECR
- [ ] Implement network policies with Calico/Cilium
- [ ] Deploy Prometheus + Grafana for observability
- [ ] Configure centralized logging (ELK / Loki)
- [ ] Implement GitOps (ArgoCD / Flux)
- [ ] Set up incident response automation

## Support and Documentation

- [AWS EKS Documentation](https://docs.aws.amazon.com/eks/)
- [FSx for NetApp ONTAP Guide](https://docs.aws.amazon.com/fsx/latest/ONTAPGuide/)
- [AWS VPN Documentation](https://docs.aws.amazon.com/vpn/)
- [Terraform AWS Provider](https://registry.terraform.io/providers/hashicorp/aws/latest/docs)

## License

This infrastructure code is provided as-is for the Cognitive Teleportation PoC project.
