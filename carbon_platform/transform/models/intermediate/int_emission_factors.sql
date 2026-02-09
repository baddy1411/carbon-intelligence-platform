{{
    config(
        materialized='table'
    )
}}

/*
    Intermediate model: Industry-specific emission factors
    
    Combines seed data with calculated averages from actual EPA data
    to provide robust emission factors for benchmarking.
*/

with seed_factors as (
    select
        industry_naics_code,
        industry_name,
        emission_factor,
        emission_factor_unit,
        source,
        date(last_updated) as last_updated
    from {{ ref('industry_emission_factors') }}
),

-- Calculate average emissions by industry from actual EPA data
actual_emissions as (
    select
        f.naics_code,
        f.industry_group,
        avg(e.emission_mt_co2e) as avg_facility_emissions,
        stddev(e.emission_mt_co2e) as stddev_facility_emissions,
        count(distinct f.facility_uuid) as facility_count,
        sum(e.emission_mt_co2e) as total_emissions
    from {{ ref('stg_epa_facilities') }} f
    inner join {{ ref('stg_epa_emissions') }} e
        on f.facility_uuid = e.facility_uuid
        and f.report_year = e.report_year
    where e.report_year = 2023  -- Latest year
    group by f.naics_code, f.industry_group
),

-- Combine seed factors with actual data
combined as (
    select
        sf.industry_naics_code as naics_code,
        sf.industry_name,
        sf.emission_factor as reference_emission_factor,
        sf.emission_factor_unit,
        sf.source as reference_source,
        
        -- Actual data
        ae.avg_facility_emissions,
        ae.stddev_facility_emissions,
        ae.facility_count,
        ae.total_emissions,
        
        -- Derived group from NAICS
        case
            when left(sf.industry_naics_code, 3) = '327' then 'Cement & Concrete'
            when left(sf.industry_naics_code, 3) = '324' then 'Petroleum Refining'
            when left(sf.industry_naics_code, 3) = '221' then 'Power Generation'
            when left(sf.industry_naics_code, 3) = '325' then 'Chemical Manufacturing'
            when left(sf.industry_naics_code, 3) = '331' then 'Primary Metals'
            else 'Other'
        end as industry_group,
        
        -- Industry rank by emissions
        row_number() over (order by ae.total_emissions desc nulls last) as emission_rank
        
    from seed_factors sf
    left join actual_emissions ae
        on cast(sf.industry_naics_code as string) = ae.naics_code
),

final as (
    select
        naics_code,
        industry_name,
        industry_group,
        reference_emission_factor,
        emission_factor_unit,
        reference_source,
        
        -- Actual performance
        coalesce(avg_facility_emissions, 0) as avg_facility_emissions_mt_co2e,
        coalesce(stddev_facility_emissions, 0) as stddev_facility_emissions,
        coalesce(facility_count, 0) as facility_count,
        coalesce(total_emissions, 0) as total_industry_emissions_mt_co2e,
        
        -- Percentile thresholds for benchmarking
        avg_facility_emissions - (1.5 * stddev_facility_emissions) as low_emitter_threshold,
        avg_facility_emissions + (1.5 * stddev_facility_emissions) as high_emitter_threshold,
        
        emission_rank,
        current_timestamp() as dbt_updated_at
        
    from combined
)

select * from final
