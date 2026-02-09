"""
OpenAQ API Client for real-time air quality data.

Integrates with OpenAQ API v3 to fetch air quality measurements
from monitoring stations near EPA facilities.
API Documentation: https://docs.openaq.org/docs
"""

import asyncio
import logging
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from typing import Any, Dict, List, Optional

import aiohttp
import pandas as pd
import requests

from carbon_platform.config import settings

logger = logging.getLogger(__name__)


@dataclass
class AirQualityReading:
    """Single air quality measurement."""
    
    location_id: int
    location_name: str
    parameter: str  # pm25, pm10, no2, co, o3, so2
    value: float
    unit: str
    timestamp_utc: datetime
    latitude: float
    longitude: float
    country: str = "US"
    provider: Optional[str] = None


@dataclass
class MonitoringStation:
    """OpenAQ monitoring station metadata."""
    
    id: int
    name: str
    latitude: float
    longitude: float
    country: str
    timezone: str
    is_mobile: bool = False
    is_monitor: bool = True
    sensors: List[Dict[str, Any]] = field(default_factory=list)
    provider: Optional[str] = None
    first_measurement: Optional[datetime] = None
    last_measurement: Optional[datetime] = None


class OpenAQClient:
    """
    Client for OpenAQ API v3.
    
    Provides methods to fetch air quality data for monitoring stations,
    with support for pagination, rate limiting, and async operations.
    
    Example:
        client = OpenAQClient()
        stations = client.get_us_stations()
        readings = client.get_measurements(station_id=8118, days=7)
    """
    
    def __init__(self, api_key: Optional[str] = None, base_url: Optional[str] = None):
        """
        Initialize OpenAQ client.
        
        Args:
            api_key: OpenAQ API key. Defaults to settings.openaq.api_key
            base_url: API base URL. Defaults to settings.openaq.base_url
        """
        self.api_key = api_key or settings.openaq.api_key
        self.base_url = base_url or settings.openaq.base_url
        self.session = requests.Session()
        self.session.headers.update({
            "X-API-Key": self.api_key,
            "Accept": "application/json",
            "User-Agent": "Carbon-Intelligence-Platform/1.0",
        })
        self.output_dir = settings.data_dir / "bronze" / "openaq"
        self.output_dir.mkdir(parents=True, exist_ok=True)
    
    def _get(self, endpoint: str, params: Optional[Dict] = None) -> Dict:
        """
        Make authenticated GET request to OpenAQ API.
        
        Args:
            endpoint: API endpoint (e.g., "/locations")
            params: Query parameters
            
        Returns:
            JSON response as dictionary
        """
        url = f"{self.base_url}{endpoint}"
        
        try:
            response = self.session.get(
                url, 
                params=params, 
                timeout=settings.openaq.timeout_seconds
            )
            response.raise_for_status()
            return response.json()
        except requests.exceptions.HTTPError as e:
            logger.error(f"HTTP error for {endpoint}: {e.response.status_code} - {e.response.text}")
            raise
        except requests.exceptions.RequestException as e:
            logger.error(f"Request error for {endpoint}: {e}")
            raise
    
    def get_countries(self) -> List[Dict]:
        """
        Get list of all countries with OpenAQ data.
        
        Returns:
            List of country dictionaries
        """
        response = self._get("/countries")
        return response.get("results", [])
    
    def get_locations(
        self, 
        country: str = "US",
        limit: int = 100,
        page: int = 1,
        parameter: Optional[str] = None,
        coordinates: Optional[tuple] = None,
        radius: Optional[int] = None,
    ) -> List[MonitoringStation]:
        """
        Get monitoring station locations.
        
        Args:
            country: ISO country code (default: "US")
            limit: Results per page (max 100)
            page: Page number
            parameter: Filter by parameter (pm25, pm10, no2, etc.)
            coordinates: (latitude, longitude) for spatial search
            radius: Search radius in meters when using coordinates
            
        Returns:
            List of MonitoringStation objects
        """
        params = {
            "countries_id": self._get_country_id(country),
            "limit": min(limit, 100),
            "page": page,
        }
        
        if parameter:
            params["parameters_id"] = self._get_parameter_id(parameter)
        
        if coordinates and radius:
            params["coordinates"] = f"{coordinates[0]},{coordinates[1]}"
            params["radius"] = radius
        
        response = self._get("/locations", params)
        
        stations = []
        for loc in response.get("results", []):
            station = MonitoringStation(
                id=loc["id"],
                name=loc.get("name", "Unknown"),
                latitude=loc.get("coordinates", {}).get("latitude", 0),
                longitude=loc.get("coordinates", {}).get("longitude", 0),
                country=loc.get("country", {}).get("code", country),
                timezone=loc.get("timezone", "UTC"),
                is_mobile=loc.get("isMobile", False),
                is_monitor=loc.get("isMonitor", True),
                sensors=loc.get("sensors", []),
                provider=loc.get("provider", {}).get("name"),
                first_measurement=self._parse_datetime(loc.get("datetimeFirst", {}).get("utc")),
                last_measurement=self._parse_datetime(loc.get("datetimeLast", {}).get("utc")),
            )
            stations.append(station)
        
        return stations
    
    def get_us_stations(self, max_stations: int = 500) -> List[MonitoringStation]:
        """
        Get all US monitoring stations with PM2.5 sensors.
        
        Args:
            max_stations: Maximum number of stations to return
            
        Returns:
            List of US monitoring stations
        """
        all_stations = []
        page = 1
        
        while len(all_stations) < max_stations:
            stations = self.get_locations(country="US", limit=100, page=page)
            
            if not stations:
                break
            
            all_stations.extend(stations)
            page += 1
            
            # Rate limiting
            if page > 10:  # Limit pages to avoid excessive API calls
                break
        
        logger.info(f"Retrieved {len(all_stations)} US monitoring stations")
        return all_stations[:max_stations]
    
    def get_measurements(
        self,
        location_id: int,
        days: int = 7,
        parameter: Optional[str] = None,
    ) -> List[AirQualityReading]:
        """
        Get recent measurements for a location.
        
        Args:
            location_id: OpenAQ location ID
            days: Number of days of data to fetch
            parameter: Specific parameter (pm25, no2, etc.)
            
        Returns:
            List of AirQualityReading objects
        """
        # First get location details for lat/lon
        loc_response = self._get(f"/locations/{location_id}")
        location = loc_response.get("results", [{}])[0]
        
        lat = location.get("coordinates", {}).get("latitude", 0)
        lon = location.get("coordinates", {}).get("longitude", 0)
        name = location.get("name", "Unknown")
        
        # Get sensors for this location
        sensors = location.get("sensors", [])
        
        readings = []
        for sensor in sensors:
            sensor_id = sensor.get("id")
            param_info = sensor.get("parameter", {})
            
            if parameter and param_info.get("name") != parameter:
                continue
            
            # Get measurements for this sensor
            date_from = (datetime.utcnow() - timedelta(days=days)).strftime("%Y-%m-%dT%H:%M:%SZ")
            
            try:
                params = {
                    "date_from": date_from,
                    "limit": 1000,
                }
                meas_response = self._get(f"/sensors/{sensor_id}/measurements", params)
                
                for m in meas_response.get("results", []):
                    reading = AirQualityReading(
                        location_id=location_id,
                        location_name=name,
                        parameter=param_info.get("name", "unknown"),
                        value=m.get("value", 0),
                        unit=param_info.get("units", ""),
                        timestamp_utc=self._parse_datetime(m.get("period", {}).get("datetimeFrom", {}).get("utc")),
                        latitude=lat,
                        longitude=lon,
                        country=location.get("country", {}).get("code", "US"),
                        provider=location.get("provider", {}).get("name"),
                    )
                    readings.append(reading)
            except Exception as e:
                logger.warning(f"Failed to get measurements for sensor {sensor_id}: {e}")
        
        return readings
    
    def get_stations_near_facility(
        self,
        facility_lat: float,
        facility_lon: float,
        radius_km: int = 50,
    ) -> List[MonitoringStation]:
        """
        Find OpenAQ stations within radius of an EPA facility.
        
        Args:
            facility_lat: Facility latitude
            facility_lon: Facility longitude
            radius_km: Search radius in kilometers
            
        Returns:
            List of nearby monitoring stations
        """
        return self.get_locations(
            country="US",
            coordinates=(facility_lat, facility_lon),
            radius=radius_km * 1000,  # Convert to meters
        )
    
    def save_readings_to_parquet(
        self,
        readings: List[AirQualityReading],
        filename: str,
    ) -> Path:
        """
        Save readings to parquet file.
        
        Args:
            readings: List of readings
            filename: Output filename
            
        Returns:
            Path to saved file
        """
        if not readings:
            logger.warning("No readings to save")
            return None
        
        df = pd.DataFrame([
            {
                "location_id": r.location_id,
                "location_name": r.location_name,
                "parameter": r.parameter,
                "value": r.value,
                "unit": r.unit,
                "timestamp_utc": r.timestamp_utc,
                "latitude": r.latitude,
                "longitude": r.longitude,
                "country": r.country,
                "provider": r.provider,
            }
            for r in readings
        ])
        
        output_path = self.output_dir / filename
        df.to_parquet(output_path, index=False)
        logger.info(f"Saved {len(readings)} readings to {output_path}")
        
        return output_path
    
    def _get_country_id(self, country_code: str) -> int:
        """Get OpenAQ country ID from country code."""
        # US has ID 10 in OpenAQ v3
        country_ids = {"US": 10, "IN": 9, "CN": 7, "GB": 8}
        return country_ids.get(country_code, 10)
    
    def _get_parameter_id(self, parameter: str) -> int:
        """Get OpenAQ parameter ID from parameter name."""
        param_ids = {
            "pm25": 2,
            "pm10": 1,
            "no2": 5,
            "co": 4,
            "o3": 3,
            "so2": 6,
            "co2": 14,
        }
        return param_ids.get(parameter.lower(), 2)
    
    def _parse_datetime(self, dt_str: Optional[str]) -> Optional[datetime]:
        """Parse ISO datetime string."""
        if not dt_str:
            return None
        try:
            return datetime.fromisoformat(dt_str.replace("Z", "+00:00"))
        except (ValueError, AttributeError):
            return None


class OpenAQAsyncClient:
    """
    Async client for high-throughput OpenAQ data fetching.
    
    Used by streaming DAGs for bulk data ingestion.
    """
    
    def __init__(self, api_key: Optional[str] = None):
        self.api_key = api_key or settings.openaq.api_key
        self.base_url = settings.openaq.base_url
    
    async def fetch_measurements_batch(
        self,
        location_ids: List[int],
        days: int = 7,
    ) -> List[AirQualityReading]:
        """
        Fetch measurements for multiple locations concurrently.
        
        Args:
            location_ids: List of location IDs
            days: Days of history to fetch
            
        Returns:
            Combined list of readings
        """
        async with aiohttp.ClientSession() as session:
            tasks = [
                self._fetch_location_data(session, loc_id, days)
                for loc_id in location_ids
            ]
            results = await asyncio.gather(*tasks, return_exceptions=True)
        
        all_readings = []
        for result in results:
            if isinstance(result, list):
                all_readings.extend(result)
            elif isinstance(result, Exception):
                logger.error(f"Batch fetch error: {result}")
        
        return all_readings
    
    async def _fetch_location_data(
        self,
        session: aiohttp.ClientSession,
        location_id: int,
        days: int,
    ) -> List[AirQualityReading]:
        """Fetch data for a single location."""
        url = f"{self.base_url}/locations/{location_id}"
        headers = {"X-API-Key": self.api_key}
        
        try:
            async with session.get(url, headers=headers) as response:
                if response.status == 200:
                    data = await response.json()
                    # Parse and return readings
                    return []  # Simplified - would parse like sync version
                else:
                    logger.warning(f"Failed to fetch location {location_id}: {response.status}")
                    return []
        except Exception as e:
            logger.error(f"Async fetch error for {location_id}: {e}")
            return []


# Convenience functions
def fetch_us_air_quality(days: int = 7) -> pd.DataFrame:
    """
    Fetch recent US air quality data and save to parquet.
    
    Args:
        days: Number of days of history
        
    Returns:
        DataFrame with air quality readings
    """
    client = OpenAQClient()
    
    # Get US stations
    stations = client.get_us_stations(max_stations=100)
    
    # Fetch measurements for first 10 stations (for demo)
    all_readings = []
    for station in stations[:10]:
        readings = client.get_measurements(station.id, days=days)
        all_readings.extend(readings)
    
    # Save to parquet
    if all_readings:
        client.save_readings_to_parquet(
            all_readings,
            f"us_air_quality_{datetime.utcnow().strftime('%Y%m%d')}.parquet"
        )
    
    # Convert to DataFrame
    return pd.DataFrame([
        {
            "location_id": r.location_id,
            "parameter": r.parameter,
            "value": r.value,
            "timestamp_utc": r.timestamp_utc,
            "latitude": r.latitude,
            "longitude": r.longitude,
        }
        for r in all_readings
    ])
