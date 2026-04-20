#!/usr/bin/env python3
"""
Submit a fine-tuning job to Azure ML using the Azure ML SDK v2.

This script:
1. Authenticates to Azure
2. Creates or retrieves a compute cluster
3. Configures datastores pointing to ANF volumes
4. Submits a training job using Azure ML's command job interface
5. Monitors the job until completion

Usage:
    python azureml-finetune.py \
        --subscription-id <subscription-id> \
        --resource-group <resource-group> \
        --workspace-name <workspace-name> \
        --compute-name gpu-cluster \
        --vm-size Standard_ND6s \
        --min-instances 1 \
        --max-instances 4
"""

import argparse
import logging
from datetime import datetime
from pathlib import Path
from typing import Optional

from azure.ai.ml import (
    MLClient,
    command,
    Input,
    Output,
)
from azure.ai.ml.constants import AssetTypes, InputOutputModes
from azure.ai.ml.entities import (
    AmlCompute,
    Environment,
    Data,
)
from azure.identity import DefaultAzureCredential

# Configure logging
logging.basicConfig(
    level=logging.INFO,
    format="[%(asctime)s] %(levelname)s - %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
logger = logging.getLogger(__name__)


def get_ml_client(
    subscription_id: str,
    resource_group: str,
    workspace_name: str,
) -> MLClient:
    """
    Authenticate to Azure and create MLClient.

    Uses DefaultAzureCredential, which works with:
    - Azure CLI authentication (az login)
    - Environment variables (AZURE_CLIENT_ID, AZURE_CLIENT_SECRET, AZURE_TENANT_ID)
    - Managed identity on Azure VMs

    Args:
        subscription_id: Azure subscription ID
        resource_group: Azure resource group name
        workspace_name: Azure ML workspace name

    Returns:
        MLClient: Authenticated client for Azure ML operations
    """
    logger.info(f"Authenticating to Azure...")
    logger.info(f"Subscription: {subscription_id}")
    logger.info(f"Resource Group: {resource_group}")
    logger.info(f"Workspace: {workspace_name}")

    # DefaultAzureCredential tries multiple auth methods in order:
    # 1. Environment variables
    # 2. Managed identity (if on Azure VM/AKS)
    # 3. Azure CLI cached credentials (if logged in with `az login`)
    # 4. Interactive browser login (prompts user)
    credential = DefaultAzureCredential()

    ml_client = MLClient(
        credential=credential,
        subscription_id=subscription_id,
        resource_group_name=resource_group,
        workspace_name=workspace_name,
    )

    logger.info(f"Successfully authenticated to Azure ML")
    return ml_client


def create_or_get_compute_cluster(
    ml_client: MLClient,
    compute_name: str,
    vm_size: str = "Standard_ND6s",
    min_instances: int = 1,
    max_instances: int = 4,
    idle_time_before_shutdown: int = 120,
) -> str:
    """
    Create or retrieve a GPU compute cluster in Azure ML.

    Azure ML compute cluster auto-scales based on job demand and can
    auto-shutdown after idle time to save costs.

    Args:
        ml_client: Azure ML client
        compute_name: Name for the compute cluster
        vm_size: Azure VM size (e.g., Standard_ND6s with 1x V100, Standard_ND96asr_v4 with 8x A100)
        min_instances: Minimum number of nodes when scaling down
        max_instances: Maximum number of nodes when scaling up
        idle_time_before_shutdown: Minutes of idle time before auto-shutting down (saves costs)

    Returns:
        str: Compute cluster name

    Reference:
        Azure VM sizes: https://docs.microsoft.com/en-us/azure/virtual-machines/sizes
        - Standard_ND6s: 1x V100, 6 cores, 56GB RAM, ~$900/month
        - Standard_ND40rs_v2: 8x V100, 40 cores, 672GB RAM
        - Standard_ND96asr_v4: 8x A100, 96 cores, 900GB RAM, ~$20k/month
    """
    logger.info(f"Checking for compute cluster: {compute_name}")

    try:
        # Try to get existing compute cluster
        compute = ml_client.compute.get(compute_name)
        logger.info(f"Found existing compute cluster: {compute_name}")
        logger.info(f"  Type: {compute.type}")
        logger.info(f"  VM Size: {compute.size}")
        logger.info(f"  Provisioning State: {compute.provisioning_state}")
        return compute_name
    except Exception:
        # Create new compute cluster
        logger.info(f"Compute cluster not found. Creating {compute_name}...")

        gpu_compute = AmlCompute(
            name=compute_name,
            type="amlcompute",
            size=vm_size,
            min_instances=min_instances,
            max_instances=max_instances,
            idle_time_before_shutdown_minutes=idle_time_before_shutdown,
            tier="dedicated",  # Use dedicated resources (vs. low-priority/spot)
        )

        logger.info(f"Provisioning compute cluster...")
        logger.info(f"  Name: {compute_name}")
        logger.info(f"  VM Size: {vm_size}")
        logger.info(f"  Min Instances: {min_instances}")
        logger.info(f"  Max Instances: {max_instances}")

        compute = ml_client.compute.begin_create_or_update(gpu_compute).result()
        logger.info(f"Successfully created compute cluster: {compute_name}")
        return compute_name


def get_or_create_datastore(
    ml_client: MLClient,
    datastore_name: str,
    file_share_name: str,
    storage_account_name: str,
    storage_account_key: str,
) -> str:
    """
    Create or retrieve a datastore pointing to Azure Storage account.

    Datastores are Azure ML's abstraction for data storage (Azure Blob, File Share, ADLS, etc.).
    For ANF (Azure NetApp Files) mounted via NFS, use ANF mount paths directly.

    Args:
        ml_client: Azure ML client
        datastore_name: Name for the datastore (Azure ML side)
        file_share_name: Azure File Share name
        storage_account_name: Storage account name
        storage_account_key: Storage account key (access credential)

    Returns:
        str: Datastore name
    """
    logger.info(f"Checking for datastore: {datastore_name}")

    try:
        # Try to get existing datastore
        datastore = ml_client.datastores.get(datastore_name)
        logger.info(f"Found existing datastore: {datastore_name}")
        return datastore_name
    except Exception:
        # For ANF datastores, typically you'd configure via Kubernetes storage classes
        # instead of Azure ML datastores. Here's a placeholder for Azure File Share:
        logger.info(f"Datastore {datastore_name} not found (expected for ANF via Kubernetes)")
        return datastore_name


def submit_training_job(
    ml_client: MLClient,
    job_name: str,
    compute_name: str,
    training_script_path: str = "/mnt/batch/tasks/shared/PS_Workspaces/WorkspaceName/fine-tuning/aws/finetune.py",
    training_data_path: str = "/mnt/batch/tasks/shared/data",
    output_dir: str = "/adapters/nexus-dynamics",
    environment_docker_image: str = "nvcr.io/nvidia/pytorch:24.01-py3",
    num_epochs: int = 3,
    batch_size: int = 4,
    learning_rate: float = 1e-4,
    lora_rank: int = 16,
) -> str:
    """
    Submit a fine-tuning command job to Azure ML.

    Azure ML command jobs are a simple way to submit Python scripts with
    specified compute and data inputs/outputs.

    Args:
        ml_client: Azure ML client
        job_name: Name for the training job
        compute_name: Compute cluster to run on
        training_script_path: Path to training script
        training_data_path: Path to training data
        output_dir: Directory for adapter output
        environment_docker_image: Docker image for training environment
        num_epochs: Number of training epochs
        batch_size: Batch size
        learning_rate: Learning rate for fine-tuning
        lora_rank: LoRA rank parameter

    Returns:
        str: Job name (for status polling)
    """
    logger.info(f"Preparing to submit training job: {job_name}")

    # Prepare the training environment
    # This specifies the Docker image and dependencies for the training job
    training_env = Environment(
        image=environment_docker_image,
        name=f"nemo-training-{datetime.now().strftime('%Y%m%d_%H%M%S')}",
        description="NeMo fine-tuning environment with LoRA",
    )

    logger.info(f"Training environment:")
    logger.info(f"  Image: {environment_docker_image}")

    # Build command to run training script
    # Arguments are passed to the Python script
    command_string = (
        f"python finetune.py "
        f"--base_model_path /models/nemotron-30b "
        f"--train_data {training_data_path}/sample-domain-data.jsonl "
        f"--output_dir {output_dir} "
        f"--adapter_name nexus-dynamics-azure "
        f"--num_epochs {num_epochs} "
        f"--batch_size {batch_size} "
        f"--learning_rate {learning_rate} "
        f"--lora_rank {lora_rank} "
        f"--save_checkpoints"
    )

    logger.info(f"Command: {command_string}")

    # Define the command job
    # Inputs: data mounted into the job
    # Outputs: data saved from the job
    job = command(
        code=".",  # Code directory (should contain finetune.py)
        command=command_string,
        inputs={
            "training_data": Input(
                type=AssetTypes.URI_FOLDER,
                path=training_data_path,
                mode=InputOutputModes.READ_ONLY,  # Read-only access to training data
            ),
            "model_weights": Input(
                type=AssetTypes.URI_FOLDER,
                path="/models",
                mode=InputOutputModes.READ_ONLY,
            ),
        },
        outputs={
            "adapters": Output(
                type=AssetTypes.URI_FOLDER,
                path=output_dir,
                mode=InputOutputModes.READ_WRITE,  # Write access for adapter outputs
            ),
        },
        environment=training_env,
        compute=compute_name,
        name=job_name,
        display_name="NeMo LoRA Fine-Tuning (Azure ML)",
        description="Fine-tune Nemotron-30B with LoRA on Nexus Dynamics domain data",
        experiment_name="cognitive-teleportation",
        tags={
            "project": "cognitive-teleportation",
            "model": "nemotron-30b",
            "technique": "lora",
            "domain": "nexus-dynamics",
            "cloud": "azure",
        },
    )

    logger.info(f"Submitting training job to Azure ML...")
    submitted_job = ml_client.create_or_update(job)

    logger.info(f"Job submitted successfully!")
    logger.info(f"  Job Name: {submitted_job.name}")
    logger.info(f"  Job ID: {submitted_job.id}")
    logger.info(f"  Status: {submitted_job.status}")
    logger.info(f"  Portal URL: {submitted_job.services.studio_url if hasattr(submitted_job, 'services') else 'N/A'}")

    return submitted_job.name


def monitor_job(
    ml_client: MLClient,
    job_name: str,
    poll_interval: int = 30,
    max_wait_time: int = 86400,  # 24 hours
) -> bool:
    """
    Monitor a training job until completion.

    Polls the job status periodically and prints updates. Stops when the job
    completes (success or failure) or max wait time is reached.

    Args:
        ml_client: Azure ML client
        job_name: Name of the job to monitor
        poll_interval: Seconds between status checks
        max_wait_time: Maximum time to wait (seconds)

    Returns:
        bool: True if job succeeded, False if failed or timed out
    """
    logger.info(f"Monitoring job: {job_name}")
    logger.info(f"Poll interval: {poll_interval}s, Max wait time: {max_wait_time}s")

    import time

    elapsed = 0
    while elapsed < max_wait_time:
        job = ml_client.jobs.get(job_name)

        logger.info(f"Job Status: {job.status} | Elapsed: {elapsed}s")

        # Check for terminal states
        if job.status in ["Completed", "Succeeded"]:
            logger.info(f"Job completed successfully!")
            return True
        elif job.status in ["Failed", "Cancelled"]:
            logger.error(f"Job {job.status}: {job.error if hasattr(job, 'error') else 'Unknown error'}")
            return False

        # Wait before next poll
        time.sleep(poll_interval)
        elapsed += poll_interval

    logger.error(f"Job monitoring timed out after {max_wait_time}s")
    return False


def main():
    """Main entry point for Azure ML fine-tuning submission."""
    parser = argparse.ArgumentParser(
        description="Submit LoRA fine-tuning job to Azure ML"
    )

    # Azure credentials
    parser.add_argument(
        "--subscription-id",
        type=str,
        required=True,
        help="Azure subscription ID",
    )
    parser.add_argument(
        "--resource-group",
        type=str,
        required=True,
        help="Azure resource group name",
    )
    parser.add_argument(
        "--workspace-name",
        type=str,
        required=True,
        help="Azure ML workspace name",
    )

    # Compute cluster configuration
    parser.add_argument(
        "--compute-name",
        type=str,
        default="gpu-cluster-nexus",
        help="Name for the compute cluster",
    )
    parser.add_argument(
        "--vm-size",
        type=str,
        default="Standard_ND6s",
        choices=["Standard_ND6s", "Standard_ND40rs_v2", "Standard_ND96asr_v4"],
        help="Azure VM size for compute cluster",
    )
    parser.add_argument(
        "--min-instances",
        type=int,
        default=1,
        help="Minimum number of compute instances",
    )
    parser.add_argument(
        "--max-instances",
        type=int,
        default=4,
        help="Maximum number of compute instances",
    )

    # Data paths
    parser.add_argument(
        "--training-data-path",
        type=str,
        default="/data",
        help="Path to training data on ANF",
    )
    parser.add_argument(
        "--output-dir",
        type=str,
        default="/adapters/nexus-dynamics",
        help="Output directory for adapters on ANF",
    )

    # Training parameters
    parser.add_argument(
        "--num-epochs",
        type=int,
        default=3,
        help="Number of training epochs",
    )
    parser.add_argument(
        "--batch-size",
        type=int,
        default=4,
        help="Training batch size",
    )
    parser.add_argument(
        "--learning-rate",
        type=float,
        default=1e-4,
        help="Learning rate for fine-tuning",
    )
    parser.add_argument(
        "--lora-rank",
        type=int,
        default=16,
        help="LoRA rank parameter",
    )

    # Job configuration
    parser.add_argument(
        "--job-name",
        type=str,
        default=f"nemo-finetune-{datetime.now().strftime('%Y%m%d_%H%M%S')}",
        help="Name for the training job",
    )
    parser.add_argument(
        "--monitor",
        action="store_true",
        help="Monitor job until completion",
    )
    parser.add_argument(
        "--wait-timeout",
        type=int,
        default=86400,
        help="Max seconds to wait for job completion",
    )

    args = parser.parse_args()

    logger.info("=== Azure ML Fine-Tuning Job Submission ===")

    # Authenticate and create client
    ml_client = get_ml_client(
        subscription_id=args.subscription_id,
        resource_group=args.resource_group,
        workspace_name=args.workspace_name,
    )

    # Create or get compute cluster
    compute_name = create_or_get_compute_cluster(
        ml_client=ml_client,
        compute_name=args.compute_name,
        vm_size=args.vm_size,
        min_instances=args.min_instances,
        max_instances=args.max_instances,
    )

    # Submit training job
    job_name = submit_training_job(
        ml_client=ml_client,
        job_name=args.job_name,
        compute_name=compute_name,
        training_data_path=args.training_data_path,
        output_dir=args.output_dir,
        num_epochs=args.num_epochs,
        batch_size=args.batch_size,
        learning_rate=args.learning_rate,
        lora_rank=args.lora_rank,
    )

    logger.info(f"Job submission complete: {job_name}")

    # Monitor job if requested
    if args.monitor:
        logger.info("Starting job monitoring...")
        success = monitor_job(
            ml_client=ml_client,
            job_name=job_name,
            max_wait_time=args.wait_timeout,
        )

        if success:
            logger.info("Training job succeeded!")
        else:
            logger.error("Training job failed!")
            return 1

    logger.info("=== Job Submission Complete ===")
    return 0


if __name__ == "__main__":
    exit(main())
