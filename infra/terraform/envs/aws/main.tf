terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.80, < 6.0"
    }
  }
  # Partial config -> `terraform init -backend-config=backend.hcl`
  # S3 native locking (use_lockfile) — no DynamoDB table needed.
  backend "s3" {}
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = var.name, Env = "demo", Cloud = "aws" }
  }
}

module "cluster" {
  source             = "../../modules/aws-eks"
  name               = var.name
  kubernetes_version = var.kubernetes_version
  api_allowed_cidrs  = var.api_allowed_cidrs
}

# ---- GitHub Actions OIDC (keyless CI) ------------------------------------
resource "aws_iam_openid_connect_provider" "github" {
  count           = var.github_repo == "" ? 0 : 1
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"] # ignored by AWS, required by older providers
}

data "aws_iam_policy_document" "github_trust" {
  count = var.github_repo == "" ? 0 : 1

  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github[0].arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # Only PR plans and the protected `infra-aws` environment can assume this role.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"

      values = [
        "repo:${var.github_repo}:pull_request",
        "repo:${var.github_repo}:environment:infra-aws",
      ]
    }
  }
}

resource "aws_iam_role" "github_terraform" {
  count              = var.github_repo == "" ? 0 : 1
  name               = "${var.name}-github-terraform"
  assume_role_policy = data.aws_iam_policy_document.github_trust[0].json
}

# Broad for a demo. Production: split plan (ReadOnly) vs apply roles + a scoped policy.
resource "aws_iam_role_policy_attachment" "github_terraform" {
  count      = var.github_repo == "" ? 0 : 1
  role       = aws_iam_role.github_terraform[0].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}
