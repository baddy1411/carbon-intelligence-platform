# Terraform configuration for Carbon Intelligence Platform on GCP

terraform {
  required_version = ">= 1.5.0"
  
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "~> 5.0"
    }
    google-beta = {
      source  = "hashicorp/google-beta"
      version = "~> 5.0"
    }
  }
  
  backend "gcs" {
    bucket = "carbon-platform-terraform-state"
    prefix = "terraform/state"
  }
}

# Variables
variable "project_id" {
  description = "GCP Project ID"
  type        = string
}

variable "region" {
  description = "GCP Region"
  type        = string
  default     = "us-central1"
}

variable "environment" {
  description = "Environment (dev, staging, prod)"
  type        = string
  default     = "dev"
}

variable "enable_composer" {
  description = "Enable Cloud Composer for Airflow"
  type        = bool
  default     = false
}

# Provider configuration
provider "google" {
  project = var.project_id
  region  = var.region
}

provider "google-beta" {
  project = var.project_id
  region  = var.region
}

# Locals
locals {
  dataset_labels = {
    environment = var.environment
    project     = "carbon-platform"
    managed_by  = "terraform"
  }
}

# Enable required APIs
resource "google_project_service" "required_apis" {
  for_each = toset([
    "bigquery.googleapis.com",
    "storage.googleapis.com",
    "composer.googleapis.com",
    "cloudscheduler.googleapis.com",
    "cloudfunctions.googleapis.com",
    "pubsub.googleapis.com",
    "monitoring.googleapis.com",
    "logging.googleapis.com"
  ])
  
  service            = each.value
  disable_on_destroy = false
}

# ============================================
# BigQuery Datasets
# ============================================

# Bronze layer - raw data
resource "google_bigquery_dataset" "bronze" {
  dataset_id    = "carbon_bronze"
  project       = var.project_id
  location      = "US"
  friendly_name = "Carbon Bronze Layer"
  description   = "Raw ingested data from EPA, OpenAQ, and World Bank"
  
  labels = local.dataset_labels
  
  access {
    role          = "OWNER"
    user_by_email = "carbon-platform-sa@${var.project_id}.iam.gserviceaccount.com"
  }
  
  depends_on = [google_project_service.required_apis]
}

# Silver layer - standardized data
resource "google_bigquery_dataset" "silver" {
  dataset_id    = "carbon_silver"
  project       = var.project_id
  location      = "US"
  friendly_name = "Carbon Silver Layer"
  description   = "Standardized and cleansed data via dbt staging models"
  
  labels = local.dataset_labels
  
  depends_on = [google_project_service.required_apis]
}

# Gold layer - analytics ready
resource "google_bigquery_dataset" "gold" {
  dataset_id    = "carbon_gold"
  project       = var.project_id
  location      = "US"
  friendly_name = "Carbon Gold Layer"
  description   = "Analytics-ready fact and dimension tables"
  
  labels = local.dataset_labels
  
  depends_on = [google_project_service.required_apis]
}

# ============================================
# Cloud Storage Buckets
# ============================================

# Raw data landing zone
resource "google_storage_bucket" "raw_data" {
  name          = "${var.project_id}-carbon-raw"
  location      = "US"
  force_destroy = var.environment != "prod"
  
  uniform_bucket_level_access = true
  
  lifecycle_rule {
    condition {
      age = 90
    }
    action {
      type          = "SetStorageClass"
      storage_class = "NEARLINE"
    }
  }
  
  lifecycle_rule {
    condition {
      age = 365
    }
    action {
      type          = "SetStorageClass"
      storage_class = "COLDLINE"
    }
  }
  
  versioning {
    enabled = true
  }
  
  labels = local.dataset_labels
}

# dbt artifacts and documentation
resource "google_storage_bucket" "dbt_artifacts" {
  name          = "${var.project_id}-dbt-artifacts"
  location      = "US"
  force_destroy = true
  
  uniform_bucket_level_access = true
  
  labels = local.dataset_labels
}

# ============================================
# Service Account
# ============================================

resource "google_service_account" "carbon_platform" {
  account_id   = "carbon-platform-sa"
  display_name = "Carbon Platform Service Account"
  description  = "Service account for Carbon Intelligence Platform operations"
}

# BigQuery Data Editor role
resource "google_project_iam_member" "bq_data_editor" {
  project = var.project_id
  role    = "roles/bigquery.dataEditor"
  member  = "serviceAccount:${google_service_account.carbon_platform.email}"
}

# BigQuery Job User role
resource "google_project_iam_member" "bq_job_user" {
  project = var.project_id
  role    = "roles/bigquery.jobUser"
  member  = "serviceAccount:${google_service_account.carbon_platform.email}"
}

# Storage Object Admin role
resource "google_project_iam_member" "storage_admin" {
  project = var.project_id
  role    = "roles/storage.objectAdmin"
  member  = "serviceAccount:${google_service_account.carbon_platform.email}"
}

# ============================================
# Pub/Sub for real-time pipeline
# ============================================

resource "google_pubsub_topic" "openaq_readings" {
  name   = "openaq-readings"
  
  labels = local.dataset_labels
  
  message_retention_duration = "86400s"  # 24 hours
  
  depends_on = [google_project_service.required_apis]
}

resource "google_pubsub_subscription" "openaq_bq_subscription" {
  name  = "openaq-readings-bq-sub"
  topic = google_pubsub_topic.openaq_readings.name
  
  ack_deadline_seconds = 60
  
  expiration_policy {
    ttl = ""  # Never expires
  }
  
  bigquery_config {
    table            = "${var.project_id}.carbon_bronze.openaq_streaming"
    use_topic_schema = false
    write_metadata   = true
  }
}

# ============================================
# Cloud Composer (Airflow) - Optional
# ============================================

resource "google_composer_environment" "carbon_airflow" {
  count  = var.enable_composer ? 1 : 0
  name   = "carbon-airflow-${var.environment}"
  region = var.region
  
  config {
    software_config {
      image_version = "composer-2.5.0-airflow-2.5.3"
      
      pypi_packages = {
        "dbt-bigquery"          = ">=1.6.0"
        "great-expectations"    = ">=0.18.0"
        "apache-airflow-providers-google" = ">=10.0.0"
      }
      
      env_variables = {
        GCP_PROJECT_ID  = var.project_id
        ENVIRONMENT     = var.environment
      }
    }
    
    workloads_config {
      scheduler {
        cpu        = 1
        memory_gb  = 2
        storage_gb = 2
        count      = 1
      }
      web_server {
        cpu        = 1
        memory_gb  = 2
        storage_gb = 2
      }
      worker {
        cpu        = 2
        memory_gb  = 4
        storage_gb = 4
        min_count  = 1
        max_count  = 3
      }
    }
    
    node_config {
      service_account = google_service_account.carbon_platform.email
    }
  }
  
  labels = local.dataset_labels
  
  depends_on = [google_project_service.required_apis]
}

# ============================================
# Monitoring & Alerting
# ============================================

resource "google_monitoring_notification_channel" "email" {
  display_name = "Carbon Platform Alerts"
  type         = "email"
  
  labels = {
    email_address = "carbon-alerts@${var.project_id}.iam.gserviceaccount.com"
  }
}

resource "google_monitoring_alert_policy" "bq_error_rate" {
  display_name = "BigQuery High Error Rate"
  combiner     = "OR"
  
  conditions {
    display_name = "BigQuery Job Failure Rate"
    
    condition_threshold {
      filter          = "resource.type=\"bigquery_project\" AND metric.type=\"bigquery.googleapis.com/job/num_failed_jobs\""
      duration        = "300s"
      comparison      = "COMPARISON_GT"
      threshold_value = 10
      
      trigger {
        count = 1
      }
      
      aggregations {
        alignment_period   = "60s"
        per_series_aligner = "ALIGN_RATE"
      }
    }
  }
  
  notification_channels = [google_monitoring_notification_channel.email.name]
  
  alert_strategy {
    auto_close = "1800s"
  }
}

# ============================================
# Outputs
# ============================================

output "bronze_dataset_id" {
  value = google_bigquery_dataset.bronze.dataset_id
}

output "silver_dataset_id" {
  value = google_bigquery_dataset.silver.dataset_id
}

output "gold_dataset_id" {
  value = google_bigquery_dataset.gold.dataset_id
}

output "raw_data_bucket" {
  value = google_storage_bucket.raw_data.name
}

output "service_account_email" {
  value = google_service_account.carbon_platform.email
}

output "composer_airflow_uri" {
  value = var.enable_composer ? google_composer_environment.carbon_airflow[0].config[0].airflow_uri : "Composer not enabled"
}
