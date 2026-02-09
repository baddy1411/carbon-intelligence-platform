"""
CLI entry point for Carbon Intelligence Platform.

Provides commands for data ingestion, transformation, and quality checks.
"""

import click
from rich.console import Console

from carbon_platform import __version__
from carbon_platform.config import settings

console = Console()


@click.group()
@click.version_option(version=__version__)
def main():
    """Carbon Intelligence Platform CLI."""
    pass


@main.command()
@click.option("--source", "-s", type=click.Choice(["epa", "openaq", "worldbank", "all"]), 
              default="all", help="Data source to ingest")
@click.option("--year", "-y", type=int, default=None, help="Specific year to ingest (EPA only)")
@click.option("--dry-run", is_flag=True, help="Simulate without writing data")
def ingest(source: str, year: int, dry_run: bool):
    """Ingest data from specified sources."""
    console.print(f"[bold blue]Carbon Intelligence Platform v{__version__}[/bold blue]")
    console.print(f"Ingesting from: [green]{source}[/green]")
    
    if dry_run:
        console.print("[yellow]DRY RUN - No data will be written[/yellow]")
    
    # Ensure directories exist
    settings.ensure_directories()
    
    if source in ("epa", "all"):
        _ingest_epa(year, dry_run)
    
    if source in ("openaq", "all"):
        _ingest_openaq(dry_run)
    
    if source in ("worldbank", "all"):
        _ingest_worldbank(dry_run)
    
    console.print("[bold green]✓ Ingestion complete![/bold green]")


def _ingest_epa(year: int, dry_run: bool):
    """Ingest EPA GHGRP data."""
    from carbon_platform.ingestion.epa_ghgrp import EPAGHGRPScraper
    
    years = [year] if year else settings.epa.data_years
    console.print(f"  → EPA GHGRP: Years {years}")
    
    if not dry_run:
        scraper = EPAGHGRPScraper()
        for y in years:
            with console.status(f"Downloading EPA data for {y}..."):
                scraper.download_year(y)


def _ingest_openaq(dry_run: bool):
    """Ingest OpenAQ air quality data."""
    from carbon_platform.ingestion.openaq import OpenAQClient
    
    console.print("  → OpenAQ: Real-time air quality")
    
    if not dry_run:
        client = OpenAQClient()
        with console.status("Fetching OpenAQ stations..."):
            stations = client.get_us_stations()
            console.print(f"    Found {len(stations)} US stations")


def _ingest_worldbank(dry_run: bool):
    """Ingest World Bank carbon pricing data."""
    from carbon_platform.ingestion.world_bank import WorldBankParser
    
    console.print("  → World Bank: Carbon pricing data")
    
    if not dry_run:
        parser = WorldBankParser()
        with console.status("Downloading carbon pricing data..."):
            parser.download_and_parse()


@main.command()
@click.option("--models", "-m", type=str, default=None, help="Specific models to run")
@click.option("--full-refresh", is_flag=True, help="Full refresh instead of incremental")
def transform(models: str, full_refresh: bool):
    """Run dbt transformations."""
    import subprocess
    
    console.print("[bold blue]Running dbt transformations...[/bold blue]")
    
    cmd = ["dbt", "run"]
    if models:
        cmd.extend(["--select", models])
    if full_refresh:
        cmd.append("--full-refresh")
    
    result = subprocess.run(
        cmd,
        cwd=settings.project_root / "carbon_platform" / "transform",
        capture_output=True,
        text=True
    )
    
    if result.returncode == 0:
        console.print("[bold green]✓ dbt run complete![/bold green]")
    else:
        console.print(f"[bold red]✗ dbt failed:[/bold red]\n{result.stderr}")


@main.command()
def validate():
    """Run data quality validations."""
    console.print("[bold blue]Running data quality checks...[/bold blue]")
    
    # TODO: Integrate Great Expectations
    console.print("[yellow]Great Expectations validation not yet implemented[/yellow]")


@main.command()
def status():
    """Show platform status and configuration."""
    console.print("[bold blue]Carbon Intelligence Platform Status[/bold blue]\n")
    
    console.print("[bold]Configuration:[/bold]")
    console.print(f"  GCP Project: {settings.gcp.project_id}")
    console.print(f"  Region: {settings.gcp.region}")
    console.print(f"  BigQuery Datasets: {settings.bigquery.dataset_bronze}, {settings.bigquery.dataset_silver}, {settings.bigquery.dataset_gold}")
    console.print(f"  EPA Years: {settings.epa.data_years}")
    
    console.print("\n[bold]Feature Flags:[/bold]")
    console.print(f"  Real-time OpenAQ: {'✓' if settings.features.real_time_openaq else '✗'}")
    console.print(f"  Anomaly Detection: {'✓' if settings.features.anomaly_detection else '✗'}")
    console.print(f"  Alerts: {'✓' if settings.features.alerts else '✗'}")
    
    console.print("\n[bold]Data Directories:[/bold]")
    for layer in ["bronze", "silver", "gold"]:
        path = settings.data_dir / layer
        exists = "✓" if path.exists() else "✗"
        console.print(f"  {layer}: {path} [{exists}]")


if __name__ == "__main__":
    main()
