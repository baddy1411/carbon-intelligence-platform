{{
    config(
        materialized='table',
        cluster_by=['facility_uuid', 'state_code']
    )
}}

/*
    Fact Table: Carbon Price Impact
    
    Models financial exposure of facilities to carbon pricing:
    - Cross-references facility locations with carbon pricing regimes
    - Calculates annual carbon cost exposure
    - Compares regulated vs non-regulated facility performance
*/

with facility_emissions as (
    select
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        industry_group,
        report_year,
        total_emissions_mt_co2e,
        total_emissions_mt_co2e_comparable,
        yoy_change_percent,
        emission_trend,
        national_rank,
        state_rank
    from {{ ref('fct_facility_emissions_timeseries') }}
),

carbon_pricing as (
    select
        jurisdiction,
        us_state_code,
        policy_type,
        price_usd_per_ton,
        coverage_percent,
        sectors_covered,
        price_tier
    from {{ ref('stg_carbon_pricing') }}
    where is_us_policy
),

-- Expand RGGI to individual states
rggi_states as (
    select 'CT' as state_code, 'RGGI' as jurisdiction union all
    select 'DE', 'RGGI' union all
    select 'ME', 'RGGI' union all
    select 'MD', 'RGGI' union all
    select 'MA', 'RGGI' union all
    select 'NH', 'RGGI' union all
    select 'NJ', 'RGGI' union all
    select 'NY', 'RGGI' union all
    select 'PA', 'RGGI' union all
    select 'RI', 'RGGI' union all
    select 'VT', 'RGGI' union all
    select 'VA', 'RGGI'
),

-- Map states to carbon pricing
state_pricing as (
    select state_code, 'California' as jurisdiction from carbon_pricing where us_state_code = 'CA'
    union all
    select state_code, 'Washington' as jurisdiction from carbon_pricing where us_state_code = 'WA'
    union all
    select state_code, jurisdiction from rggi_states
),

-- Join facilities with carbon pricing
facilities_with_pricing as (
    select
        fe.*,
        cp.jurisdiction as carbon_pricing_jurisdiction,
        cp.policy_type,
        cp.price_usd_per_ton,
        cp.coverage_percent,
        cp.price_tier,
        cp.sectors_covered,
        
        -- Is this facility subject to carbon pricing?
        case when cp.jurisdiction is not null then true else false end as is_carbon_priced
        
    from facility_emissions fe
    left join state_pricing sp
        on fe.state_code = sp.state_code
    left join carbon_pricing cp
        on sp.jurisdiction = cp.jurisdiction
),

-- Calculate carbon cost exposure
with_costs as (
    select
        *,
        
        -- Annual carbon cost
        case
            when is_carbon_priced then 
                round(total_emissions_mt_co2e * price_usd_per_ton * (coverage_percent / 100), 2)
            else 0
        end as annual_carbon_cost_usd,
        
        -- Cost per MT CO2e
        case
            when is_carbon_priced then price_usd_per_ton * (coverage_percent / 100)
            else 0
        end as effective_carbon_price,
        
        -- Potential future cost (if $50/ton applied everywhere)
        round(total_emissions_mt_co2e * 50, 2) as potential_cost_at_50usd
        
    from facilities_with_pricing
),

-- Compare regulated vs non-regulated performance
performance_comparison as (
    select
        *,
        
        -- Average YoY change for regulated facilities
        avg(case when is_carbon_priced then yoy_change_percent end) over (
            partition by report_year
        ) as avg_regulated_yoy_change,
        
        -- Average YoY change for non-regulated facilities
        avg(case when not is_carbon_priced then yoy_change_percent end) over (
            partition by report_year
        ) as avg_non_regulated_yoy_change,
        
        -- Reduction rate difference
        avg(case when is_carbon_priced then yoy_change_percent end) over (
            partition by report_year
        ) - avg(case when not is_carbon_priced then yoy_change_percent end) over (
            partition by report_year
        ) as regulated_reduction_advantage
        
    from with_costs
),

final as (
    select
        -- Composite key
        {{ dbt_utils.generate_surrogate_key(['facility_uuid', 'report_year']) }} as impact_id,
        
        -- Facility info
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        industry_group,
        report_year,
        
        -- Emissions
        round(total_emissions_mt_co2e, 2) as total_emissions_mt_co2e,
        round(yoy_change_percent, 2) as yoy_change_percent,
        emission_trend,
        national_rank,
        state_rank,
        
        -- Carbon pricing status
        is_carbon_priced,
        carbon_pricing_jurisdiction,
        policy_type,
        price_tier,
        round(price_usd_per_ton, 2) as carbon_price_usd_per_ton,
        round(coverage_percent, 1) as coverage_percent,
        round(effective_carbon_price, 2) as effective_carbon_price,
        
        -- Cost exposure
        annual_carbon_cost_usd,
        potential_cost_at_50usd,
        round(potential_cost_at_50usd - annual_carbon_cost_usd, 2) as additional_exposure_at_50usd,
        
        -- Cost as percentage of hypothetical revenue (rough estimate)
        -- Assuming $1M revenue per 1000 MT CO2e as rough industry average
        round(annual_carbon_cost_usd / nullif(total_emissions_mt_co2e * 1000, 0) * 100, 2) as carbon_cost_pct_revenue_estimate,
        
        -- Performance comparison
        round(avg_regulated_yoy_change, 2) as avg_regulated_yoy_change,
        round(avg_non_regulated_yoy_change, 2) as avg_non_regulated_yoy_change,
        round(regulated_reduction_advantage, 2) as regulated_reduction_advantage,
        
        -- Classification
        case
            when is_carbon_priced and yoy_change_percent < -5 then 'Regulated - Reducing'
            when is_carbon_priced and yoy_change_percent > 5 then 'Regulated - Increasing'
            when is_carbon_priced then 'Regulated - Stable'
            when yoy_change_percent < -5 then 'Unregulated - Reducing'
            when yoy_change_percent > 5 then 'Unregulated - Increasing'
            else 'Unregulated - Stable'
        end as emission_behavior_category,
        
        -- Risk assessment
        case
            when not is_carbon_priced and total_emissions_mt_co2e > 100000 
                 and potential_cost_at_50usd > 5000000 then 'High Risk'
            when not is_carbon_priced and potential_cost_at_50usd > 1000000 then 'Medium Risk'
            when is_carbon_priced then 'Already Regulated'
            else 'Low Risk'
        end as future_carbon_price_risk,
        
        current_timestamp() as dbt_updated_at
        
    from performance_comparison
)

select * from final
