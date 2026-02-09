{{
    config(
        materialized='table'
    )
}}

/*
    Staging model for World Bank Carbon Pricing Data
    
    This model:
    1. Standardizes carbon pricing policy information
    2. Provides lookup for facilities by jurisdiction
    3. Tracks historical price changes
*/

with source as (
    select * from {{ source('bronze', 'carbon_pricing_raw') }}
),

cleaned as (
    select
        trim(jurisdiction) as jurisdiction,
        trim(country) as country,
        trim(policy_type) as policy_type,
        cast(coverage_percent as float64) as coverage_percent,
        cast(price_usd_per_ton as float64) as price_usd_per_ton,
        date(effective_date) as effective_date,
        trim(status) as status,
        trim(sectors_covered) as sectors_covered,
        date(last_updated) as last_updated
    from source
),

-- Extract US state mappings
with_state_mapping as (
    select
        c.*,
        
        -- Map jurisdiction to US states where applicable
        case
            when jurisdiction = 'California' then 'CA'
            when jurisdiction = 'Washington' then 'WA'
            when jurisdiction like '%RGGI%' then 'RGGI'
            else null
        end as us_state_code,
        
        -- Is this a US policy?
        country = 'United States' as is_us_policy,
        
        -- Policy effectiveness rank (for multi-policy jurisdictions)
        row_number() over (
            partition by jurisdiction 
            order by effective_date desc
        ) as policy_rank
        
    from cleaned c
),

-- RGGI state expansion
rggi_states as (
    select 'CT' as state_code union all
    select 'DE' union all
    select 'ME' union all
    select 'MD' union all
    select 'MA' union all
    select 'NH' union all
    select 'NJ' union all
    select 'NY' union all
    select 'PA' union all
    select 'RI' union all
    select 'VT' union all
    select 'VA'
),

-- Create lookup table for all US states with carbon pricing
us_state_lookup as (
    -- California
    select 'CA' as state_code, 'California' as jurisdiction
    union all
    -- Washington
    select 'WA', 'Washington'
    union all
    -- RGGI states
    select rs.state_code, 'RGGI (Regional Greenhouse Gas Initiative)'
    from rggi_states rs
),

final as (
    select
        -- Generate unique key
        {{ dbt_utils.generate_surrogate_key(['jurisdiction', 'effective_date']) }} as pricing_id,
        
        jurisdiction,
        country,
        policy_type,
        coverage_percent,
        price_usd_per_ton,
        effective_date,
        status,
        sectors_covered,
        us_state_code,
        is_us_policy,
        
        -- Annual cost calculation helper (per 1000 MT CO2e)
        price_usd_per_ton * 1000 as cost_per_1000_mt,
        
        -- Classification
        case
            when price_usd_per_ton >= 50 then 'High'
            when price_usd_per_ton >= 20 then 'Medium'
            else 'Low'
        end as price_tier,
        
        last_updated,
        current_timestamp() as dbt_updated_at
        
    from with_state_mapping
    where policy_rank = 1  -- Only latest policy per jurisdiction
      and status = 'Implemented'  -- Only active policies
)

select * from final
