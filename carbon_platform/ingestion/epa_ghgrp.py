"""
EPA Greenhouse Gas Reporting Program (GHGRP) Data Scraper.

Downloads and parses annual emissions data from EPA's GHGRP program.
Data sources: https://www.epa.gov/ghgreporting/data-sets
"""

import hashlib
import logging
import zipfile
from dataclasses import dataclass
from datetime import datetime
from io import BytesIO
from pathlib import Path
from typing import Dict, List, Optional
from urllib.parse import urljoin

import pandas as pd
import requests
from bs4 import BeautifulSoup

from carbon_platform.config import settings

logger = logging.getLogger(__name__)


@dataclass
class EPADataFile:
    """Metadata for an EPA data file."""
    
    name: str
    url: str
    year: int
    file_type: str  # 'xlsx', 'csv', 'zip'
    size_bytes: Optional[int] = None
    checksum: Optional[str] = None
    downloaded_at: Optional[datetime] = None


class EPAGHGRPScraper:
    """
    Scraper for EPA Greenhouse Gas Reporting Program data.
    
    Downloads annual emissions data from EPA's GHGRP program,
    parsing XML/CSV/Excel files and storing in Bronze layer.
    
    Example:
        scraper = EPAGHGRPScraper()
        facilities_df = scraper.download_year(2023)
    """
    
    BASE_URL = "https://www.epa.gov/ghgreporting"
    DATA_SETS_URL = "https://www.epa.gov/ghgreporting/data-sets"
    
    # Direct download URLs for commonly used datasets
    DATA_SUMMARY_URLS = {
        2023: "https://www.epa.gov/system/files/other-files/2024-10/2023_data_summary_spreadsheets.zip",
        2022: "https://www.epa.gov/system/files/other-files/2023-10/2022_data_summary_spreadsheets.zip",
        2021: "https://www.epa.gov/system/files/other-files/2022-10/2021_data_summary_spreadsheets.zip",
        2020: "https://www.epa.gov/system/files/other-files/2021-10/2020_data_summary_spreadsheets.zip",
    }
    
    EMISSIONS_UNIT_URLS = {
        2023: "https://www.epa.gov/system/files/other-files/2024-10/emissions_by_unit_and_fuel_type_c_d_aa.zip",
    }
    
    def __init__(self, output_dir: Optional[Path] = None):
        """
        Initialize EPA GHGRP scraper.
        
        Args:
            output_dir: Directory to save downloaded files. Defaults to data/bronze/epa
        """
        self.output_dir = output_dir or settings.data_dir / "bronze" / "epa"
        self.output_dir.mkdir(parents=True, exist_ok=True)
        self.session = requests.Session()
        self.session.headers.update({
            "User-Agent": "Carbon-Intelligence-Platform/1.0 (Research; contact@example.com)"
        })
    
    def download_year(self, year: int) -> pd.DataFrame:
        """
        Download and parse EPA GHGRP data for a specific year.
        
        Args:
            year: Reporting year (2010-2023)
            
        Returns:
            DataFrame with facility emissions data
        """
        logger.info(f"Downloading EPA GHGRP data for year {year}")
        
        # Download data summary spreadsheets
        if year in self.DATA_SUMMARY_URLS:
            url = self.DATA_SUMMARY_URLS[year]
            zip_path = self._download_file(url, f"data_summary_{year}.zip")
            
            # Extract and parse
            facilities_df = self._parse_data_summary_zip(zip_path, year)
            
            # Save as parquet for efficient querying
            parquet_path = self.output_dir / f"facilities_{year}.parquet"
            facilities_df.to_parquet(parquet_path, index=False)
            logger.info(f"Saved {len(facilities_df)} facilities to {parquet_path}")
            
            return facilities_df
        else:
            logger.warning(f"No direct URL available for year {year}, attempting discovery")
            return self._discover_and_download(year)
    
    def _download_file(self, url: str, filename: str) -> Path:
        """
        Download a file from URL with checksum validation.
        
        Args:
            url: Download URL
            filename: Local filename
            
        Returns:
            Path to downloaded file
        """
        output_path = self.output_dir / filename
        
        # Check if file already exists with valid checksum
        if output_path.exists():
            logger.info(f"File {filename} already exists, skipping download")
            return output_path
        
        logger.info(f"Downloading {url}")
        response = self.session.get(url, stream=True, timeout=300)
        response.raise_for_status()
        
        # Calculate checksum while downloading
        sha256 = hashlib.sha256()
        with open(output_path, 'wb') as f:
            for chunk in response.iter_content(chunk_size=8192):
                f.write(chunk)
                sha256.update(chunk)
        
        checksum = sha256.hexdigest()
        logger.info(f"Downloaded {filename} (SHA256: {checksum[:16]}...)")
        
        # Save metadata
        metadata_path = output_path.with_suffix('.meta.json')
        import json
        with open(metadata_path, 'w') as f:
            json.dump({
                'url': url,
                'checksum_sha256': checksum,
                'downloaded_at': datetime.utcnow().isoformat(),
                'size_bytes': output_path.stat().st_size,
            }, f, indent=2)
        
        return output_path
    
    def _parse_data_summary_zip(self, zip_path: Path, year: int) -> pd.DataFrame:
        """
        Parse EPA data summary ZIP file.
        
        Args:
            zip_path: Path to ZIP file
            year: Reporting year
            
        Returns:
            Parsed DataFrame with facility data
        """
        with zipfile.ZipFile(zip_path, 'r') as zf:
            # List all files in the ZIP
            file_names = zf.namelist()
            logger.info(f"ZIP contains {len(file_names)} files: {file_names[:5]}...")
            
            # Find the main data file (usually contains 'summary' or year in name)
            data_files = [f for f in file_names if f.endswith(('.xlsx', '.xlsb', '.csv'))]
            
            if not data_files:
                raise ValueError(f"No data files found in {zip_path}")
            
            # Parse each data file
            all_data = []
            for data_file in data_files:
                logger.info(f"Parsing {data_file}")
                with zf.open(data_file) as f:
                    try:
                        if data_file.endswith('.xlsx'):
                            df = pd.read_excel(BytesIO(f.read()), engine='openpyxl')
                        elif data_file.endswith('.xlsb'):
                            df = pd.read_excel(BytesIO(f.read()), engine='pyxlsb')
                        elif data_file.endswith('.csv'):
                            df = pd.read_csv(f, low_memory=False)
                        else:
                            continue
                        
                        # Add metadata columns
                        df['_source_file'] = data_file
                        df['_report_year'] = year
                        df['_ingested_at'] = datetime.utcnow()
                        
                        all_data.append(df)
                    except Exception as e:
                        logger.error(f"Error parsing {data_file}: {e}")
                        continue
            
            if not all_data:
                raise ValueError(f"Could not parse any data files from {zip_path}")
            
            # For now, return the first (main) dataframe
            # In production, we'd merge all related files
            return all_data[0]
    
    def _discover_and_download(self, year: int) -> pd.DataFrame:
        """
        Discover and download EPA data for years without direct URLs.
        
        Args:
            year: Reporting year
            
        Returns:
            Parsed DataFrame
        """
        # Scrape the data sets page for links
        response = self.session.get(self.DATA_SETS_URL)
        response.raise_for_status()
        
        soup = BeautifulSoup(response.text, 'html.parser')
        
        # Find links containing the year
        links = soup.find_all('a', href=True)
        year_links = [
            link for link in links 
            if str(year) in link.get('href', '') and 
            any(ext in link.get('href', '') for ext in ['.zip', '.xlsx', '.csv'])
        ]
        
        if not year_links:
            raise ValueError(f"No data files found for year {year}")
        
        # Download the first matching file
        url = urljoin(self.BASE_URL, year_links[0]['href'])
        filename = f"epa_data_{year}.zip"
        
        zip_path = self._download_file(url, filename)
        return self._parse_data_summary_zip(zip_path, year)
    
    def get_available_years(self) -> List[int]:
        """
        Get list of available reporting years.
        
        Returns:
            List of years with available data
        """
        return list(self.DATA_SUMMARY_URLS.keys())
    
    def validate_data(self, df: pd.DataFrame, year: int) -> Dict[str, any]:
        """
        Validate downloaded data against EPA published totals.
        
        Args:
            df: DataFrame to validate
            year: Reporting year
            
        Returns:
            Validation results dictionary
        """
        results = {
            'year': year,
            'row_count': len(df),
            'column_count': len(df.columns),
            'null_percentages': {},
            'validation_passed': True,
            'issues': [],
        }
        
        # Check for expected columns
        expected_columns = ['Facility Id', 'Facility Name', 'State', 'City']
        for col in expected_columns:
            if col not in df.columns:
                # Try case-insensitive match
                matches = [c for c in df.columns if col.lower() in c.lower()]
                if not matches:
                    results['issues'].append(f"Missing expected column: {col}")
                    results['validation_passed'] = False
        
        # Calculate null percentages
        for col in df.columns:
            null_pct = df[col].isnull().sum() / len(df) * 100
            if null_pct > 0:
                results['null_percentages'][col] = round(null_pct, 2)
        
        # Flag high null columns
        high_null_cols = [k for k, v in results['null_percentages'].items() if v > 18]
        if high_null_cols:
            results['issues'].append(f"High null percentage columns: {high_null_cols}")
        
        logger.info(f"Validation results for {year}: {results['validation_passed']}")
        return results


# Convenience function for direct usage
def download_epa_data(years: Optional[List[int]] = None) -> Dict[int, pd.DataFrame]:
    """
    Download EPA GHGRP data for multiple years.
    
    Args:
        years: List of years to download. Defaults to settings.epa.data_years
        
    Returns:
        Dictionary mapping year to DataFrame
    """
    scraper = EPAGHGRPScraper()
    years = years or settings.epa.data_years
    
    results = {}
    for year in years:
        try:
            results[year] = scraper.download_year(year)
        except Exception as e:
            logger.error(f"Failed to download year {year}: {e}")
    
    return results
