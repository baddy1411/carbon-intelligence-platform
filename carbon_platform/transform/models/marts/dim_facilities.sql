{{
    config(
        materialized='table'
    )
}}

/*
    Dimension: Facilities
    
    Master facility dimension with current attributes and history.
    Type 2 SCD for tracking facility changes over time.
*/

with facility_history as (
    select
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        city,
        county,
        zip_code,
        address,
        latitude,
        longitude,
        naics_code,
        industry_group,
        parent_company,
        report_year,
        
        -- Row number for latest record
        row_number() over (
            partition by facility_uuid
            order by report_year desc
        ) as rn
        
    from {{ ref('stg_epa_facilities') }}
),

-- Get latest facility attributes
current_attributes as (
    select * from facility_history where rn = 1
),

-- Calculate facility statistics
facility_stats as (
    select
        facility_uuid,
        min(report_year) as first_report_year,
        max(report_year) as latest_report_year,
        count(distinct report_year) as years_reporting
    from {{ ref('stg_epa_facilities') }}
    group by facility_uuid
),

-- Get emission history for classification
emission_history as (
    select
        facility_uuid,
        sum(total_emissions_mt_co2e) as total_lifetime_emissions,
        avg(total_emissions_mt_co2e) as avg_annual_emissions,
        max(total_emissions_mt_co2e) as peak_annual_emissions,
        min(total_emissions_mt_co2e) as lowest_annual_emissions
    from {{ ref('fct_facility_emissions_timeseries') }}
    group by facility_uuid
),

final as (
    select
        -- Surrogate key
        ca.facility_uuid as facility_key,
        
        -- Natural keys
        ca.epa_facility_id,
        ca.facility_uuid,
        
        -- Descriptive attributes
        ca.facility_name,
        ca.parent_company,
        
        -- Location attributes
        ca.address,
        ca.city,
        ca.county,
        ca.state_code,
        ca.zip_code,
        ca.latitude,
        ca.longitude,
        
        -- Geographic classification
        case
            when ca.state_code in ('WA', 'OR', 'CA', 'NV', 'AZ', 'UT', 'CO', 'NM', 'MT', 'ID', 'WY', 'AK', 'HI') then 'West'
            when ca.state_code in ('TX', 'OK', 'AR', 'LA', 'MS', 'AL', 'TN', 'KY', 'WV', 'VA', 'NC', 'SC', 'GA', 'FL') then 'South'
            when ca.state_code in ('ND', 'SD', 'NE', 'KS', 'MN', 'IA', 'MO', 'WI', 'IL', 'IN', 'MI', 'OH') then 'Midwest'
            when ca.state_code in ('ME', 'NH', 'VT', 'MA', 'RI', 'CT', 'NY', 'NJ', 'PA', 'DE', 'MD', 'DC') then 'Northeast'
            else 'Other'
        end as us_region,
        
        -- Industry classification
        ca.naics_code,
        ca.industry_group,
        
        -- Reporting history
        fs.first_report_year,
        fs.latest_report_year,
        fs.years_reporting,
        
        -- Emission metrics
        round(eh.total_lifetime_emissions, 2) as total_lifetime_emissions_mt_co2e,
        round(eh.avg_annual_emissions, 2) as avg_annual_emissions_mt_co2e,
        round(eh.peak_annual_emissions, 2) as peak_annual_emissions_mt_co2e,
        
        -- Facility size classification based on avg emissions
        case
            when eh.avg_annual_emissions >= 1000000 then 'Mega Emitter'
            when eh.avg_annual_emissions >= 100000 then 'Large'
            when eh.avg_annual_emissions >= 10000 then 'Medium'
            else 'Small'
        end as facility_size_category,
        
        -- Carbon pricing status
        case
            when ca.state_code = 'CA' then 'California Cap-and-Trade'
            when ca.state_code = 'WA' then 'Washington CCA'
            when ca.state_code in ('CT', 'DE', 'ME', 'MD', 'MA', 'NH', 'NJ', 'NY', 'PA', 'RI', 'VT', 'VA') then 'RGGI'
            else 'No Carbon Price'
        end as carbon_pricing_regime,
        
        -- Active status
        fs.latest_report_year >= extract(year from current_date()) - 2 as is_active,
        
        current_timestamp() as dbt_updated_at
        
    from current_attributes ca
    left join facility_stats fs on ca.facility_uuid = fs.facility_uuid
    left join emission_history eh on ca.facility_uuid = eh.facility_uuid
)

select * from final
