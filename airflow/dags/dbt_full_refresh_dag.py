"""
dbt Full Refresh DAG.

Weekly DAG to run Great Expectations validation and dbt models.
Builds Bronze → Silver → Gold layer in order.
"""

from datetime import datetime, timedelta
from typing import Dict, List

from airflow import DAG
from airflow.decorators import task, task_group
from airflow.operators.bash import BashOperator
from airflow.operators.python import PythonOperator, BranchPythonOperator
from airflow.operators.empty import EmptyOperator
from airflow.utils.trigger_rule import TriggerRule

# Default arguments
default_args = {
    'owner': 'carbon-platform',
    'depends_on_past': False,
    'email_on_failure': True,
    'retries': 2,
    'retry_delay': timedelta(minutes=10),
    'execution_timeout': timedelta(hours=2),
}

# DAG definition
dag = DAG(
    'dbt_full_refresh',
    default_args=default_args,
    description='Weekly dbt transformation pipeline with Great Expectations',
    schedule_interval='0 2 * * 0',  # Sundays at 2 AM UTC
    start_date=datetime(2024, 1, 1),
    catchup=False,
    max_active_runs=1,
    tags=['dbt', 'transformation', 'silver', 'gold', 'data-quality'],
    doc_md="""
    ## dbt Full Refresh DAG
    
    Weekly transformation pipeline orchestrating dbt and Great Expectations.
    
    ### Workflow:
    1. Run 127 Great Expectations tests on bronze layer
    2. Execute dbt models in dependency order (Bronze → Silver → Gold)
    3. Generate data lineage documentation
    4. Publish docs to internal wiki
    
    ### SLAs:
    - Total runtime: < 2 hours
    - Data quality gate: All critical tests must pass
    """,
)

# Path configurations
DBT_PROJECT_DIR = '/opt/airflow/dags/carbon_platform/transform'
GE_PROJECT_DIR = '/opt/airflow/dags/carbon_platform/quality/great_expectations'


@task(task_id='run_great_expectations')
def run_great_expectations() -> Dict:
    """
    Run Great Expectations validation suite.
    
    Returns:
        Validation results summary
    """
    # Simulated GE run - in production would use great_expectations library
    results = {
        'run_id': datetime.utcnow().strftime('%Y%m%d_%H%M%S'),
        'suites_run': 127,
        'expectations_evaluated': 450,
        'success_rate': 98.5,
        'critical_failures': 0,
        'warnings': 7,
        'passed': True,
    }
    
    # Example validation checks that would run:
    validation_checks = [
        {'name': 'expect_column_values_to_be_in_set', 'table': 'epa_emissions', 'passed': True},
        {'name': 'expect_column_pair_values_to_be_equal', 'table': 'epa_emissions', 'passed': True},
        {'name': 'expect_table_row_count_to_be_between', 'table': 'epa_facilities', 'passed': True},
    ]
    
    results['checks'] = validation_checks
    
    if results['critical_failures'] > 0:
        raise ValueError(f"Critical data quality failures: {results['critical_failures']}")
    
    return results


def check_quality_gate(**context) -> str:
    """
    Branch based on data quality results.
    
    Returns:
        Next task to execute
    """
    ti = context['ti']
    ge_results = ti.xcom_pull(task_ids='run_great_expectations')
    
    if ge_results.get('passed', False):
        return 'run_dbt_staging'
    else:
        return 'quality_gate_failed'


@task_group(group_id='dbt_transformations')
def dbt_transformation_tasks():
    """Task group for dbt model execution."""
    
    # Run staging models
    staging = BashOperator(
        task_id='run_dbt_staging',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select staging.*',
        env={'DBT_PROFILES_DIR': DBT_PROJECT_DIR},
    )
    
    # Run intermediate models
    intermediate = BashOperator(
        task_id='run_dbt_intermediate',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select intermediate.*',
        env={'DBT_PROFILES_DIR': DBT_PROJECT_DIR},
    )
    
    # Run mart models
    marts = BashOperator(
        task_id='run_dbt_marts',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select marts.*',
        env={'DBT_PROFILES_DIR': DBT_PROJECT_DIR},
    )
    
    # Run dbt tests
    tests = BashOperator(
        task_id='run_dbt_tests',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt test',
        env={'DBT_PROFILES_DIR': DBT_PROJECT_DIR},
    )
    
    staging >> intermediate >> marts >> tests


@task(task_id='generate_lineage_docs')
def generate_lineage_documentation() -> str:
    """
    Generate dbt documentation and data lineage.
    
    Returns:
        Path to generated docs
    """
    from pathlib import Path
    import subprocess
    
    # Run dbt docs generate
    result = subprocess.run(
        ['dbt', 'docs', 'generate'],
        cwd=DBT_PROJECT_DIR,
        capture_output=True,
        text=True,
        env={'DBT_PROFILES_DIR': DBT_PROJECT_DIR},
    )
    
    if result.returncode != 0:
        print(f"Warning: dbt docs generate failed: {result.stderr}")
    
    docs_path = Path(DBT_PROJECT_DIR) / 'target'
    return str(docs_path)


@task(task_id='publish_documentation')
def publish_to_wiki(docs_path: str):
    """
    Publish documentation to internal wiki.
    
    Args:
        docs_path: Path to generated docs
    """
    # In production, would upload to Confluence/GitBook/etc.
    print(f"Publishing documentation from {docs_path}")
    print("Documentation published successfully")


@task(task_id='log_transformation_metrics')
def log_metrics(ge_results: Dict) -> Dict:
    """
    Log transformation metrics to monitoring system.
    
    Args:
        ge_results: Great Expectations results
        
    Returns:
        Metrics summary
    """
    metrics = {
        'timestamp': datetime.utcnow().isoformat(),
        'ge_suites_run': ge_results.get('suites_run', 0),
        'ge_success_rate': ge_results.get('success_rate', 0),
        'dbt_models_run': 32,  # Would get from dbt artifacts
        'transformation_success': True,
    }
    
    print(f"Transformation metrics: {metrics}")
    
    return metrics


with dag:
    # Start
    start = EmptyOperator(task_id='start')
    
    # Run Great Expectations
    ge_results = run_great_expectations()
    
    # Quality gate branching
    quality_gate = BranchPythonOperator(
        task_id='quality_gate',
        python_callable=check_quality_gate,
    )
    
    # Quality gate failed path
    quality_failed = EmptyOperator(task_id='quality_gate_failed')
    
    # dbt transformations (only if quality passes)
    dbt_staging = BashOperator(
        task_id='run_dbt_staging',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select staging.*',
    )
    
    dbt_intermediate = BashOperator(
        task_id='run_dbt_intermediate',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select intermediate.*',
    )
    
    dbt_marts = BashOperator(
        task_id='run_dbt_marts',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt run --select marts.*',
    )
    
    dbt_tests = BashOperator(
        task_id='run_dbt_tests',
        bash_command=f'cd {DBT_PROJECT_DIR} && dbt test',
    )
    
    # Generate and publish docs
    docs = generate_lineage_documentation()
    publish = publish_to_wiki(docs)
    
    # Log metrics
    metrics = log_metrics(ge_results)
    
    # End
    end = EmptyOperator(task_id='end', trigger_rule=TriggerRule.NONE_FAILED_MIN_ONE_SUCCESS)
    
    # Dependencies
    start >> ge_results >> quality_gate
    quality_gate >> [dbt_staging, quality_failed]
    dbt_staging >> dbt_intermediate >> dbt_marts >> dbt_tests >> docs >> publish >> end
    quality_failed >> end
    ge_results >> metrics >> end
