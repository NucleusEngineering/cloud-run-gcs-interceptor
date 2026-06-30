# ==============================================================================
# Terraform Configuration: Cloud CDN + Cloud Run Image Interceptor & Cache
# ==============================================================================

terraform {
  required_version = ">= 1.3.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = ">= 5.0.0"
    }
  }
}

# ------------------------------------------------------------------------------
# Variables
# ------------------------------------------------------------------------------
variable "project_id" {
  type        = string
  description = "The GCP Project ID where resources will be deployed."
}

variable "region" {
  type        = string
  default     = "europe-west10"
  description = "The region where Cloud Run and GCS buckets will be located."
}

variable "prefix" {
  type        = string
  default     = "img-intercept"
  description = "Prefix to add to resource names to avoid collisions."
}

variable "original_bucket_name" {
  type        = string
  default     = "gcs-cloudrun-proxy-test"
  description = "The name of the existing GCS bucket containing the original images."
}

variable "image_uri" {
  type        = string
  description = "The URI of the Docker image built by Cloud Build."
}

# ------------------------------------------------------------------------------
# Provider Configuration
# ------------------------------------------------------------------------------
provider "google" {
  project = var.project_id
  region  = var.region
}

# ==============================================================================
# 1. Google Cloud Storage (GCS) Buckets
# ==============================================================================

# Using existing GCS Bucket specified by var.original_bucket_name
resource "google_storage_bucket" "original_images" {
  name          = "${var.original_bucket_name}-${var.project_id}"
  location      = var.region
  force_destroy = false

  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"

  versioning {
    enabled = true
  }
}



# ==============================================================================
# 2. Identity and Access Management (IAM)
# ==============================================================================

# Dedicated Service Account for the Cloud Run proxy service
resource "google_service_account" "cloud_run_sa" {
  account_id   = "${var.prefix}-run-sa"
  display_name = "Cloud Run Image Interceptor Service Account"
}

# Grant Read-Write (Admin) access to the Original Bucket (to allow reading originals and writing resized copies)
resource "google_storage_bucket_iam_member" "original_admin" {
  bucket = google_storage_bucket.original_images.name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.cloud_run_sa.email}"
}

# ==============================================================================
# 3. Cloud Run Service (V2 API)
# ==============================================================================

resource "google_cloud_run_v2_service" "image_proxy" {
  name     = "${var.prefix}-proxy"
  location = var.region
  ingress  = "INGRESS_TRAFFIC_INTERNAL_LOAD_BALANCER" # Restrict direct public internet access, force traffic through LB/CDN

  template {
    service_account = google_service_account.cloud_run_sa.email

    containers {
      # Deploys the actual Go image built and pushed by the deploy script
      image = var.image_uri

      resources {
        limits = {
          cpu    = "1"     # 1 vCPU is more than enough for Go concurrency
          memory = "512Mi" # 512MB RAM provides plenty of buffer for image buffering
        }
      }

      env {
        name  = "ORIGINAL_BUCKET"
        value = google_storage_bucket.original_images.name
      }



      env {
        name  = "CACHE_CONTROL"
        value = "public, max-age=31536000, must-revalidate" # 1 year cache header
      }
    }

    scaling {
      min_instance_count = 0 # Scale to zero when idle to save cost. Traffic will keep it warm naturally.
      max_instance_count = 10 # Cap instances at 10 to prevent runaway scaling / DDOS billing spikes
    }
  }

  traffic {
    type    = "TRAFFIC_TARGET_ALLOCATION_TYPE_LATEST"
    percent = 100
  }
}

# Allow public unauthenticated access to the Cloud Run service, BUT
# since we set ingress to INTERNAL_AND_CLOUD_LOAD_BALANCING, clients can only reach it via the Load Balancer.
resource "google_cloud_run_v2_service_iam_member" "public_access" {
  name     = google_cloud_run_v2_service.image_proxy.name
  location = google_cloud_run_v2_service.image_proxy.location
  role     = "roles/run.invoker"
  member   = "allUsers"
}

# ==============================================================================
# 4. Networking & Load Balancing (Global HTTP/S Load Balancer + Cloud CDN)
# ==============================================================================

# Serverless Network Endpoint Group (NEG) in the Cloud Run region
resource "google_compute_region_network_endpoint_group" "serverless_neg" {
  name                  = "${var.prefix}-neg"
  network_endpoint_type = "SERVERLESS"
  region                = var.region

  cloud_run {
    service = google_cloud_run_v2_service.image_proxy.name
  }
}

# Global Backend Service with Cloud CDN enabled
resource "google_compute_backend_service" "cdn_backend" {
  name                  = "${var.prefix}-backend"
  port_name             = "http"
  protocol              = "HTTP"
  timeout_sec           = 30
  load_balancing_scheme = "EXTERNAL_MANAGED"

  # Crucial: Enable Cloud CDN
  enable_cdn = true

  backend {
    group = google_compute_region_network_endpoint_group.serverless_neg.id
  }

  # Optimize Cloud CDN settings for static image delivery
  cdn_policy {
    cache_mode                   = "CACHE_ALL_STATIC" # Cache static responses including status 200s
    default_ttl                  = 86400              # Default 1 day if no header is present
    max_ttl                      = 31536000           # Max 1 year cache
    client_ttl                   = 3600               # Inform browser to revalidate cache after 1 hour
    serve_while_stale            = 86400              # Serve stale content for up to 1 day while refetching in background
    negative_caching             = true               # Cache negative responses (like 404s) to avoid hammer attacks
    
    cache_key_policy {
      include_host           = true
      include_protocol       = true
      include_query_string   = true
    }

    negative_caching_policy {
      code = 404
      ttl  = 60 # Cache 404s for 1 minute (prevents hitting backend repeatedly for missing files)
    }
  }

  # Security: Add Cloud Armor or Custom headers here if needed
}

# URL Map: Defines routing rules (sends all traffic to the CDN backend)
resource "google_compute_url_map" "url_map" {
  name            = "${var.prefix}-url-map"
  default_service = google_compute_backend_service.cdn_backend.id
}

# Target HTTP Proxy (Translates HTTP requests to the URL Map)
resource "google_compute_target_http_proxy" "http_proxy" {
  name    = "${var.prefix}-http-proxy"
  url_map = google_compute_url_map.url_map.id
}

# Global IP Address for the Load Balancer
resource "google_compute_global_address" "lb_ip" {
  name = "${var.prefix}-ip"
}

# Global Forwarding Rule: The entry point for the public internet
resource "google_compute_global_forwarding_rule" "forwarding_rule" {
  name                  = "${var.prefix}-forwarding-rule"
  ip_address            = google_compute_global_address.lb_ip.address
  ip_protocol           = "TCP"
  port_range            = "80" # In production, set to "443" and use an HTTPS proxy with SSL
  target                = google_compute_target_http_proxy.http_proxy.id
  load_balancing_scheme = "EXTERNAL_MANAGED"
}

# ==============================================================================
# Outputs
# ==============================================================================
output "load_balancer_ip" {
  value       = google_compute_global_address.lb_ip.address
  description = "The public IP address of the Load Balancer. Point your DNS records here."
}

output "cloud_run_url" {
  value       = google_cloud_run_v2_service.image_proxy.uri
  description = "The direct URL of the Cloud Run service (mostly for internal reference)."
}

output "original_images_bucket" {
  value       = google_storage_bucket.original_images.name
  description = "Upload your original source images to this GCS bucket."
}


