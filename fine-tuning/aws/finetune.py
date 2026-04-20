#!/usr/bin/env python3
"""
Fine-tune a base model using LoRA (Low-Rank Adaptation) with Hugging Face PEFT.

This script performs parameter-efficient fine-tuning on a large language model
without modifying base model weights. The LoRA adapters are saved separately
and can be deployed independently.

Usage:
    python finetune.py \
        --base_model_path /models/nemotron-30b \
        --train_data /data/sample-domain-data.jsonl \
        --output_dir /adapters/nexus-dynamics \
        --adapter_name nexus-dynamics-v1 \
        --lora_rank 16 \
        --num_epochs 3
"""

import argparse
import json
import logging
import os
from datetime import datetime
from pathlib import Path
from typing import Optional

import numpy as np
import torch
import torch.nn as nn
from datasets import Dataset
from peft import LoraConfig, get_peft_model
from torch.utils.data import DataLoader
from transformers import (
    AutoModelForCausalLM,
    AutoTokenizer,
    default_data_collator,
    get_linear_schedule_with_warmup,
)

# Configure logging with timestamps
logging.basicConfig(
    level=logging.INFO,
    format="[%(asctime)s] %(levelname)s - %(message)s",
    datefmt="%Y-%m-%d %H:%M:%S",
)
logger = logging.getLogger(__name__)


def setup_device() -> torch.device:
    """
    Setup and verify GPU device availability.

    Returns:
        torch.device: CUDA device if available, else CPU
    """
    if torch.cuda.is_available():
        device = torch.device("cuda")
        logger.info(f"GPU available: {torch.cuda.get_device_name(0)}")
        logger.info(f"GPU memory: {torch.cuda.get_device_properties(0).total_memory / 1e9:.2f} GB")
        logger.info(f"PyTorch version: {torch.__version__}")
    else:
        device = torch.device("cpu")
        logger.warning("GPU not available, using CPU (training will be very slow)")

    return device


def load_training_data(data_path: str, num_examples: Optional[int] = None) -> Dataset:
    """
    Load training data from JSONL file.

    Expected format:
        {"messages": [{"role": "system", "content": "..."}, {"role": "user", "content": "..."}, ...]}

    Args:
        data_path: Path to JSONL training file
        num_examples: Limit to first N examples (for testing). None = use all

    Returns:
        Dataset: Hugging Face Dataset object with training examples
    """
    logger.info(f"Loading training data from {data_path}")

    examples = []
    with open(data_path, "r") as f:
        for i, line in enumerate(f):
            if num_examples and i >= num_examples:
                break

            example = json.loads(line.strip())
            examples.append(example)

    if not examples:
        raise ValueError(f"No training examples found in {data_path}")

    logger.info(f"Loaded {len(examples)} training examples")

    # Convert to Hugging Face Dataset
    dataset = Dataset.from_dict({"messages": [ex["messages"] for ex in examples]})
    return dataset


def preprocess_data(dataset: Dataset, tokenizer, max_seq_length: int = 2048) -> Dataset:
    """
    Tokenize and format dataset for training.

    Converts conversation messages to input_ids and attention_mask.
    Concatenates all messages for each example into a single sequence.

    Args:
        dataset: Raw dataset with "messages" field
        tokenizer: Tokenizer to use for encoding
        max_seq_length: Maximum sequence length (tokens)

    Returns:
        Dataset: Processed dataset with input_ids and attention_mask
    """
    logger.info("Preprocessing training data")

    def tokenize_function(examples):
        """Convert messages to token IDs."""
        input_ids = []
        attention_masks = []

        for messages in examples["messages"]:
            # Format messages: convert to string by concatenating message content
            # Each message is: "role: content"
            text = ""
            for msg in messages:
                role = msg.get("role", "")
                content = msg.get("content", "")
                text += f"{role}: {content}\n"

            # Tokenize the concatenated text
            encoding = tokenizer(
                text,
                max_length=max_seq_length,
                padding="max_length",
                truncation=True,
                return_tensors=None,
            )

            input_ids.append(encoding["input_ids"])
            attention_masks.append(encoding["attention_mask"])

        return {
            "input_ids": input_ids,
            "attention_mask": attention_masks,
            "labels": input_ids,  # For causal LM, labels = input_ids
        }

    # Apply tokenization to entire dataset
    # Remove original "messages" column after tokenization
    processed_dataset = dataset.map(
        tokenize_function,
        batched=True,
        remove_columns=["messages"],
        desc="Tokenizing",
    )

    logger.info(f"Processed dataset shape: {processed_dataset}")
    return processed_dataset


def create_lora_config(
    lora_rank: int = 16,
    lora_alpha: int = 32,
    lora_dropout: float = 0.05,
    target_modules: Optional[list] = None,
) -> LoraConfig:
    """
    Create LoRA configuration for fine-tuning.

    LoRA adapts a model by adding trainable rank-r matrices to selected layers.
    This reduces trainable parameters from billions to millions.

    Args:
        lora_rank: Rank of the low-rank matrices (higher = more capacity)
        lora_alpha: Scaling factor (typically 2 * rank)
        lora_dropout: Dropout probability in LoRA layers
        target_modules: Which attention heads to apply LoRA to

    Returns:
        LoraConfig: PEFT LoRA configuration object
    """
    if target_modules is None:
        # Default targets for GPT-style models
        target_modules = ["q_proj", "v_proj", "k_proj", "o_proj"]

    logger.info(f"Creating LoRA config: rank={lora_rank}, alpha={lora_alpha}, dropout={lora_dropout}")
    logger.info(f"Target modules: {target_modules}")

    config = LoraConfig(
        r=lora_rank,
        lora_alpha=lora_alpha,
        target_modules=target_modules,
        lora_dropout=lora_dropout,
        bias="none",  # Don't add bias terms to LoRA layers
        task_type="CAUSAL_LM",  # For language modeling
    )

    return config


def train(
    model: nn.Module,
    train_dataloader: DataLoader,
    device: torch.device,
    num_epochs: int = 3,
    learning_rate: float = 1e-4,
    warmup_steps: int = 100,
    gradient_accumulation_steps: int = 4,
    gradient_clip_val: float = 1.0,
    checkpoint_dir: Optional[str] = None,
) -> dict:
    """
    Train the model with LoRA adapters.

    Args:
        model: PEFT model with LoRA adapters
        train_dataloader: DataLoader for training data
        device: torch.device for training
        num_epochs: Number of training epochs
        learning_rate: Learning rate for optimizer
        warmup_steps: Number of warmup steps
        gradient_accumulation_steps: Gradient accumulation factor
        gradient_clip_val: Gradient clipping threshold
        checkpoint_dir: Directory to save checkpoints

    Returns:
        dict: Training metrics (losses, etc.)
    """
    # Setup optimizer: only optimize trainable LoRA parameters
    trainable_params = filter(lambda p: p.requires_grad, model.parameters())
    optimizer = torch.optim.AdamW(trainable_params, lr=learning_rate, weight_decay=0.01)

    # Count trainable vs total parameters
    trainable_count = sum(p.numel() for p in model.parameters() if p.requires_grad)
    total_count = sum(p.numel() for p in model.parameters())
    logger.info(f"Total parameters: {total_count:,}")
    logger.info(f"Trainable parameters (LoRA): {trainable_count:,}")
    logger.info(f"Trainable ratio: {100 * trainable_count / total_count:.2f}%")

    # Setup learning rate scheduler
    num_training_steps = len(train_dataloader) * num_epochs // gradient_accumulation_steps
    scheduler = get_linear_schedule_with_warmup(
        optimizer,
        num_warmup_steps=warmup_steps,
        num_training_steps=num_training_steps,
    )

    logger.info(f"Training for {num_epochs} epochs ({num_training_steps} total steps)")
    logger.info(f"Learning rate: {learning_rate}, Warmup steps: {warmup_steps}")

    # Training loop
    model.to(device)
    model.train()

    training_metrics = {
        "epoch_losses": [],
        "step_losses": [],
        "learning_rates": [],
    }

    global_step = 0

    for epoch in range(num_epochs):
        epoch_loss = 0.0
        num_batches = 0
        optimizer.zero_grad()

        for batch_idx, batch in enumerate(train_dataloader):
            # Move batch to device
            input_ids = batch["input_ids"].to(device)
            attention_mask = batch["attention_mask"].to(device)

            # Forward pass: compute loss
            outputs = model(
                input_ids=input_ids,
                attention_mask=attention_mask,
                labels=input_ids,  # Labels = input_ids for CLM
            )
            loss = outputs.loss

            # Scale loss for gradient accumulation
            loss = loss / gradient_accumulation_steps
            loss.backward()

            epoch_loss += loss.item() * gradient_accumulation_steps
            num_batches += 1

            # Gradient accumulation: update only after N batches
            if (batch_idx + 1) % gradient_accumulation_steps == 0:
                # Gradient clipping: prevent exploding gradients
                torch.nn.utils.clip_grad_norm_(model.parameters(), gradient_clip_val)

                optimizer.step()
                scheduler.step()
                optimizer.zero_grad()
                global_step += 1

                # Log progress
                current_loss = epoch_loss / num_batches
                current_lr = scheduler.get_last_lr()[0]
                training_metrics["step_losses"].append(current_loss)
                training_metrics["learning_rates"].append(current_lr)

                if global_step % 50 == 0:
                    logger.info(
                        f"Epoch {epoch + 1}/{num_epochs} | "
                        f"Step {global_step} | "
                        f"Loss: {current_loss:.4f} | "
                        f"LR: {current_lr:.2e}"
                    )

        # End of epoch
        avg_epoch_loss = epoch_loss / num_batches
        training_metrics["epoch_losses"].append(avg_epoch_loss)

        logger.info(f"Epoch {epoch + 1} completed. Average loss: {avg_epoch_loss:.4f}")

        # Save checkpoint after each epoch
        if checkpoint_dir:
            checkpoint_path = Path(checkpoint_dir) / f"checkpoint-epoch-{epoch + 1}"
            logger.info(f"Saving checkpoint to {checkpoint_path}")
            model.save_pretrained(checkpoint_path)

    return training_metrics


def save_adapter(model, output_dir: str, adapter_name: str):
    """
    Save fine-tuned LoRA adapter weights.

    Only the adapter weights are saved (not the base model),
    making the adapter highly portable and compact.

    Args:
        model: PEFT model with trained adapters
        output_dir: Directory to save adapter
        adapter_name: Name of the adapter for metadata
    """
    adapter_path = Path(output_dir) / adapter_name
    adapter_path.mkdir(parents=True, exist_ok=True)

    logger.info(f"Saving LoRA adapter to {adapter_path}")

    # Save adapter weights
    model.save_pretrained(adapter_path)

    # Save metadata
    metadata = {
        "adapter_name": adapter_name,
        "model_type": "lora",
        "saved_at": datetime.now().isoformat(),
        "model_class": model.__class__.__name__,
    }

    metadata_path = adapter_path / "adapter_metadata.json"
    with open(metadata_path, "w") as f:
        json.dump(metadata, f, indent=2)

    logger.info(f"Adapter saved successfully")
    logger.info(f"Contents of {adapter_path}:")
    for file in sorted(adapter_path.glob("*")):
        size = file.stat().st_size if file.is_file() else "DIR"
        logger.info(f"  {file.name} ({size})")


def main():
    """Main entry point for fine-tuning script."""
    parser = argparse.ArgumentParser(
        description="Fine-tune a base model using LoRA with PEFT"
    )

    # Model arguments
    parser.add_argument(
        "--base_model_path",
        type=str,
        default="/models/nemotron-30b",
        help="Path to base model (local path or HF model ID)",
    )
    parser.add_argument(
        "--model_trust_remote_code",
        action="store_true",
        help="Trust remote code when loading model",
    )

    # Data arguments
    parser.add_argument(
        "--train_data",
        type=str,
        default="/data/sample-domain-data.jsonl",
        help="Path to training data JSONL file",
    )
    parser.add_argument(
        "--max_seq_length",
        type=int,
        default=2048,
        help="Maximum sequence length for tokenization",
    )
    parser.add_argument(
        "--num_examples",
        type=int,
        default=None,
        help="Limit training to N examples (for testing)",
    )

    # LoRA arguments
    parser.add_argument(
        "--lora_rank",
        type=int,
        default=16,
        help="LoRA rank (dimension of low-rank matrices)",
    )
    parser.add_argument(
        "--lora_alpha",
        type=int,
        default=32,
        help="LoRA alpha (scaling factor)",
    )
    parser.add_argument(
        "--lora_dropout",
        type=float,
        default=0.05,
        help="Dropout probability in LoRA layers",
    )
    parser.add_argument(
        "--lora_target_modules",
        type=str,
        default="q_proj,v_proj,k_proj,o_proj",
        help="Comma-separated list of target modules for LoRA",
    )

    # Training arguments
    parser.add_argument(
        "--num_epochs",
        type=int,
        default=3,
        help="Number of training epochs",
    )
    parser.add_argument(
        "--batch_size",
        type=int,
        default=4,
        help="Per-device batch size",
    )
    parser.add_argument(
        "--learning_rate",
        type=float,
        default=1e-4,
        help="Learning rate for fine-tuning",
    )
    parser.add_argument(
        "--warmup_steps",
        type=int,
        default=100,
        help="Number of warmup steps",
    )
    parser.add_argument(
        "--gradient_accumulation_steps",
        type=int,
        default=4,
        help="Gradient accumulation factor",
    )
    parser.add_argument(
        "--gradient_clip_val",
        type=float,
        default=1.0,
        help="Gradient clipping threshold",
    )

    # Output arguments
    parser.add_argument(
        "--output_dir",
        type=str,
        default="/adapters/nexus-dynamics",
        help="Directory to save fine-tuned adapters",
    )
    parser.add_argument(
        "--adapter_name",
        type=str,
        default="nexus-dynamics-v1",
        help="Name of the adapter for saving",
    )
    parser.add_argument(
        "--save_checkpoints",
        action="store_true",
        help="Save intermediate checkpoints during training",
    )

    # Other arguments
    parser.add_argument(
        "--seed",
        type=int,
        default=42,
        help="Random seed for reproducibility",
    )

    args = parser.parse_args()

    # Set random seed for reproducibility
    torch.manual_seed(args.seed)
    np.random.seed(args.seed)

    logger.info("=== Starting LoRA Fine-Tuning ===")
    logger.info(f"Base model: {args.base_model_path}")
    logger.info(f"Training data: {args.train_data}")
    logger.info(f"Output directory: {args.output_dir}")

    # Setup device
    device = setup_device()

    # Load tokenizer and model
    logger.info("Loading tokenizer...")
    tokenizer = AutoTokenizer.from_pretrained(
        args.base_model_path,
        trust_remote_code=args.model_trust_remote_code,
    )

    # Add padding token if not present
    if tokenizer.pad_token is None:
        tokenizer.pad_token = tokenizer.eos_token

    logger.info("Loading base model...")
    model = AutoModelForCausalLM.from_pretrained(
        args.base_model_path,
        torch_dtype=torch.bfloat16,  # Use bfloat16 for efficiency
        device_map="auto",
        trust_remote_code=args.model_trust_remote_code,
    )

    # Load and preprocess training data
    raw_dataset = load_training_data(args.train_data, args.num_examples)
    train_dataset = preprocess_data(raw_dataset, tokenizer, args.max_seq_length)

    # Create data loader
    train_dataloader = DataLoader(
        train_dataset,
        batch_size=args.batch_size,
        collate_fn=default_data_collator,
        shuffle=True,
    )

    # Create LoRA config and wrap model
    target_modules = [m.strip() for m in args.lora_target_modules.split(",")]
    lora_config = create_lora_config(
        lora_rank=args.lora_rank,
        lora_alpha=args.lora_alpha,
        lora_dropout=args.lora_dropout,
        target_modules=target_modules,
    )

    logger.info("Applying LoRA to base model...")
    model = get_peft_model(model, lora_config)

    # Determine checkpoint directory
    checkpoint_dir = None
    if args.save_checkpoints:
        checkpoint_dir = Path(args.output_dir) / "checkpoints"
        checkpoint_dir.mkdir(parents=True, exist_ok=True)

    # Train the model
    logger.info("Starting training...")
    metrics = train(
        model=model,
        train_dataloader=train_dataloader,
        device=device,
        num_epochs=args.num_epochs,
        learning_rate=args.learning_rate,
        warmup_steps=args.warmup_steps,
        gradient_accumulation_steps=args.gradient_accumulation_steps,
        gradient_clip_val=args.gradient_clip_val,
        checkpoint_dir=checkpoint_dir,
    )

    # Save final adapter
    save_adapter(model, args.output_dir, args.adapter_name)

    # Print training summary
    logger.info("=== Training Complete ===")
    logger.info(f"Final epoch loss: {metrics['epoch_losses'][-1]:.4f}")
    logger.info(f"Min epoch loss: {min(metrics['epoch_losses']):.4f}")
    logger.info(f"Final learning rate: {metrics['learning_rates'][-1]:.2e}")

    logger.info(f"Adapter saved to: {Path(args.output_dir) / args.adapter_name}")
    logger.info("Fine-tuning job completed successfully!")


if __name__ == "__main__":
    main()
