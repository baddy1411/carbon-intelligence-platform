{{
    config(
        materialized='table'
    )
}}

/*
    Dimension: Industries
    
    Industry classification dimension based on NAICS codes
    with emission statistics and regulatory information.
*/

with industry_base as (
    -- Get unique industries from facilities
    select distinct
        naics_code,
        industry_group
    from {{ ref('stg_epa_facilities') }}
    where naics_code is not null
),

-- Industry emission statistics
industry_emissions as (
    select
        f.naics_code,
        count(distinct f.facility_uuid) as facility_count,
        sum(e.total_emissions_mt_co2e) as total_industry_emissions,
        avg(e.total_emissions_mt_co2e) as avg_facility_emissions,
        max(e.total_emissions_mt_co2e) as max_facility_emissions,
        min(e.total_emissions_mt_co2e) as min_facility_emissions,
        stddev(e.total_emissions_mt_co2e) as stddev_emissions
    from {{ ref('stg_epa_facilities') }} f
    inner join {{ ref('fct_facility_emissions_timeseries') }} e
        on f.facility_uuid = e.facility_uuid
    where e.report_year = 2023  -- Latest year
    group by f.naics_code
),

-- Industry emission factors from seed
emission_factors as (
    select
        cast(industry_naics_code as string) as naics_code,
        industry_name as reference_name,
        emission_factor as reference_emission_factor,
        emission_factor_unit,
        source as factor_source
    from {{ ref('industry_emission_factors') }}
),

final as (
    select
        -- Surrogate key
        {{ dbt_utils.generate_surrogate_key(['ib.naics_code']) }} as industry_key,
        
        -- Natural key
        ib.naics_code,
        
        -- NAICS hierarchy
        left(ib.naics_code, 2) as naics_sector,
        left(ib.naics_code, 3) as naics_subsector,
        left(ib.naics_code, 4) as naics_industry_group,
        
        -- Industry names
        ib.industry_group,
        coalesce(ef.reference_name, ib.industry_group) as industry_name,
        
        -- Sector classification
        case left(ib.naics_code, 2)
            when '11' then 'Agriculture, Forestry, Fishing'
            when '21' then 'Mining, Quarrying, Oil & Gas'
            when '22' then 'Utilities'
            when '23' then 'Construction'
            when '31' then 'Manufacturing'
            when '32' then 'Manufacturing'
            when '33' then 'Manufacturing'
            when '42' then 'Wholesale Trade'
            when '44' then 'Retail Trade'
            when '45' then 'Retail Trade'
            when '48' then 'Transportation & Warehousing'
            when '49' then 'Transportation & Warehousing'
            when '51' then 'Information'
            when '52' then 'Finance & Insurance'
            when '53' then 'Real Estate'
            when '54' then 'Professional Services'
            when '55' then 'Management of Companies'
            when '56' then 'Administrative Services'
            when '61' then 'Educational Services'
            when '62' then 'Health Care'
            when '71' then 'Arts & Entertainment'
            when '72' then 'Accommodation & Food Services'
            when '81' then 'Other Services'
            when '92' then 'Public Administration'
            else 'Other'
        end as sector_name,
        
        -- Emission factors
        ef.reference_emission_factor,
        ef.emission_factor_unit,
        ef.factor_source,
        
        -- Industry statistics
        ie.facility_count,
        round(ie.total_industry_emissions, 2) as total_industry_emissions_mt_co2e,
        round(ie.avg_facility_emissions, 2) as avg_facility_emissions_mt_co2e,
        round(ie.max_facility_emissions, 2) as max_facility_emissions_mt_co2e,
        round(ie.stddev_emissions, 2) as stddev_emissions,
        
        -- Industry rank by total emissions
        row_number() over (order by ie.total_industry_emissions desc nulls last) as industry_emission_rank,
        
        -- Share of total emissions
        round(ie.total_industry_emissions / nullif(
            sum(ie.total_industry_emissions) over (), 0
        ) * 100, 2) as pct_of_total_emissions,
        
        -- Industry characteristics
        case
            when ib.industry_group in ('Power Generation', 'Fossil Fuel Electric Power') then 'High Carbon Intensity'
            when ib.industry_group in ('Cement & Concrete', 'Primary Metals') then 'High Carbon Intensity'
            when ib.industry_group in ('Petroleum Refining', 'Chemical Manufacturing') then 'High Carbon Intensity'
            else 'Standard'
        end as carbon_intensity_tier,
        
        -- Regulatory flags
        ib.industry_group in ('Power Generation', 'Fossil Fuel Electric Power') as is_power_sector,
        left(ib.naics_code, 2) = '32' as is_manufacturing,
        left(ib.naics_code, 2) = '21' as is_extraction,
        
        current_timestamp() as dbt_updated_at
        
    from industry_base ib
    left join industry_emissions ie on ib.naics_code = ie.naics_code
    left join emission_factors ef on ib.naics_code = ef.naics_code
)

select * from final
