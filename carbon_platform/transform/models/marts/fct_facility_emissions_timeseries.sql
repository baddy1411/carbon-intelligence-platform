{{
    config(
        materialized='table',
        partition_by={
            "field": "report_year",
            "data_type": "int64"
        },
        cluster_by=['facility_uuid', 'state_code', 'industry_group']
    )
}}

/*
    Fact Table: Facility Emissions Timeseries
    
    Analytics-ready model for:
    - Year-over-year emission trends
    - Percentage change calculations
    - Industry benchmark comparisons
    - Top emitter identification
*/

with facility_emissions as (
    select
        e.facility_uuid,
        f.epa_facility_id,
        f.facility_name,
        f.state_code,
        f.city,
        f.county,
        f.latitude,
        f.longitude,
        f.naics_code,
        f.industry_group,
        f.parent_company,
        e.report_year,
        
        -- Total emissions by facility/year
        sum(e.emission_mt_co2e) as total_emissions_mt_co2e,
        sum(e.emission_mt_co2e_comparable) as total_emissions_mt_co2e_comparable,
        
        -- Emissions by GHG category
        sum(case when e.ghg_category = 'CO2' then e.emission_mt_co2e else 0 end) as co2_emissions,
        sum(case when e.ghg_category = 'CH4' then e.emission_mt_co2e else 0 end) as ch4_emissions,
        sum(case when e.ghg_category = 'N2O' then e.emission_mt_co2e else 0 end) as n2o_emissions,
        sum(case when e.ghg_category in ('HFCs', 'PFCs', 'SF6') then e.emission_mt_co2e else 0 end) as fgas_emissions,
        
        -- Record count for data quality
        count(*) as emission_records,
        countif(e.has_quality_issues) as records_with_issues
        
    from {{ ref('stg_epa_emissions') }} e
    inner join {{ ref('stg_epa_facilities') }} f
        on e.facility_uuid = f.facility_uuid
        and e.report_year = f.report_year
    group by 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
),

-- Calculate year-over-year changes
with_yoy as (
    select
        *,
        
        -- Previous year emissions
        lag(total_emissions_mt_co2e) over (
            partition by facility_uuid 
            order by report_year
        ) as prev_year_emissions,
        
        lag(report_year) over (
            partition by facility_uuid 
            order by report_year
        ) as prev_year,
        
        -- First reporting year
        min(report_year) over (
            partition by facility_uuid
        ) as first_report_year,
        
        -- Total years reporting
        count(*) over (
            partition by facility_uuid
        ) as years_reporting
        
    from facility_emissions
),

-- Add industry benchmarks
with_benchmarks as (
    select
        y.*,
        ef.avg_facility_emissions_mt_co2e as industry_avg_emissions,
        ef.low_emitter_threshold,
        ef.high_emitter_threshold,
        ef.total_industry_emissions_mt_co2e,
        ef.facility_count as industry_facility_count
    from with_yoy y
    left join {{ ref('int_emission_factors') }} ef
        on y.naics_code = ef.naics_code
),

-- Calculate rankings and classifications
final as (
    select
        -- Identifiers
        {{ dbt_utils.generate_surrogate_key(['facility_uuid', 'report_year']) }} as emission_record_id,
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        city,
        county,
        latitude,
        longitude,
        naics_code,
        industry_group,
        parent_company,
        report_year,
        
        -- Emissions
        round(total_emissions_mt_co2e, 2) as total_emissions_mt_co2e,
        round(total_emissions_mt_co2e_comparable, 2) as total_emissions_mt_co2e_comparable,
        round(co2_emissions, 2) as co2_emissions_mt_co2e,
        round(ch4_emissions, 2) as ch4_emissions_mt_co2e,
        round(n2o_emissions, 2) as n2o_emissions_mt_co2e,
        round(fgas_emissions, 2) as fgas_emissions_mt_co2e,
        
        -- Year-over-year change
        round(prev_year_emissions, 2) as prev_year_emissions_mt_co2e,
        case
            when prev_year_emissions > 0 then
                round((total_emissions_mt_co2e - prev_year_emissions) / prev_year_emissions * 100, 2)
            else null
        end as yoy_change_percent,
        
        -- Absolute change
        round(total_emissions_mt_co2e - coalesce(prev_year_emissions, 0), 2) as yoy_change_absolute,
        
        -- Trend direction
        case
            when prev_year_emissions is null then 'First Year'
            when total_emissions_mt_co2e > prev_year_emissions * 1.05 then 'Increasing'
            when total_emissions_mt_co2e < prev_year_emissions * 0.95 then 'Decreasing'
            else 'Stable'
        end as emission_trend,
        
        -- Industry comparison
        round(industry_avg_emissions, 2) as industry_avg_emissions_mt_co2e,
        case
            when industry_avg_emissions > 0 then
                round((total_emissions_mt_co2e / industry_avg_emissions - 1) * 100, 2)
            else null
        end as pct_vs_industry_avg,
        
        -- Classification
        case
            when total_emissions_mt_co2e > high_emitter_threshold then 'High Emitter'
            when total_emissions_mt_co2e < low_emitter_threshold then 'Low Emitter'
            else 'Average Emitter'
        end as emitter_classification,
        
        -- Rankings
        row_number() over (
            partition by report_year 
            order by total_emissions_mt_co2e desc
        ) as national_rank,
        
        row_number() over (
            partition by state_code, report_year 
            order by total_emissions_mt_co2e desc
        ) as state_rank,
        
        row_number() over (
            partition by industry_group, report_year 
            order by total_emissions_mt_co2e desc
        ) as industry_rank,
        
        -- Contribution percentages
        round(total_emissions_mt_co2e / nullif(
            sum(total_emissions_mt_co2e) over (partition by report_year), 0
        ) * 100, 4) as pct_of_national_emissions,
        
        round(total_emissions_mt_co2e / nullif(
            sum(total_emissions_mt_co2e) over (partition by state_code, report_year), 0
        ) * 100, 4) as pct_of_state_emissions,
        
        -- Reporting history
        first_report_year,
        years_reporting,
        report_year - first_report_year + 1 as years_since_first_report,
        
        -- Data quality
        emission_records,
        records_with_issues,
        round(records_with_issues / nullif(emission_records, 0) * 100, 2) as pct_records_with_issues,
        
        current_timestamp() as dbt_updated_at
        
    from with_benchmarks
)

select * from final
