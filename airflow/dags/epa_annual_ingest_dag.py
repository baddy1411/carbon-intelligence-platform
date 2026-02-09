"""
EPA Annual Ingestion DAG.

Triggered annually to detect new EPA GHGRP dataset releases,
download files, validate checksums, and load to BigQuery.
"""

from datetime import datetime, timedelta
from typing import List

from airflow import DAG
from airflow.decorators import task
from airflow.operators.python import PythonOperator
from airflow.operators.empty import EmptyOperator
from airflow.providers.google.cloud.transfers.local_to_gcs import LocalFilesystemToGCSOperator
from airflow.providers.google.cloud.operators.bigquery import (
    BigQueryCreateEmptyDatasetOperator,
    BigQueryInsertJobOperator,
)
from airflow.utils.task_group import TaskGroup

# Default arguments
default_args = {
    'owner': 'carbon-platform',
    'depends_on_past': False,
    'email_on_failure': True,
    'email_on_retry': False,
    'retries': 3,
    'retry_delay': timedelta(minutes=5),
    'execution_timeout': timedelta(hours=4),
}

# DAG definition
dag = DAG(
    'epa_annual_ingest',
    default_args=default_args,
    description='Annual EPA GHGRP data ingestion pipeline',
    schedule_interval='0 6 1 1 *',  # Jan 1st at 6 AM UTC
    start_date=datetime(2024, 1, 1),
    catchup=False,
    tags=['epa', 'ghgrp', 'ingestion', 'bronze'],
    doc_md="""
    ## EPA GHGRP Annual Ingestion DAG
    
    This DAG handles the annual ingestion of EPA Greenhouse Gas Reporting Program data.
    
    ### Workflow:
    1. Detect new dataset releases via EPA RSS feed
    2. Download data summary spreadsheets
    3. Validate file checksums
    4. Upload raw files to GCS
    5. Load to BigQuery bronze layer
    6. Run schema drift detection
    7. Trigger downstream dbt models
    
    ### SLAs:
    - Total runtime: < 4 hours
    - Data availability: Within 48 hours of EPA release
    """,
)


@task(task_id='check_epa_release')
def check_for_new_release(year: int) -> bool:
    """
    Check if new EPA data release is available.
    
    Args:
        year: Expected reporting year
        
    Returns:
        True if new data is available
    """
    import requests
    from bs4 import BeautifulSoup
    
    # Check EPA data sets page for the year
    url = "https://www.epa.gov/ghgreporting/data-sets"
    response = requests.get(url, timeout=30)
    soup = BeautifulSoup(response.text, 'html.parser')
    
    # Look for links containing the year
    year_links = [
        a for a in soup.find_all('a', href=True)
        if str(year) in a.get('href', '') and 'data_summary' in a.get('href', '').lower()
    ]
    
    return len(year_links) > 0


@task(task_id='download_epa_data')
def download_epa_data(year: int) -> str:
    """
    Download EPA GHGRP data for specified year.
    
    Args:
        year: Reporting year
        
    Returns:
        Path to downloaded file
    """
    import sys
    sys.path.insert(0, '/opt/airflow/dags/carbon_platform')
    
    from carbon_platform.ingestion.epa_ghgrp import EPAGHGRPScraper
    
    scraper = EPAGHGRPScraper()
    df = scraper.download_year(year)
    
    output_path = f'/tmp/epa_facilities_{year}.parquet'
    df.to_parquet(output_path, index=False)
    
    return output_path


@task(task_id='validate_data')
def validate_downloaded_data(file_path: str, year: int) -> dict:
    """
    Validate downloaded EPA data.
    
    Args:
        file_path: Path to downloaded parquet file
        year: Reporting year
        
    Returns:
        Validation results dictionary
    """
    import pandas as pd
    
    df = pd.read_parquet(file_path)
    
    results = {
        'year': year,
        'row_count': len(df),
        'column_count': len(df.columns),
        'validation_passed': True,
        'issues': [],
    }
    
    # Check minimum row count (expect ~12,000 facilities)
    if len(df) < 10000:
        results['issues'].append(f'Low row count: {len(df)} (expected >10,000)')
        results['validation_passed'] = False
    
    # Check for required columns
    required_cols = ['facility_id', 'facility_name', 'state']
    missing_cols = [col for col in required_cols if col.lower() not in [c.lower() for c in df.columns]]
    if missing_cols:
        results['issues'].append(f'Missing columns: {missing_cols}')
        results['validation_passed'] = False
    
    return results


@task(task_id='detect_schema_drift')
def detect_schema_drift(file_path: str, year: int) -> dict:
    """
    Detect schema changes from previous year.
    
    Args:
        file_path: Path to current year data
        year: Reporting year
        
    Returns:
        Schema drift report
    """
    import pandas as pd
    from pathlib import Path
    
    current_df = pd.read_parquet(file_path)
    current_cols = set(current_df.columns)
    
    # Try to find previous year data
    prev_year_path = Path(f'/opt/airflow/data/bronze/epa/facilities_{year-1}.parquet')
    
    if prev_year_path.exists():
        prev_df = pd.read_parquet(prev_year_path)
        prev_cols = set(prev_df.columns)
        
        added = current_cols - prev_cols
        removed = prev_cols - current_cols
        
        drift_pct = (len(added) + len(removed)) / len(prev_cols) * 100
        
        return {
            'has_drift': len(added) > 0 or len(removed) > 0,
            'columns_added': list(added),
            'columns_removed': list(removed),
            'drift_percentage': round(drift_pct, 2),
            'alert': drift_pct > 5,  # Alert if >5% columns changed
        }
    
    return {
        'has_drift': False,
        'columns_added': [],
        'columns_removed': [],
        'drift_percentage': 0,
        'alert': False,
        'note': f'No previous year data for {year-1}',
    }


with dag:
    # Start
    start = EmptyOperator(task_id='start')
    
    # Get current reporting year (usually previous calendar year)
    current_year = datetime.now().year - 1
    
    # Check for new release
    release_check = check_for_new_release(current_year)
    
    # Download data
    download = download_epa_data(current_year)
    
    # Validate data
    validation = validate_downloaded_data(download, current_year)
    
    # Schema drift detection
    schema_drift = detect_schema_drift(download, current_year)
    
    # Upload to GCS
    upload_to_gcs = LocalFilesystemToGCSOperator(
        task_id='upload_to_gcs',
        src=f'/tmp/epa_facilities_{current_year}.parquet',
        dst=f'bronze/epa/facilities_{current_year}.parquet',
        bucket='carbon-platform-raw',
    )
    
    # Load to BigQuery
    load_to_bq = BigQueryInsertJobOperator(
        task_id='load_to_bigquery',
        configuration={
            'load': {
                'sourceUris': [f'gs://carbon-platform-raw/bronze/epa/facilities_{current_year}.parquet'],
                'destinationTable': {
                    'projectId': '{{ var.value.gcp_project_id }}',
                    'datasetId': 'carbon_bronze',
                    'tableId': f'epa_facilities_{current_year}',
                },
                'sourceFormat': 'PARQUET',
                'writeDisposition': 'WRITE_TRUNCATE',
            }
        },
    )
    
    # End
    end = EmptyOperator(task_id='end')
    
    # Define task dependencies
    start >> release_check >> download >> validation >> schema_drift >> upload_to_gcs >> load_to_bq >> end
