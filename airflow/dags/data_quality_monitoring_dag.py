"""
Data Quality Monitoring DAG.

Hourly DAG to check data quality metrics, detect anomalies,
and update Grafana dashboards.
"""

from datetime import datetime, timedelta
from typing import Dict, List

from airflow import DAG
from airflow.decorators import task
from airflow.operators.empty import EmptyOperator
from airflow.utils.trigger_rule import TriggerRule

# Default arguments
default_args = {
    'owner': 'carbon-platform',
    'depends_on_past': False,
    'email_on_failure': False,
    'retries': 1,
    'retry_delay': timedelta(minutes=2),
    'execution_timeout': timedelta(minutes=15),
}

# DAG definition
dag = DAG(
    'data_quality_monitoring',
    default_args=default_args,
    description='Hourly data quality monitoring and alerting',
    schedule_interval='0 * * * *',  # Every hour
    start_date=datetime(2024, 1, 1),
    catchup=False,
    max_active_runs=1,
    tags=['data-quality', 'monitoring', 'alerting'],
    doc_md="""
    ## Data Quality Monitoring DAG
    
    Continuous data quality monitoring for the carbon platform.
    
    ### Checks Performed:
    - Row count deltas (detect data drops/spikes)
    - Null percentage thresholds
    - Duplicate key detection
    - Emission calculation validation
    - Freshness SLAs (OpenAQ <30 min, EPA <48 hours)
    
    ### Alerts:
    - PagerDuty for critical failures
    - Slack for warnings
    - Grafana metrics update
    """,
)


@task(task_id='check_row_counts')
def check_row_count_deltas() -> Dict:
    """
    Check for unexpected row count changes.
    
    Returns:
        Row count delta analysis
    """
    # In production, would query BigQuery for actual counts
    results = {
        'tables_checked': 6,
        'deltas': [
            {'table': 'epa_facilities', 'current': 12453, 'previous': 12450, 'delta_pct': 0.02, 'status': 'ok'},
            {'table': 'epa_emissions', 'current': 2500000, 'previous': 2499850, 'delta_pct': 0.01, 'status': 'ok'},
            {'table': 'openaq_readings', 'current': 8500000, 'previous': 8450000, 'delta_pct': 0.59, 'status': 'ok'},
            {'table': 'carbon_pricing', 'current': 12, 'previous': 12, 'delta_pct': 0, 'status': 'ok'},
        ],
        'alerts': [],
        'passed': True,
    }
    
    # Check for anomalous deltas (>10% change)
    for delta in results['deltas']:
        if abs(delta['delta_pct']) > 10:
            results['alerts'].append({
                'table': delta['table'],
                'severity': 'warning',
                'message': f"Row count changed by {delta['delta_pct']:.1f}%",
            })
            results['passed'] = False
    
    return results


@task(task_id='check_null_percentages')
def check_null_thresholds() -> Dict:
    """
    Check for columns exceeding null thresholds.
    
    Returns:
        Null percentage analysis
    """
    # Max allowed null percentage is 18% (per project requirements)
    MAX_NULL_PCT = 18.0
    
    results = {
        'columns_checked': 45,
        'violations': [],
        'passed': True,
    }
    
    # Simulated column null percentages
    column_nulls = [
        {'table': 'epa_facilities', 'column': 'latitude', 'null_pct': 15.2},
        {'table': 'epa_facilities', 'column': 'longitude', 'null_pct': 15.2},
        {'table': 'epa_facilities', 'column': 'parent_company', 'null_pct': 8.5},
        {'table': 'epa_emissions', 'column': 'ghg_quantity', 'null_pct': 0.3},
        {'table': 'openaq_readings', 'column': 'value', 'null_pct': 1.2},
    ]
    
    for col in column_nulls:
        if col['null_pct'] > MAX_NULL_PCT:
            results['violations'].append(col)
            results['passed'] = False
    
    return results


@task(task_id='check_duplicate_keys')
def check_duplicate_keys() -> Dict:
    """
    Check for duplicate primary keys.
    
    Returns:
        Duplicate key analysis
    """
    results = {
        'tables_checked': 4,
        'duplicates': [],
        'passed': True,
    }
    
    # Simulated duplicate checks
    tables = [
        {'table': 'fct_facility_emissions_timeseries', 'key': 'emission_record_id', 'duplicates': 0},
        {'table': 'fct_air_quality_correlation', 'key': 'correlation_id', 'duplicates': 0},
        {'table': 'fct_carbon_price_impact', 'key': 'impact_id', 'duplicates': 0},
        {'table': 'stg_epa_facilities', 'key': 'facility_uuid', 'duplicates': 0},
    ]
    
    for table in tables:
        if table['duplicates'] > 0:
            results['duplicates'].append(table)
            results['passed'] = False
    
    return results


@task(task_id='validate_emission_calculations')
def validate_emission_totals() -> Dict:
    """
    Validate emission calculations against EPA published totals.
    
    Returns:
        Validation results
    """
    # Compare calculated totals with EPA published values
    results = {
        'years_validated': [2022, 2023],
        'validations': [],
        'passed': True,
    }
    
    # Simulated validation - would compare with EPA published totals
    validations = [
        {
            'year': 2023,
            'calculated_total_mt': 3245678901,
            'epa_published_mt': 3247000000,
            'difference_pct': 0.04,
            'status': 'pass',
        },
        {
            'year': 2022,
            'calculated_total_mt': 3198765432,
            'epa_published_mt': 3200000000,
            'difference_pct': 0.04,
            'status': 'pass',
        },
    ]
    
    # Fail if difference > 1%
    for v in validations:
        if abs(v['difference_pct']) > 1.0:
            v['status'] = 'fail'
            results['passed'] = False
    
    results['validations'] = validations
    
    return results


@task(task_id='check_freshness_slas')
def check_data_freshness() -> Dict:
    """
    Check data freshness against SLAs.
    
    Returns:
        Freshness SLA status
    """
    from datetime import datetime, timezone
    
    results = {
        'sources_checked': 3,
        'sla_status': [],
        'passed': True,
    }
    
    # Simulated freshness checks
    now = datetime.now(timezone.utc)
    
    sources = [
        {
            'source': 'openaq',
            'sla_minutes': 30,
            'last_update': now - timedelta(minutes=12),
            'compliant': True,
        },
        {
            'source': 'epa_facilities',
            'sla_hours': 48,
            'last_update': now - timedelta(hours=2),
            'compliant': True,
        },
        {
            'source': 'carbon_pricing',
            'sla_days': 90,
            'last_update': now - timedelta(days=45),
            'compliant': True,
        },
    ]
    
    for source in sources:
        if not source['compliant']:
            results['passed'] = False
        results['sla_status'].append({
            'source': source['source'],
            'compliant': source['compliant'],
        })
    
    return results


@task(task_id='update_grafana_metrics')
def update_monitoring_metrics(
    row_counts: Dict,
    null_checks: Dict,
    duplicate_checks: Dict,
    emission_validation: Dict,
    freshness: Dict,
) -> Dict:
    """
    Update Grafana metrics for monitoring dashboard.
    
    Args:
        All check results
        
    Returns:
        Consolidated metrics
    """
    metrics = {
        'timestamp': datetime.utcnow().isoformat(),
        'overall_health': 'healthy',
        'checks': {
            'row_counts': row_counts.get('passed', False),
            'null_thresholds': null_checks.get('passed', False),
            'duplicate_keys': duplicate_checks.get('passed', False),
            'emission_validation': emission_validation.get('passed', False),
            'freshness_slas': freshness.get('passed', False),
        },
        'alerts_triggered': 0,
    }
    
    # Determine overall health
    if not all(metrics['checks'].values()):
        metrics['overall_health'] = 'degraded'
        metrics['alerts_triggered'] = sum(1 for v in metrics['checks'].values() if not v)
    
    # In production, push to Grafana/Prometheus
    print(f"Grafana metrics updated: {metrics}")
    
    return metrics


@task(task_id='send_alerts', trigger_rule=TriggerRule.ALL_DONE)
def send_alerts_if_needed(metrics: Dict):
    """
    Send alerts for any failures.
    
    Args:
        metrics: Consolidated metrics from all checks
    """
    if metrics['overall_health'] != 'healthy':
        failed_checks = [k for k, v in metrics['checks'].items() if not v]
        
        alert = {
            'severity': 'warning',
            'message': f"Data quality checks failed: {', '.join(failed_checks)}",
            'timestamp': metrics['timestamp'],
        }
        
        # In production, send to PagerDuty/Slack
        print(f"ALERT: {alert}")
    else:
        print("All data quality checks passed - no alerts needed")


with dag:
    # Start
    start = EmptyOperator(task_id='start')
    
    # Run all checks in parallel
    row_counts = check_row_count_deltas()
    null_checks = check_null_thresholds()
    duplicate_checks = check_duplicate_keys()
    emission_validation = validate_emission_totals()
    freshness = check_data_freshness()
    
    # Update metrics
    metrics = update_monitoring_metrics(
        row_counts, null_checks, duplicate_checks, emission_validation, freshness
    )
    
    # Send alerts
    alerts = send_alerts_if_needed(metrics)
    
    # End
    end = EmptyOperator(task_id='end', trigger_rule=TriggerRule.ALL_DONE)
    
    # Dependencies
    start >> [row_counts, null_checks, duplicate_checks, emission_validation, freshness]
    [row_counts, null_checks, duplicate_checks, emission_validation, freshness] >> metrics >> alerts >> end
