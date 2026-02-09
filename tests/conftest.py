"""
Pytest configuration and fixtures.
"""

import pytest
import os
from pathlib import Path


@pytest.fixture(scope="session")
def project_root():
    """Return project root directory."""
    return Path(__file__).parent.parent


@pytest.fixture(scope="session")
def test_data_dir(project_root):
    """Return test data directory."""
    return project_root / "tests" / "fixtures"


@pytest.fixture
def sample_epa_data():
    """Provide sample EPA facility data."""
    import pandas as pd
    
    return pd.DataFrame({
        'facility_id': [1001, 1002, 1003],
        'facility_name': ['Power Plant Alpha', 'Refinery Beta', 'Chemical Plant Gamma'],
        'state': ['TX', 'CA', 'LA'],
        'latitude': [29.7604, 34.0522, 30.4583],
        'longitude': [-95.3698, -118.2437, -91.1403],
        'naics_code': ['221112', '324110', '325110'],
        'total_emissions_mt': [1500000, 800000, 450000],
        'report_year': [2023, 2023, 2023],
    })


@pytest.fixture
def sample_openaq_data():
    """Provide sample OpenAQ readings."""
    import pandas as pd
    from datetime import datetime, timedelta
    
    base_time = datetime(2024, 1, 15, 10, 0, 0)
    
    return pd.DataFrame({
        'location_id': [12345] * 24,
        'parameter': ['pm25'] * 24,
        'value': [12.5 + i * 0.5 for i in range(24)],
        'unit': ['µg/m³'] * 24,
        'timestamp': [base_time + timedelta(hours=i) for i in range(24)],
        'latitude': [29.7604] * 24,
        'longitude': [-95.3698] * 24,
    })


@pytest.fixture
def sample_carbon_pricing():
    """Provide sample carbon pricing data."""
    import pandas as pd
    
    return pd.DataFrame({
        'jurisdiction': ['California', 'RGGI', 'EU ETS'],
        'policy_type': ['Cap-and-Trade', 'Cap-and-Trade', 'Cap-and-Trade'],
        'price_usd_per_ton': [30.0, 13.0, 85.0],
        'coverage_percent': [85, 45, 80],
        'sectors_covered': [
            ['Power', 'Industry', 'Transport'],
            ['Power'],
            ['Power', 'Industry', 'Aviation'],
        ],
    })


@pytest.fixture
def mock_env_vars(monkeypatch):
    """Set mock environment variables."""
    monkeypatch.setenv('GCP_PROJECT_ID', 'test-project')
    monkeypatch.setenv('OPENAQ_API_KEY', 'test_api_key_12345')
    monkeypatch.setenv('EPA_DATA_YEARS', '2022,2023')
    monkeypatch.setenv('BIGQUERY_DATASET', 'carbon_test')


@pytest.fixture
def temp_output_dir(tmp_path):
    """Provide temporary output directory."""
    output_dir = tmp_path / "output"
    output_dir.mkdir()
    return output_dir


# Markers
def pytest_configure(config):
    """Configure custom markers."""
    config.addinivalue_line(
        "markers", "integration: marks tests as integration tests (may require external services)"
    )
    config.addinivalue_line(
        "markers", "slow: marks tests as slow running"
    )
