#!/usr/bin/env bash
# One-time: create the remote-state bucket for a cloud and write envs/<cloud>/backend.hcl.
# Usage: scripts/bootstrap-state.sh aws|gcp|azure
set -euo pipefail

CLOUD="${1:?usage: $0 aws|gcp|azure}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ENV_DIR="$ROOT/infra/terraform/envs/$CLOUD"

case "$CLOUD" in
  aws)
    REGION="${AWS_REGION:-ap-southeast-1}"
    ACCOUNT="$(aws sts get-caller-identity --query Account --output text)"
    BUCKET="mcaiops-tfstate-$ACCOUNT"
    aws s3api head-bucket --bucket "$BUCKET" 2>/dev/null || \
      aws s3api create-bucket --bucket "$BUCKET" --region "$REGION" \
        --create-bucket-configuration LocationConstraint="$REGION"
    aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
    aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration \
      '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"}}]}'
    aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
      BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
    cat > "$ENV_DIR/backend.hcl" <<EOF
bucket       = "$BUCKET"
key          = "aws/terraform.tfstate"
region       = "$REGION"
encrypt      = true
use_lockfile = true
EOF
    ;;
  gcp)
    PROJECT="${GCP_PROJECT:?set GCP_PROJECT}"
    REGION="${GCP_REGION:-asia-southeast1}"
    BUCKET="mcaiops-tfstate-$PROJECT"
    gcloud storage buckets describe "gs://$BUCKET" >/dev/null 2>&1 || \
      gcloud storage buckets create "gs://$BUCKET" --project "$PROJECT" --location "$REGION" \
        --uniform-bucket-level-access --public-access-prevention
    gcloud storage buckets update "gs://$BUCKET" --versioning
    printf 'bucket = "%s"\nprefix = "gcp"\n' "$BUCKET" > "$ENV_DIR/backend.hcl"
    ;;
  azure)
    LOCATION="${AZ_LOCATION:-southeastasia}"
    RG="mcaiops-tfstate-rg"
    SUB="$(az account show --query id -o tsv)"
    SA="mcaiopstf$(echo "$SUB" | tr -d '-' | cut -c1-12)"
    az group create -n "$RG" -l "$LOCATION" -o none
    az storage account show -n "$SA" -g "$RG" -o none 2>/dev/null || \
      az storage account create -n "$SA" -g "$RG" -l "$LOCATION" --sku Standard_LRS \
        --min-tls-version TLS1_2 --allow-blob-public-access false -o none
    az storage account blob-service-properties update --account-name "$SA" -g "$RG" --enable-versioning true -o none
    ME="$(az ad signed-in-user show --query id -o tsv)"
    az role assignment create --assignee "$ME" --role "Storage Blob Data Contributor" \
      --scope "$(az storage account show -n "$SA" -g "$RG" --query id -o tsv)" -o none || true
    az storage container create -n tfstate --account-name "$SA" --auth-mode login -o none
    cat > "$ENV_DIR/backend.hcl" <<EOF
resource_group_name  = "$RG"
storage_account_name = "$SA"
container_name       = "tfstate"
key                  = "azure/terraform.tfstate"
use_azuread_auth     = true
EOF
    ;;
  *) echo "unknown cloud: $CLOUD" >&2; exit 1 ;;
esac

echo "✅ state ready -> $ENV_DIR/backend.hcl"
