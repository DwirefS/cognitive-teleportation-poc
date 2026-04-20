# Multi-stage Dockerfile for Gradio Chat UI
# Cognitive Teleportation PoC

# ===== Build Stage =====
FROM python:3.11-slim as builder

WORKDIR /tmp

# Install build dependencies
RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements and build wheel packages
COPY requirements.txt .
RUN pip install --user --no-cache-dir --upgrade pip setuptools wheel && \
    pip install --user --no-cache-dir -r requirements.txt


# ===== Runtime Stage =====
FROM python:3.11-slim

LABEL maintainer="Cognitive Teleportation Team"
LABEL version="1.0.0"
LABEL description="Gradio chat UI for cognitive-teleportation-poc"

WORKDIR /app

# Install runtime dependencies only (no build tools)
RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Copy Python packages from builder
COPY --from=builder /root/.local /root/.local

# Set PATH to use local Python packages
ENV PATH=/root/.local/bin:$PATH
ENV PYTHONUNBUFFERED=1
ENV PYTHONDONTWRITEBYTECODE=1

# Create non-root user for security
RUN useradd -m -u 1000 -s /bin/bash gradio

# Copy application code
COPY app.py /app/app.py

# Set permissions
RUN chown -R gradio:gradio /app

# Switch to non-root user
USER gradio

# Health check
HEALTHCHECK --interval=30s --timeout=10s --start-period=40s --retries=3 \
    CMD python -c "import requests; requests.get('http://localhost:7860/', timeout=5)"

# Expose Gradio port
EXPOSE 7860

# Environment variables (can be overridden at runtime)
ENV NIM_API_URL=http://nim-service:8000/v1
ENV APP_TITLE="Cognitive Teleportation PoC"
ENV CLOUD_LOCATION="Unknown"
ENV LOG_LEVEL=INFO

# Run Gradio application
CMD ["python", "app.py"]
