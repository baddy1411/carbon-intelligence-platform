{{
    config(
        materialized='incremental',
        unique_key='emission_id',
        partition_by={
            "field": "report_year",
            "data_type": "int64",
            "range": {
                "start": 2010,
                "end": 2030,
                "interval": 1
            }
        },
        cluster_by=['facility_uuid', 'ghg_category']
    )
}}

/*
    Staging model for EPA GHGRP Emissions
    
    This model:
    1. Normalizes all emission values to metric tons CO2 equivalent (MT CO2e)
    2. Applies EPA methodology crosswalk for year-over-year comparability
    3. Handles unit conversions (short tons → MT, kg → MT)
    4. Tracks methodology version for audit purposes
*/

with source as (
    select * from {{ source('bronze', 'epa_emissions_raw') }}
    {% if is_incremental() %}
    where _ingested_at > (select max(ingested_at) from {{ this }})
    {% endif %}
),

facilities as (
    select facility_uuid, epa_facility_id, report_year
    from {{ ref('stg_epa_facilities') }}
),

-- Crosswalk for methodology adjustments
methodology_crosswalk as (
    select * from {{ ref('epa_methodology_crosswalk') }}
),

-- Unit conversion factors
unit_conversions as (
    select
        'short tons' as from_unit, 'MT' as to_unit, 0.907185 as factor
    union all select 'kg', 'MT', 0.001
    union all select 'MT', 'MT', 1.0
    union all select 'metric tons', 'MT', 1.0
    union all select 'tonnes', 'MT', 1.0
),

-- Clean and standardize emissions data
cleaned as (
    select
        -- Generate unique emission ID
        {{ dbt_utils.generate_surrogate_key(['e.facility_id', 'e.report_year', 'e.ghg_name', 'e.subpart_name']) }} as emission_id,
        
        -- Link to facility
        f.facility_uuid,
        cast(e.facility_id as string) as epa_facility_id,
        
        -- Greenhouse gas info
        trim(upper(e.ghg_name)) as ghg_name,
        
        -- Categorize GHGs
        case
            when upper(e.ghg_name) like '%CO2%' then 'CO2'
            when upper(e.ghg_name) like '%METHANE%' or upper(e.ghg_name) = 'CH4' then 'CH4'
            when upper(e.ghg_name) like '%NITROUS%' or upper(e.ghg_name) = 'N2O' then 'N2O'
            when upper(e.ghg_name) like '%HFC%' then 'HFCs'
            when upper(e.ghg_name) like '%PFC%' then 'PFCs'
            when upper(e.ghg_name) like '%SF6%' then 'SF6'
            else 'Other'
        end as ghg_category,
        
        -- Original values for audit
        cast(e.ghg_quantity as float64) as original_value,
        coalesce(lower(trim(e.ghg_quantity_unit)), 'mt') as original_unit,
        
        -- Subpart info (emission source category)
        trim(e.subpart_name) as subpart_name,
        
        -- Reporting year
        cast(e.report_year as int64) as report_year,
        
        -- Determine methodology version
        case
            when cast(e.report_year as int64) <= {{ var('epa_methodology_v1_end') }} then 'v1'
            when cast(e.report_year as int64) >= {{ var('epa_methodology_v3_start') }} then 'v3'
            else 'v2'
        end as methodology_version,
        
        -- Metadata
        e._ingested_at as ingested_at
        
    from source e
    left join facilities f 
        on cast(e.facility_id as string) = f.epa_facility_id
        and cast(e.report_year as int64) = f.report_year
),

-- Convert units to MT CO2e
with_conversions as (
    select
        c.*,
        
        -- Unit conversion factor
        coalesce(uc.factor, 1.0) as unit_conversion_factor,
        
        -- Get GWP (Global Warming Potential) for non-CO2 gases
        case
            when c.ghg_category = 'CO2' then 1.0
            when c.ghg_category = 'CH4' then 28.0  -- AR5 GWP
            when c.ghg_category = 'N2O' then 265.0  -- AR5 GWP
            when c.ghg_category = 'HFCs' then 1430.0  -- Average HFC GWP
            when c.ghg_category = 'PFCs' then 7390.0  -- Average PFC GWP
            when c.ghg_category = 'SF6' then 23500.0
            else 1.0
        end as gwp_factor
        
    from cleaned c
    left join unit_conversions uc 
        on lower(c.original_unit) = lower(uc.from_unit)
),

-- Apply methodology adjustments for comparability
with_methodology as (
    select
        wc.*,
        
        -- Methodology adjustment factor
        coalesce(mc.adjustment_factor, 1.0) as methodology_adjustment,
        
        -- Calculate normalized emissions
        wc.original_value 
            * wc.unit_conversion_factor 
            * wc.gwp_factor as emission_mt_co2e_raw,
        
        -- Apply methodology adjustment for trend analysis
        wc.original_value 
            * wc.unit_conversion_factor 
            * wc.gwp_factor 
            * coalesce(mc.adjustment_factor, 1.0) as emission_mt_co2e_adjusted
            
    from with_conversions wc
    left join methodology_crosswalk mc
        on wc.ghg_category = mc.ghg_category
        and wc.methodology_version = mc.from_version
),

-- Final output
final as (
    select
        emission_id,
        facility_uuid,
        epa_facility_id,
        ghg_name,
        ghg_category,
        subpart_name,
        report_year,
        
        -- Emission values
        emission_mt_co2e_raw as emission_mt_co2e,
        emission_mt_co2e_adjusted as emission_mt_co2e_comparable,
        
        -- Conversion metadata
        original_value,
        original_unit,
        unit_conversion_factor,
        gwp_factor,
        methodology_version,
        methodology_adjustment,
        
        -- Data quality
        case
            when original_value < 0 then true
            when emission_mt_co2e_raw > 100000000 then true  -- > 100M MT seems wrong
            else false
        end as has_quality_issues,
        
        ingested_at,
        current_timestamp() as dbt_updated_at
        
    from with_methodology
    where original_value is not null
      and original_value > 0
)

select * from final
