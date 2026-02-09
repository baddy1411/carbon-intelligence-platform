"""
Carbon Intelligence Platform
============================

Real-Time Carbon Intelligence Platform for Global Supply Chain Decarbonization.

This package provides tools for:
- Ingesting EPA GHGRP emissions data
- Streaming OpenAQ air quality data
- Processing World Bank carbon pricing data
- Transforming and analyzing carbon emissions with dbt
"""

__version__ = "0.1.0"
__author__ = "Badri"

from carbon_platform.config import settings

__all__ = ["settings", "__version__"]
