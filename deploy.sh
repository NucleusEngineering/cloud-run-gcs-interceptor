# Copyright 2024 Google LLC

# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at

# 	https://www.apache.org/licenses/LICENSE-2.0

# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

#!/usr/bin/env bash
# ==============================================================================
# Deploy Script: Automates Cloud Run Image Proxy Migration on GCP
# ==============================================================================

set -euo pipefail

# Color formatting for beautiful terminal output
green() { echo -e "\e[32m$1\e[0m"; }
cyan() { echo -e "\e[36m$1\e[0m"; }
red() { echo -e "\e[31m$1\e[0m"; }
yellow() { echo -e "\e[33m$1\e[0m"; }

# Check for required commands
for cmd in gcloud terraform; do
    if ! command -v "$cmd" &> /dev/null; then
        red "Error: '$cmd' is required but not installed. Please install it to continue."
        exit 1
    fi
done

# Prompt for Project ID if not set via environment variable
GCP_PROJECT="${GCP_PROJECT:-}"
if [ -z "$GCP_PROJECT" ]; then
    cyan "Checking currently active gcloud project..."
    GCP_PROJECT=$(gcloud config get-value project 2>/dev/null || true)
    
    if [ -z "$GCP_PROJECT" ]; then
        yellow "No active gcloud project found."
        read -rp "Please enter your GCP Project ID: " GCP_PROJECT
    else
        green "Found active project: $GCP_PROJECT"
        read -rp "Use this project? [Y/n]: " use_active
        if [[ "$use_active" =~ ^[nN] ]]; then
            read -rp "Enter GCP Project ID: " GCP_PROJECT
        fi
    fi
fi

if [ -z "$GCP_PROJECT" ]; then
    red "Error: Project ID is required."
    exit 1
fi

REGION="europe-west10"
REPO_NAME="cloud-intercept-repo"
IMAGE_NAME="image-proxy"
TAG="latest"
IMAGE_URI="${REGION}-docker.pkg.dev/${GCP_PROJECT}/${REPO_NAME}/${IMAGE_NAME}:${TAG}"

echo "========================================================"
cyan "  Starting Deployment on Project: $GCP_PROJECT"
cyan "  Region: $REGION"
cyan "  Target Image: $IMAGE_URI"
echo "========================================================"

# 1. Enable Required GCP APIs
echo ""
cyan "Step 1: Enabling required GCP APIs..."
gcloud services enable \
    artifactregistry.googleapis.com \
    run.googleapis.com \
    compute.googleapis.com \
    cloudbuild.googleapis.com \
    storage.googleapis.com \
    --project="$GCP_PROJECT"
green "✓ APIs enabled successfully!"

# 2. Create Artifact Registry Repository (if it doesn't exist)
echo ""
cyan "Step 2: Creating Artifact Registry Repository..."
if ! gcloud artifacts repositories describe "$REPO_NAME" --location="$REGION" --project="$GCP_PROJECT" &>/dev/null; then
    gcloud artifacts repositories create "$REPO_NAME" \
        --repository-format=docker \
        --location="$REGION" \
        --description="Docker repository for cloud intercept image proxy" \
        --project="$GCP_PROJECT"
    green "✓ Artifact Registry repository '$REPO_NAME' created!"
else
    green "✓ Artifact Registry repository '$REPO_NAME' already exists."
fi

# 3. Build & Push Container using Cloud Build (Serverless compilation - no local Docker needed)
echo ""
cyan "Step 3: Building and pushing Docker container using Google Cloud Build..."
gcloud builds submit --tag "$IMAGE_URI" --project="$GCP_PROJECT" .
green "✓ Container successfully compiled, packaged, and pushed to: $IMAGE_URI"

# 4. Run Terraform to Deploy Infrastructure
echo ""
cyan "Step 4: Provisioning infrastructure via Terraform..."

# Check if terraform needs initialization
if [ ! -d ".terraform" ]; then
    cyan "Initializing Terraform..."
    terraform init
fi

# Apply the Terraform configuration
# We override the default placeholder image with our freshly built and pushed Go image URI
cyan "Applying Terraform plan..."
terraform apply \
    -var="project_id=${GCP_PROJECT}" \
    -var="region=${REGION}" \
    -var="image_uri=${IMAGE_URI}" \
    -auto-approve

# Extract and display outputs
echo ""
echo "========================================================"
green "🎉 DEPLOYMENT COMPLETE! 🎉"
echo "========================================================"
echo ""
cyan "Below are your resource details:"
echo "--------------------------------------------------------"
terraform output

echo ""
yellow "Next Steps to Test:"
echo "1. Upload a test image to the original bucket:"
echo "   gcloud storage cp your-local-image.jpg gs://\$(terraform output -raw original_images_bucket)/test.jpg"
echo ""
echo "2. Request a resized version of the image through the Load Balancer IP:"
echo "   curl -I http://\$(terraform output -raw load_balancer_ip)/test_128x128.jpg"
echo "   (You should receive a HTTP/1.1 200 OK and see the resized file created in the bucket)"
echo ""
echo "3. Confirm the resized file now exists in your original bucket:"
echo "   gcloud storage ls gs://\$(terraform output -raw original_images_bucket)"
echo "========================================================"
