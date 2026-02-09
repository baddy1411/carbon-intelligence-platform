"""
World Bank Carbon Pricing Dashboard Data Parser.

Downloads and processes carbon pricing data from the World Bank's
Carbon Pricing Dashboard for analysis of carbon price impact.
"""

import logging
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Dict, List, Optional

import pandas as pd
import requests

from carbon_platform.config import settings

logger = logging.getLogger(__name__)


@dataclass
class CarbonPricingPolicy:
    """Carbon pricing policy record."""
    
    jurisdiction: str
    country: str
    policy_type: str  # ETS, Carbon Tax, Hybrid
    coverage_percent: float
    price_usd_per_ton: float
    effective_date: datetime
    status: str  # Implemented, Scheduled, Under Consideration
    sectors_covered: List[str]
    last_updated: Optional[datetime] = None


class WorldBankParser:
    """
    Parser for World Bank Carbon Pricing Dashboard data.
    
    The World Bank Carbon Pricing Dashboard provides comprehensive
    data on carbon pricing initiatives worldwide.
    
    Example:
        parser = WorldBankParser()
        df = parser.download_and_parse()
    """
    
    # Known carbon pricing jurisdictions with their policies
    # This is a curated dataset based on World Bank data
    CARBON_PRICING_DATA = [
        # US Regional Systems
        {
            "jurisdiction": "California",
            "country": "United States",
            "policy_type": "ETS",
            "coverage_percent": 85.0,
            "price_usd_per_ton": 29.15,
            "effective_date": "2012-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Transport Fuels"],
        },
        {
            "jurisdiction": "RGGI (Regional Greenhouse Gas Initiative)",
            "country": "United States",
            "policy_type": "ETS",
            "coverage_percent": 20.0,
            "price_usd_per_ton": 13.90,
            "effective_date": "2009-01-01",
            "status": "Implemented",
            "sectors": ["Electricity"],
        },
        {
            "jurisdiction": "Washington",
            "country": "United States",
            "policy_type": "ETS",
            "coverage_percent": 75.0,
            "price_usd_per_ton": 48.50,
            "effective_date": "2023-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Transport"],
        },
        # European Union
        {
            "jurisdiction": "European Union",
            "country": "European Union",
            "policy_type": "ETS",
            "coverage_percent": 40.0,
            "price_usd_per_ton": 85.00,
            "effective_date": "2005-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Aviation"],
        },
        # Canada
        {
            "jurisdiction": "Canada Federal",
            "country": "Canada",
            "policy_type": "Hybrid",
            "coverage_percent": 80.0,
            "price_usd_per_ton": 50.00,
            "effective_date": "2019-01-01",
            "status": "Implemented",
            "sectors": ["All"],
        },
        {
            "jurisdiction": "British Columbia",
            "country": "Canada",
            "policy_type": "Carbon Tax",
            "coverage_percent": 70.0,
            "price_usd_per_ton": 50.00,
            "effective_date": "2008-07-01",
            "status": "Implemented",
            "sectors": ["All"],
        },
        {
            "jurisdiction": "Quebec",
            "country": "Canada",
            "policy_type": "ETS",
            "coverage_percent": 85.0,
            "price_usd_per_ton": 29.15,
            "effective_date": "2013-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Transport Fuels"],
        },
        # Asia Pacific
        {
            "jurisdiction": "China National",
            "country": "China",
            "policy_type": "ETS",
            "coverage_percent": 30.0,
            "price_usd_per_ton": 8.50,
            "effective_date": "2021-07-01",
            "status": "Implemented",
            "sectors": ["Electricity"],
        },
        {
            "jurisdiction": "South Korea",
            "country": "South Korea",
            "policy_type": "ETS",
            "coverage_percent": 70.0,
            "price_usd_per_ton": 15.00,
            "effective_date": "2015-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Aviation"],
        },
        {
            "jurisdiction": "Japan",
            "country": "Japan",
            "policy_type": "Carbon Tax",
            "coverage_percent": 70.0,
            "price_usd_per_ton": 2.65,
            "effective_date": "2012-10-01",
            "status": "Implemented",
            "sectors": ["All Fossil Fuels"],
        },
        # Other
        {
            "jurisdiction": "United Kingdom",
            "country": "United Kingdom",
            "policy_type": "ETS",
            "coverage_percent": 30.0,
            "price_usd_per_ton": 75.00,
            "effective_date": "2021-01-01",
            "status": "Implemented",
            "sectors": ["Electricity", "Industry", "Aviation"],
        },
        {
            "jurisdiction": "Mexico",
            "country": "Mexico",
            "policy_type": "Carbon Tax",
            "coverage_percent": 45.0,
            "price_usd_per_ton": 3.50,
            "effective_date": "2014-01-01",
            "status": "Implemented",
            "sectors": ["Fossil Fuels"],
        },
    ]
    
    def __init__(self, output_dir: Optional[Path] = None):
        """
        Initialize World Bank parser.
        
        Args:
            output_dir: Directory to save processed files
        """
        self.output_dir = output_dir or settings.data_dir / "bronze" / "world_bank"
        self.output_dir.mkdir(parents=True, exist_ok=True)
    
    def download_and_parse(self) -> pd.DataFrame:
        """
        Download and parse carbon pricing data.
        
        For initial implementation, uses curated dataset.
        TODO: Scrape live data from World Bank dashboard.
        
        Returns:
            DataFrame with carbon pricing policies
        """
        logger.info("Processing World Bank carbon pricing data")
        
        # Convert curated data to DataFrame
        records = []
        for policy in self.CARBON_PRICING_DATA:
            records.append({
                "jurisdiction": policy["jurisdiction"],
                "country": policy["country"],
                "policy_type": policy["policy_type"],
                "coverage_percent": policy["coverage_percent"],
                "price_usd_per_ton": policy["price_usd_per_ton"],
                "effective_date": pd.to_datetime(policy["effective_date"]),
                "status": policy["status"],
                "sectors_covered": ", ".join(policy["sectors"]),
                "last_updated": datetime.utcnow(),
            })
        
        df = pd.DataFrame(records)
        
        # Save to parquet
        output_path = self.output_dir / "carbon_pricing.parquet"
        df.to_parquet(output_path, index=False)
        logger.info(f"Saved {len(df)} carbon pricing policies to {output_path}")
        
        # Also save historical snapshots
        snapshot_path = self.output_dir / f"carbon_pricing_{datetime.utcnow().strftime('%Y%m%d')}.parquet"
        df.to_parquet(snapshot_path, index=False)
        
        return df
    
    def get_us_policies(self) -> pd.DataFrame:
        """
        Get carbon pricing policies applicable to US facilities.
        
        Returns:
            DataFrame with US-relevant policies
        """
        df = self.download_and_parse()
        return df[df["country"] == "United States"]
    
    def get_price_for_location(
        self,
        state: str,
        industry: Optional[str] = None,
    ) -> Optional[float]:
        """
        Get applicable carbon price for a facility location.
        
        Args:
            state: US state code or name
            industry: Industry sector
            
        Returns:
            Carbon price in USD/ton CO2e, or None if no pricing applies
        """
        us_policies = self.get_us_policies()
        
        # Map states to jurisdictions
        state_jurisdiction_map = {
            "CA": "California",
            "WA": "Washington",
            # RGGI states
            "CT": "RGGI", "DE": "RGGI", "ME": "RGGI", "MD": "RGGI",
            "MA": "RGGI", "NH": "RGGI", "NJ": "RGGI", "NY": "RGGI",
            "PA": "RGGI", "RI": "RGGI", "VT": "RGGI", "VA": "RGGI",
        }
        
        # Normalize state
        state_upper = state.upper()
        if len(state_upper) > 2:
            # Try to match full name
            state_mapping = {
                "CALIFORNIA": "CA", "WASHINGTON": "WA",
                "CONNECTICUT": "CT", "DELAWARE": "DE", "MAINE": "ME",
                "MARYLAND": "MD", "MASSACHUSETTS": "MA", "NEW HAMPSHIRE": "NH",
                "NEW JERSEY": "NJ", "NEW YORK": "NY", "PENNSYLVANIA": "PA",
                "RHODE ISLAND": "RI", "VERMONT": "VT", "VIRGINIA": "VA",
            }
            state_upper = state_mapping.get(state_upper, state_upper)
        
        jurisdiction = state_jurisdiction_map.get(state_upper)
        
        if not jurisdiction:
            return None  # No carbon pricing in this state
        
        # Find matching policy
        if jurisdiction == "RGGI":
            policy = us_policies[us_policies["jurisdiction"].str.contains("RGGI")]
        else:
            policy = us_policies[us_policies["jurisdiction"] == jurisdiction]
        
        if policy.empty:
            return None
        
        return policy.iloc[0]["price_usd_per_ton"]
    
    def calculate_carbon_cost(
        self,
        emissions_mt_co2e: float,
        state: str,
    ) -> Dict[str, float]:
        """
        Calculate carbon cost for a facility.
        
        Args:
            emissions_mt_co2e: Annual emissions in metric tons CO2e
            state: Facility state
            
        Returns:
            Dictionary with price per ton and total annual cost
        """
        price = self.get_price_for_location(state)
        
        if price is None:
            return {
                "price_usd_per_ton": 0,
                "annual_cost_usd": 0,
                "regulatory_status": "No carbon pricing",
            }
        
        return {
            "price_usd_per_ton": price,
            "annual_cost_usd": emissions_mt_co2e * price,
            "regulatory_status": "Subject to carbon pricing",
        }


# Convenience function
def get_carbon_pricing_data() -> pd.DataFrame:
    """
    Get current carbon pricing data.
    
    Returns:
        DataFrame with global carbon pricing policies
    """
    parser = WorldBankParser()
    return parser.download_and_parse()
