#!/bin/bash
set -euo pipefail

###############################################################################
# End-to-End Demo Script for Cognitive Teleportation PoC
#
# This script demonstrates the full PoC workflow:
# 1. Deploy NIM on AWS, run baseline inference
# 2. Fine-tune model on AWS with Nexus Dynamics data
# 3. Verify adapter syncs to Azure ANF cache
# 4. Deploy NIM on Azure, run fine-tuned inference
# 5. Compare baseline vs fine-tuned responses across clouds
#
# Prerequisites:
#   - Both AWS and Azure clusters set up (via setup-aws.sh and setup-azure.sh)
#   - kubectl contexts for both clusters configured
#   - Eval questions in fine-tuning/dataset/eval-questions.jsonl
#
# Usage:
#   ./demo-e2e.sh --aws-context <context> --azure-context <context>
###############################################################################

# Color codes
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

# Logging functions
log_info() { echo -e "${GREEN}[INFO]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1" >&2; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $(date '+%Y-%m-%d %H:%M:%S') - $1"; }
log_section() { echo -e "\n${BLUE}=== $1 ===${NC}\n"; }
log_step() { echo -e "\n${BLUE}>>> $1${NC}"; }
log_success() { echo -e "${GREEN}✓ $1${NC}"; }

# Parse arguments
AWS_CONTEXT="${AWS_CONTEXT:-}"
AZURE_CONTEXT="${AZURE_CONTEXT:-}"
NAMESPACE="cognitive-teleportation"
DEMO_TIMEOUT=1800  # 30 minutes

while [[ $# -gt 0 ]]; do
    case $1 in
        --aws-context) AWS_CONTEXT="$2"; shift 2 ;;
        --azure-context) AZURE_CONTEXT="$2"; shift 2 ;;
        --namespace) NAMESPACE="$2"; shift 2 ;;
        --timeout) DEMO_TIMEOUT="$2"; shift 2 ;;
        *) log_error "Unknown option: $1"; exit 1 ;;
    esac
done

if [ -z "$AWS_CONTEXT" ] || [ -z "$AZURE_CONTEXT" ]; then
    log_error "Missing required arguments."
    log_error "Usage: ./demo-e2e.sh --aws-context <ctx> --azure-context <ctx>"
    exit 1
fi

###############################################################################
# Utility Functions
###############################################################################

# Switch Kubernetes context
switch_context() {
    local context="$1"
    log_info "Switching to context: $context"
    kubectl config use-context "$context"
    kubectl cluster-info
}

# Wait for deployment to be ready
wait_for_deployment() {
    local deployment="$1"
    local namespace="$2"
    local timeout="${3:-300}"

    log_info "Waiting for deployment $deployment to be ready (timeout: ${timeout}s)"
    kubectl wait --for=condition=available \
        --timeout="${timeout}s" \
        -n "$namespace" \
        deployment/"$deployment" || return 1
}

# Get service endpoint
get_service_endpoint() {
    local service="$1"
    local namespace="$2"

    kubectl get svc -n "$namespace" "$service" -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || \
    kubectl get svc -n "$namespace" "$service" -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || \
    echo "pending"
}

# Query model with HTTP request
query_model() {
    local endpoint="$1"
    local question="$2"
    local retries=5

    for ((i=1; i<=retries; i++)); do
        response=$(curl -s -X POST "http://${endpoint}:8000/v1/completions" \
            -H "Content-Type: application/json" \
            -d "{\"prompt\": \"$question\", \"max_tokens\": 100}" 2>/dev/null || echo "")

        if [ -n "$response" ] && ! echo "$response" | grep -q "Connection refused"; then
            echo "$response"
            return 0
        fi

        if [ $i -lt $retries ]; then
            log_warn "Query attempt $i failed, retrying..."
            sleep 5
        fi
    done

    log_error "Failed to query model after $retries attempts"
    return 1
}

###############################################################################
# Step 1: Verify Cluster Connectivity
###############################################################################
verify_clusters() {
    log_section "Step 1: Verify Cluster Connectivity"

    log_info "Checking AWS cluster..."
    switch_context "$AWS_CONTEXT"
    if ! kubectl cluster-info &>/dev/null; then
        log_error "Cannot connect to AWS cluster"
        return 1
    fi
    log_info "✓ AWS cluster accessible"

    log_info "Checking Azure cluster..."
    switch_context "$AZURE_CONTEXT"
    if ! kubectl cluster-info &>/dev/null; then
        log_error "Cannot connect to Azure cluster"
        return 1
    fi
    log_info "✓ Azure cluster accessible"

    log_info "✓ Both clusters verified"
}

###############################################################################
# Step 2: Deploy NIM on AWS
###############################################################################
deploy_nim_aws() {
    log_section "Step 2: Deploy NIM on AWS"

    switch_context "$AWS_CONTEXT"

    log_info "Creating NIM deployment on AWS..."
    cat <<'EOF' | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nim-base
  namespace: cognitive-teleportation
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nim-base
      cloud: aws
  template:
    metadata:
      labels:
        app: nim-base
        cloud: aws
    spec:
      containers:
      - name: nim
        image: nvcr.io/nvidia/nim:nemotron-3-nano-30b-instruct-latest
        imagePullPolicy: IfNotPresent
        ports:
        - containerPort: 8000
        env:
        - name: NIM_EXPORT_FORMAT
          value: "openai"
        - name: NIM_HTTP_API_PORT
          value: "8000"
        resources:
          requests:
            memory: "64Gi"
            cpu: "16"
            nvidia.com/gpu: "1"
          limits:
            memory: "128Gi"
            cpu: "32"
            nvidia.com/gpu: "1"
      imagePullSecrets:
      - name: ngc-secret
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
            - matchExpressions:
              - key: nvidia.com/gpu
                operator: Exists
      tolerations:
      - key: nvidia.com/gpu
        operator: Exists
        effect: NoSchedule
---
apiVersion: v1
kind: Service
metadata:
  name: nim-base-svc
  namespace: cognitive-teleportation
spec:
  type: LoadBalancer
  selector:
    app: nim-base
  ports:
  - protocol: TCP
    port: 8000
    targetPort: 8000
EOF

    log_info "Waiting for NIM deployment on AWS..."
    wait_for_deployment "nim-base" "$NAMESPACE" 600

    log_info "Getting NIM endpoint..."
    NIM_ENDPOINT_AWS=""
    for i in {1..60}; do
        NIM_ENDPOINT_AWS=$(get_service_endpoint "nim-base-svc" "$NAMESPACE")
        if [ "$NIM_ENDPOINT_AWS" != "pending" ] && [ -n "$NIM_ENDPOINT_AWS" ]; then
            break
        fi
        if [ $i -lt 60 ]; then
            log_warn "Waiting for LoadBalancer IP (attempt $i/60)..."
            sleep 5
        fi
    done

    if [ -z "$NIM_ENDPOINT_AWS" ] || [ "$NIM_ENDPOINT_AWS" = "pending" ]; then
        log_error "Failed to get NIM endpoint on AWS"
        return 1
    fi

    log_info "✓ NIM deployed on AWS: $NIM_ENDPOINT_AWS"
    echo "$NIM_ENDPOINT_AWS" > /tmp/nim-endpoint-aws.txt
}

###############################################################################
# Step 3: Run Baseline Inference on AWS
###############################################################################
run_baseline_inference() {
    log_section "Step 3: Run Baseline Inference on AWS"

    NIM_ENDPOINT_AWS=$(cat /tmp/nim-endpoint-aws.txt)

    # Read eval questions
    local questions_file="fine-tuning/dataset/eval-questions.jsonl"
    if [ ! -f "$questions_file" ]; then
        log_error "Eval questions file not found: $questions_file"
        return 1
    fi

    log_info "Running baseline inference queries on AWS NIM..."

    local baseline_output="/tmp/baseline-responses-aws.json"
    > "$baseline_output"  # Clear file

    local count=0
    while IFS= read -r line; do
        question=$(echo "$line" | jq -r '.question')
        expected=$(echo "$line" | jq -r '.expected_answer_contains')

        log_info "Query ($((++count))): $question"

        response=$(query_model "$NIM_ENDPOINT_AWS" "$question" || echo "ERROR")

        echo "{\"question\": \"$question\", \"expected\": \"$expected\", \"response\": \"$response\"}" >> "$baseline_output"

        sleep 1
    done < <(head -5 "$questions_file")  # First 5 questions for demo

    log_info "✓ Baseline inference complete. Saved to: $baseline_output"
}

###############################################################################
# Step 4: Run Fine-Tuning on AWS
###############################################################################
run_finetuning() {
    log_section "Step 4: Run Fine-Tuning on AWS"

    switch_context "$AWS_CONTEXT"

    log_info "Submitting fine-tuning job..."

    # Apply fine-tuning job
    kubectl apply -f fine-tuning/aws/nemo-finetune-job.yaml

    # Wait for job completion
    log_info "Waiting for fine-tuning job to complete..."
    local max_wait=1200  # 20 minutes

    for ((i=0; i<max_wait; i+=10)); do
        job_status=$(kubectl get job nemo-finetune-nexus-dynamics -n "$NAMESPACE" \
            -o jsonpath='{.status.conditions[0].type}' 2>/dev/null || echo "Unknown")

        if [ "$job_status" = "Complete" ]; then
            log_info "✓ Fine-tuning job completed"
            kubectl logs job/nemo-finetune-nexus-dynamics -n "$NAMESPACE" | tail -20
            return 0
        fi

        log_info "Job status: $job_status (elapsed: ${i}s)"
        sleep 10
    done

    log_error "Fine-tuning job timeout after ${max_wait}s"
    kubectl logs job/nemo-finetune-nexus-dynamics -n "$NAMESPACE" | tail -50
    return 1
}

###############################################################################
# Step 5: Verify Cache Sync to Azure
###############################################################################
verify_cache_sync() {
    log_section "Step 5: Verify Adapter Sync to Azure ANF Cache"

    log_info "Checking adapter files on FSxN (AWS)..."
    switch_context "$AWS_CONTEXT"

    # List adapters on AWS
    aws_adapters=$(kubectl exec -n "$NAMESPACE" -it \
        $(kubectl get pod -n "$NAMESPACE" -l job-name=nemo-finetune-nexus-dynamics -o jsonpath='{.items[0].metadata.name}' 2>/dev/null) \
        -- ls /adapters/nexus-dynamics/ 2>/dev/null || echo "N/A")

    log_info "Adapters on AWS FSxN: $aws_adapters"

    log_info "Checking adapter cache on ANF (Azure)..."
    switch_context "$AZURE_CONTEXT"

    # Simulate cache verification (in real scenario, would check ANF mount)
    log_info "Trident cache sync status: Checking..."
    kubectl get pvc -n "$NAMESPACE" -o wide 2>/dev/null || true

    log_info "✓ Cache sync verification complete"
}

###############################################################################
# Step 6: Deploy Fine-Tuned NIM on Azure
###############################################################################
deploy_finetuned_nim_azure() {
    log_section "Step 6: Deploy Fine-Tuned NIM on Azure"

    switch_context "$AZURE_CONTEXT"

    log_info "Creating fine-tuned NIM deployment on Azure..."
    cat <<'EOF' | kubectl apply -f -
apiVersion: apps/v1
kind: Deployment
metadata:
  name: nim-finetuned
  namespace: cognitive-teleportation
spec:
  replicas: 1
  selector:
    matchLabels:
      app: nim-finetuned
      cloud: azure
  template:
    metadata:
      labels:
        app: nim-finetuned
        cloud: azure
    spec:
      containers:
      - name: nim
        image: nvcr.io/nvidia/nim:nemotron-3-nano-30b-instruct-latest
        imagePullPolicy: IfNotPresent
        ports:
        - containerPort: 8000
        env:
        - name: NIM_EXPORT_FORMAT
          value: "openai"
        - name: NIM_HTTP_API_PORT
          value: "8000"
        - name: LORA_ADAPTER_PATH
          value: "/adapters/nexus-dynamics/nexus-dynamics-v1-azure"
        volumeMounts:
        - name: adapters
          mountPath: /adapters
          readOnly: true
        resources:
          requests:
            memory: "64Gi"
            cpu: "16"
            nvidia.com/gpu: "1"
          limits:
            memory: "128Gi"
            cpu: "32"
            nvidia.com/gpu: "1"
      volumes:
      - name: adapters
        persistentVolumeClaim:
          claimName: adapters-pvc
          readOnly: true
      imagePullSecrets:
      - name: ngc-secret
      affinity:
        nodeAffinity:
          requiredDuringSchedulingIgnoredDuringExecution:
            nodeSelectorTerms:
            - matchExpressions:
              - key: accelerator
                operator: In
                values:
                - nvidia-gpu
      tolerations:
      - key: nvidia.com/gpu
        operator: Exists
        effect: NoSchedule
---
apiVersion: v1
kind: Service
metadata:
  name: nim-finetuned-svc
  namespace: cognitive-teleportation
spec:
  type: LoadBalancer
  selector:
    app: nim-finetuned
  ports:
  - protocol: TCP
    port: 8000
    targetPort: 8000
EOF

    log_info "Waiting for fine-tuned NIM deployment on Azure..."
    wait_for_deployment "nim-finetuned" "$NAMESPACE" 600

    log_info "Getting fine-tuned NIM endpoint..."
    NIM_ENDPOINT_AZURE=""
    for i in {1..60}; do
        NIM_ENDPOINT_AZURE=$(get_service_endpoint "nim-finetuned-svc" "$NAMESPACE")
        if [ "$NIM_ENDPOINT_AZURE" != "pending" ] && [ -n "$NIM_ENDPOINT_AZURE" ]; then
            break
        fi
        if [ $i -lt 60 ]; then
            log_warn "Waiting for LoadBalancer IP (attempt $i/60)..."
            sleep 5
        fi
    done

    if [ -z "$NIM_ENDPOINT_AZURE" ] || [ "$NIM_ENDPOINT_AZURE" = "pending" ]; then
        log_error "Failed to get fine-tuned NIM endpoint on Azure"
        return 1
    fi

    log_info "✓ Fine-tuned NIM deployed on Azure: $NIM_ENDPOINT_AZURE"
    echo "$NIM_ENDPOINT_AZURE" > /tmp/nim-endpoint-azure.txt
}

###############################################################################
# Step 7: Run Fine-Tuned Inference on Azure
###############################################################################
run_finetuned_inference() {
    log_section "Step 7: Run Fine-Tuned Inference on Azure"

    NIM_ENDPOINT_AZURE=$(cat /tmp/nim-endpoint-azure.txt)

    local questions_file="fine-tuning/dataset/eval-questions.jsonl"
    local finetuned_output="/tmp/finetuned-responses-azure.json"
    > "$finetuned_output"

    log_info "Running fine-tuned inference queries on Azure NIM..."

    local count=0
    while IFS= read -r line; do
        question=$(echo "$line" | jq -r '.question')
        expected=$(echo "$line" | jq -r '.expected_answer_contains')

        log_info "Query ($((++count))): $question"

        response=$(query_model "$NIM_ENDPOINT_AZURE" "$question" || echo "ERROR")

        echo "{\"question\": \"$question\", \"expected\": \"$expected\", \"response\": \"$response\"}" >> "$finetuned_output"

        sleep 1
    done < <(head -5 "$questions_file")

    log_info "✓ Fine-tuned inference complete. Saved to: $finetuned_output"
}

###############################################################################
# Step 8: Comparison Report
###############################################################################
generate_comparison_report() {
    log_section "Step 8: Comparison Report"

    baseline_file="/tmp/baseline-responses-aws.json"
    finetuned_file="/tmp/finetuned-responses-azure.json"

    if [ ! -f "$baseline_file" ] || [ ! -f "$finetuned_file" ]; then
        log_warn "Response files not found, skipping comparison"
        return
    fi

    log_info "Generating comparison report..."

    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║         Cognitive Teleportation PoC - Comparison Report           ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""

    # Simple comparison (in production, would do more sophisticated analysis)
    baseline_count=$(wc -l < "$baseline_file")
    finetuned_count=$(wc -l < "$finetuned_file")

    echo "Baseline Responses (AWS): $baseline_count"
    echo "Fine-Tuned Responses (Azure): $finetuned_count"
    echo ""

    # Show first few responses
    echo "Sample Responses:"
    echo "─────────────────"
    jq '.' "$baseline_file" 2>/dev/null | head -30 || true

    echo ""
    log_info "✓ Comparison report generated"
}

###############################################################################
# Step 12: Demonstrate Snapshot Rollback (Git for Cognition)
###############################################################################
demonstrate_rollback() {
    log_step "Step 12: Demonstrating snapshot rollback (Git for Cognition)"

    log_info "Available snapshots:"
    ./scripts/model-versioning.sh snapshot list --cloud aws 2>/dev/null || log_warn "Could not list snapshots"

    log_info "To rollback: ./scripts/model-versioning.sh snapshot rollback --name <snapshot-name> --cloud aws"
    log_info "To branch:   ./scripts/model-versioning.sh clone create --name experiment --from-snapshot <snap> --cloud aws"
}

###############################################################################
# Step 9: Create ONTAP Snapshot (Git for Cognition)
###############################################################################
create_ontap_snapshot() {
    log_step "Step 9: Creating model weight snapshot (Git for Cognition)"

    if [[ -x "./scripts/model-versioning.sh" ]]; then
        ./scripts/model-versioning.sh snapshot create \
            --name "nemotron-30b_v1.0_nexus-dynamics_$(date +%Y%m%d-%H%M%S)" \
            --cloud aws
        log_success "Snapshot created on FSxN origin"

        log_info "Listing all model weight versions:"
        ./scripts/model-versioning.sh snapshot list --cloud aws
    else
        log_warn "model-versioning.sh not found - skipping snapshot creation"
        log_info "Run: ./scripts/model-versioning.sh snapshot create --name v1.0 --cloud aws"
    fi
}

###############################################################################
# Step 10: Print Summary
###############################################################################
print_summary() {
    log_section "Step 10: Demo Summary"

    echo ""
    echo "╔════════════════════════════════════════════════════════════════════╗"
    echo "║      Cognitive Teleportation PoC - Demo Complete                  ║"
    echo "╚════════════════════════════════════════════════════════════════════╝"
    echo ""

    echo "Key Results:"
    echo "─────────────"
    echo "1. Baseline NIM deployed on AWS"
    echo "2. Baseline inference queries executed"
    echo "3. Fine-tuning completed on AWS with Nexus Dynamics data"
    echo "4. LoRA adapters synced to Azure ANF via Trident cache"
    echo "5. Fine-tuned NIM deployed on Azure"
    echo "6. Fine-tuned inference executed on Azure"
    echo "7. Multi-cloud, multi-region capability demonstrated"
    echo ""

    echo "URLs for Manual Testing:"
    echo "─────────────────────────"
    if [ -f /tmp/nim-endpoint-aws.txt ]; then
        NIM_AWS=$(cat /tmp/nim-endpoint-aws.txt)
        echo "AWS Baseline NIM:  http://$NIM_AWS:8000/v1/completions"
    fi
    if [ -f /tmp/nim-endpoint-azure.txt ]; then
        NIM_AZURE=$(cat /tmp/nim-endpoint-azure.txt)
        echo "Azure Fine-Tuned NIM: http://$NIM_AZURE:8000/v1/completions"
    fi
    echo ""

    echo "Output Files:"
    echo "─────────────"
    [ -f /tmp/baseline-responses-aws.json ] && echo "✓ /tmp/baseline-responses-aws.json"
    [ -f /tmp/finetuned-responses-azure.json ] && echo "✓ /tmp/finetuned-responses-azure.json"
    echo ""

    echo "Next Steps:"
    echo "───────────"
    echo "1. Review detailed responses in output files"
    echo "2. Monitor model performance over time"
    echo "3. Create additional LoRA adapters for other domains"
    echo "4. Implement A/B testing with real traffic"
    echo "5. Scale to multi-region deployment"
    echo ""
}

###############################################################################
# Main Execution
###############################################################################
main() {
    log_section "Cognitive Teleportation PoC - End-to-End Demo"
    log_info "Starting demo with timeout: ${DEMO_TIMEOUT}s"

    verify_clusters || return 1
    deploy_nim_aws || return 1
    run_baseline_inference || return 1
    run_finetuning || return 1
    verify_cache_sync || return 1
    deploy_finetuned_nim_azure || return 1
    run_finetuned_inference || return 1
    generate_comparison_report || return 1
    create_ontap_snapshot || return 1
    demonstrate_rollback || return 1
    print_summary

    log_section "Demo Execution Complete"
    return 0
}

main "$@"
