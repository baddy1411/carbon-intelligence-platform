"""
Configuration Management for Carbon Intelligence Platform.

Uses pydantic-settings for type-safe configuration with environment variable support.
"""

from functools import lru_cache
from pathlib import Path
from typing import List, Optional

from pydantic import Field, field_validator
from pydantic_settings import BaseSettings, SettingsConfigDict


class GCPSettings(BaseSettings):
    """Google Cloud Platform configuration."""
    
    model_config = SettingsConfigDict(env_prefix="GCP_")
    
    project_id: str = Field(default="carbon-intelligence-platform", description="GCP Project ID")
    region: str = Field(default="us-central1", description="GCP Region")
    credentials_path: Optional[Path] = Field(default=None, description="Path to service account JSON")


class BigQuerySettings(BaseSettings):
    """BigQuery configuration."""
    
    model_config = SettingsConfigDict(env_prefix="BQ_")
    
    dataset_bronze: str = Field(default="carbon_bronze", description="Bronze layer dataset")
    dataset_silver: str = Field(default="carbon_silver", description="Silver layer dataset")
    dataset_gold: str = Field(default="carbon_gold", description="Gold layer dataset")
    location: str = Field(default="US", description="BigQuery dataset location")


class GCSSettings(BaseSettings):
    """Cloud Storage configuration."""
    
    model_config = SettingsConfigDict(env_prefix="GCS_")
    
    bucket_raw: str = Field(default="carbon-platform-raw", description="Raw data bucket")
    bucket_processed: str = Field(default="carbon-platform-processed", description="Processed data bucket")


class OpenAQSettings(BaseSettings):
    """OpenAQ API configuration."""
    
    model_config = SettingsConfigDict(env_prefix="OPENAQ_")
    
    api_key: str = Field(..., description="OpenAQ API key")
    base_url: str = Field(default="https://api.openaq.org/v3", description="OpenAQ API base URL")
    rate_limit_per_minute: int = Field(default=60, description="API rate limit")
    timeout_seconds: int = Field(default=30, description="Request timeout")


class EPASettings(BaseSettings):
    """EPA GHGRP configuration."""
    
    model_config = SettingsConfigDict(env_prefix="EPA_")
    
    ghgrp_base_url: str = Field(
        default="https://www.epa.gov/ghgreporting",
        description="EPA GHGRP base URL"
    )
    data_years: List[int] = Field(
        default=[2020, 2021, 2022, 2023],
        description="Years to ingest"
    )
    
    @field_validator("data_years", mode="before")
    @classmethod
    def parse_years(cls, v):
        if isinstance(v, str):
            return [int(year.strip()) for year in v.split(",")]
        return v


class FeatureFlags(BaseSettings):
    """Feature flags for optional functionality."""
    
    model_config = SettingsConfigDict(env_prefix="ENABLE_")
    
    real_time_openaq: bool = Field(default=True, description="Enable real-time OpenAQ streaming")
    anomaly_detection: bool = Field(default=True, description="Enable anomaly detection")
    alerts: bool = Field(default=False, description="Enable PagerDuty/email alerts")


class Settings(BaseSettings):
    """
    Main settings class aggregating all configuration.
    
    Usage:
        from carbon_platform.config import settings
        print(settings.gcp.project_id)
        print(settings.openaq.api_key)
    """
    
    model_config = SettingsConfigDict(
        env_file=".env",
        env_file_encoding="utf-8",
        extra="ignore",
    )
    
    # Nested settings
    gcp: GCPSettings = Field(default_factory=GCPSettings)
    bigquery: BigQuerySettings = Field(default_factory=BigQuerySettings)
    gcs: GCSSettings = Field(default_factory=GCSSettings)
    openaq: OpenAQSettings = Field(default_factory=OpenAQSettings)
    epa: EPASettings = Field(default_factory=EPASettings)
    features: FeatureFlags = Field(default_factory=FeatureFlags)
    
    # General settings
    log_level: str = Field(default="INFO", description="Logging level")
    log_format: str = Field(default="json", description="Log format (json or text)")
    
    @property
    def project_root(self) -> Path:
        """Get the project root directory."""
        return Path(__file__).parent.parent
    
    @property
    def data_dir(self) -> Path:
        """Get the data directory."""
        return self.project_root / "data"
    
    def ensure_directories(self) -> None:
        """Create required directories if they don't exist."""
        dirs = [
            self.data_dir / "bronze" / "epa",
            self.data_dir / "bronze" / "openaq",
            self.data_dir / "bronze" / "world_bank",
            self.data_dir / "silver",
            self.data_dir / "gold",
            self.data_dir / "quality_reports",
        ]
        for d in dirs:
            d.mkdir(parents=True, exist_ok=True)


@lru_cache()
def get_settings() -> Settings:
    """
    Get cached settings instance.
    
    Returns:
        Settings: Configured settings object
    """
    return Settings()


# Global settings instance
settings = get_settings()
