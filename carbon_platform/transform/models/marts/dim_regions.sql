{{
    config(
        materialized='table'
    )
}}

/*
    Dimension: Regions
    
    Geographic region dimension with state-level attributes,
    carbon pricing information, and emission statistics.
*/

with state_base as (
    -- Get unique states from facilities
    select distinct state_code
    from {{ ref('stg_epa_facilities') }}
    where state_code is not null
),

-- State emission statistics
state_emissions as (
    select
        f.state_code,
        count(distinct f.facility_uuid) as facility_count,
        sum(e.total_emissions_mt_co2e) as total_state_emissions,
        avg(e.total_emissions_mt_co2e) as avg_facility_emissions,
        max(e.total_emissions_mt_co2e) as max_facility_emissions
    from {{ ref('stg_epa_facilities') }} f
    inner join {{ ref('fct_facility_emissions_timeseries') }} e
        on f.facility_uuid = e.facility_uuid
    where e.report_year = 2023  -- Latest year
    group by f.state_code
),

-- Carbon pricing by state
carbon_pricing as (
    select distinct
        us_state_code,
        jurisdiction,
        policy_type,
        price_usd_per_ton,
        price_tier
    from {{ ref('stg_carbon_pricing') }}
    where us_state_code is not null
),

-- State names and regions
state_reference as (
    select 'AL' as state_code, 'Alabama' as state_name, 'South' as region, 'East South Central' as division union all
    select 'AK', 'Alaska', 'West', 'Pacific' union all
    select 'AZ', 'Arizona', 'West', 'Mountain' union all
    select 'AR', 'Arkansas', 'South', 'West South Central' union all
    select 'CA', 'California', 'West', 'Pacific' union all
    select 'CO', 'Colorado', 'West', 'Mountain' union all
    select 'CT', 'Connecticut', 'Northeast', 'New England' union all
    select 'DE', 'Delaware', 'Northeast', 'Middle Atlantic' union all
    select 'FL', 'Florida', 'South', 'South Atlantic' union all
    select 'GA', 'Georgia', 'South', 'South Atlantic' union all
    select 'HI', 'Hawaii', 'West', 'Pacific' union all
    select 'ID', 'Idaho', 'West', 'Mountain' union all
    select 'IL', 'Illinois', 'Midwest', 'East North Central' union all
    select 'IN', 'Indiana', 'Midwest', 'East North Central' union all
    select 'IA', 'Iowa', 'Midwest', 'West North Central' union all
    select 'KS', 'Kansas', 'Midwest', 'West North Central' union all
    select 'KY', 'Kentucky', 'South', 'East South Central' union all
    select 'LA', 'Louisiana', 'South', 'West South Central' union all
    select 'ME', 'Maine', 'Northeast', 'New England' union all
    select 'MD', 'Maryland', 'Northeast', 'Middle Atlantic' union all
    select 'MA', 'Massachusetts', 'Northeast', 'New England' union all
    select 'MI', 'Michigan', 'Midwest', 'East North Central' union all
    select 'MN', 'Minnesota', 'Midwest', 'West North Central' union all
    select 'MS', 'Mississippi', 'South', 'East South Central' union all
    select 'MO', 'Missouri', 'Midwest', 'West North Central' union all
    select 'MT', 'Montana', 'West', 'Mountain' union all
    select 'NE', 'Nebraska', 'Midwest', 'West North Central' union all
    select 'NV', 'Nevada', 'West', 'Mountain' union all
    select 'NH', 'New Hampshire', 'Northeast', 'New England' union all
    select 'NJ', 'New Jersey', 'Northeast', 'Middle Atlantic' union all
    select 'NM', 'New Mexico', 'West', 'Mountain' union all
    select 'NY', 'New York', 'Northeast', 'Middle Atlantic' union all
    select 'NC', 'North Carolina', 'South', 'South Atlantic' union all
    select 'ND', 'North Dakota', 'Midwest', 'West North Central' union all
    select 'OH', 'Ohio', 'Midwest', 'East North Central' union all
    select 'OK', 'Oklahoma', 'South', 'West South Central' union all
    select 'OR', 'Oregon', 'West', 'Pacific' union all
    select 'PA', 'Pennsylvania', 'Northeast', 'Middle Atlantic' union all
    select 'RI', 'Rhode Island', 'Northeast', 'New England' union all
    select 'SC', 'South Carolina', 'South', 'South Atlantic' union all
    select 'SD', 'South Dakota', 'Midwest', 'West North Central' union all
    select 'TN', 'Tennessee', 'South', 'East South Central' union all
    select 'TX', 'Texas', 'South', 'West South Central' union all
    select 'UT', 'Utah', 'West', 'Mountain' union all
    select 'VT', 'Vermont', 'Northeast', 'New England' union all
    select 'VA', 'Virginia', 'South', 'South Atlantic' union all
    select 'WA', 'Washington', 'West', 'Pacific' union all
    select 'WV', 'West Virginia', 'South', 'South Atlantic' union all
    select 'WI', 'Wisconsin', 'Midwest', 'East North Central' union all
    select 'WY', 'Wyoming', 'West', 'Mountain' union all
    select 'DC', 'District of Columbia', 'Northeast', 'Middle Atlantic' union all
    select 'PR', 'Puerto Rico', 'Other', 'Caribbean' union all
    select 'VI', 'Virgin Islands', 'Other', 'Caribbean' union all
    select 'GU', 'Guam', 'Other', 'Pacific Islands' union all
    select 'AS', 'American Samoa', 'Other', 'Pacific Islands' union all
    select 'MP', 'Northern Mariana Islands', 'Other', 'Pacific Islands'
),

final as (
    select
        -- Surrogate key
        {{ dbt_utils.generate_surrogate_key(['sb.state_code']) }} as region_key,
        
        -- Natural key
        sb.state_code,
        
        -- State attributes
        sr.state_name,
        sr.region as us_region,
        sr.division as census_division,
        
        -- Carbon pricing
        case when cp.jurisdiction is not null then true else false end as has_carbon_pricing,
        cp.jurisdiction as carbon_pricing_program,
        cp.policy_type as carbon_policy_type,
        coalesce(cp.price_usd_per_ton, 0) as carbon_price_usd_per_ton,
        cp.price_tier,
        
        -- RGGI membership
        sb.state_code in ('CT', 'DE', 'ME', 'MD', 'MA', 'NH', 'NJ', 'NY', 'PA', 'RI', 'VT', 'VA') as is_rggi_member,
        
        -- State statistics
        se.facility_count,
        round(se.total_state_emissions, 2) as total_state_emissions_mt_co2e,
        round(se.avg_facility_emissions, 2) as avg_facility_emissions_mt_co2e,
        round(se.max_facility_emissions, 2) as max_facility_emissions_mt_co2e,
        
        -- State emission rank
        row_number() over (order by se.total_state_emissions desc nulls last) as state_emission_rank,
        
        -- Share of national emissions
        round(se.total_state_emissions / nullif(
            sum(se.total_state_emissions) over (), 0
        ) * 100, 2) as pct_of_national_emissions,
        
        -- Climate policy leaders
        sb.state_code in ('CA', 'NY', 'WA', 'OR', 'MA', 'CT', 'NJ', 'MD', 'VT') as is_climate_leader_state,
        
        -- Energy mix flags (simplified)
        sb.state_code in ('TX', 'ND', 'OK', 'LA', 'WY', 'NM', 'CO') as is_fossil_fuel_producer,
        sb.state_code in ('CA', 'WA', 'OR', 'VT', 'ME', 'SD') as has_high_renewable_share,
        
        current_timestamp() as dbt_updated_at
        
    from state_base sb
    left join state_reference sr on sb.state_code = sr.state_code
    left join state_emissions se on sb.state_code = se.state_code
    left join carbon_pricing cp on sb.state_code = cp.us_state_code
)

select * from final
