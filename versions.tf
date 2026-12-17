terraform {
  required_version = ">= 1.10.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.95" # EKS 모듈 v20.37.2 요구: >= 5.95, < 6.0
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 2.16"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region  = var.region
  profile = var.aws_profile != "" ? var.aws_profile : null

  default_tags {
    tags = {
      Project   = var.project
      Customer  = var.customer
      ManagedBy = "terraform"
      Repo      = "refactory-lgcns6th/venfit-infra-customer"
    }
  }
}

# 클러스터가 만들어진 뒤 add-on(Helm) 설치에 쓴다
provider "helm" {
  kubernetes {
    host                   = module.eks.cluster_endpoint
    cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
    exec {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args = concat(
        ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region],
        var.aws_profile != "" ? ["--profile", var.aws_profile] : []
      )
    }
  }
}

# gp3 StorageClass 같은 클러스터 자원에 쓴다
provider "kubernetes" {
  host                   = module.eks.cluster_endpoint
  cluster_ca_certificate = base64decode(module.eks.cluster_certificate_authority_data)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args = concat(
      ["eks", "get-token", "--cluster-name", module.eks.cluster_name, "--region", var.region],
      var.aws_profile != "" ? ["--profile", var.aws_profile] : []
    )
  }
}

data "aws_caller_identity" "current" {}

locals {
  name       = "${var.project}-${var.customer}"
  account_id = data.aws_caller_identity.current.account_id
}
