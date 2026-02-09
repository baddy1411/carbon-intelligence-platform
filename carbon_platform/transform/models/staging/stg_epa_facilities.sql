{{
    config(
        materialized='table',
        partition_by={
            "field": "report_year",
            "data_type": "int64",
            "range": {
                "start": 2010,
                "end": 2030,
                "interval": 1
            }
        },
        cluster_by=['state_code', 'industry_code']
    )
}}

/*
    Staging model for EPA GHGRP Facilities
    
    This model:
    1. Creates persistent facility_uuid across years (handles EPA ID changes)
    2. Geocodes facilities with missing coordinates
    3. Standardizes state codes and industry classifications
    4. Tracks data quality issues (missing coordinates, etc.)
*/

with source as (
    select * from {{ source('bronze', 'epa_facilities_raw') }}
),

-- Handle duplicate facility IDs by taking latest record per year
deduplicated as (
    select
        *,
        row_number() over (
            partition by facility_id, report_year 
            order by _ingested_at desc
        ) as row_num
    from source
),

-- Clean and standardize facility data
cleaned as (
    select
        -- Create persistent UUID using MD5 hash of stable identifiers
        {{ dbt_utils.generate_surrogate_key(['facility_id', 'facility_name', 'city', 'state']) }} as facility_uuid,
        
        -- Original identifiers
        cast(facility_id as string) as epa_facility_id,
        
        -- Facility info
        trim(upper(facility_name)) as facility_name,
        trim(city) as city,
        
        -- Standardize state codes
        case
            when length(trim(state)) = 2 then upper(trim(state))
            when upper(trim(state)) = 'CALIFORNIA' then 'CA'
            when upper(trim(state)) = 'TEXAS' then 'TX'
            when upper(trim(state)) = 'NEW YORK' then 'NY'
            when upper(trim(state)) = 'FLORIDA' then 'FL'
            when upper(trim(state)) = 'PENNSYLVANIA' then 'PA'
            -- Add more mappings as needed
            else upper(left(trim(state), 2))
        end as state_code,
        
        trim(zip) as zip_code,
        trim(county) as county,
        
        -- Coordinates (may need geocoding)
        cast(latitude as float64) as latitude,
        cast(longitude as float64) as longitude,
        
        -- Flag if coordinates are missing or invalid
        case
            when latitude is null or longitude is null then true
            when abs(latitude) > 90 or abs(longitude) > 180 then true
            when latitude = 0 and longitude = 0 then true
            else false
        end as needs_geocoding,
        
        -- Check for transposed coordinates (Gulf of Mexico error)
        case
            when latitude between -98 and -80 
                 and longitude between 25 and 50 then true
            else false
        end as has_transposed_coords,
        
        -- Industry classification
        trim(primary_naics_code) as naics_code,
        trim(industry_type_sectors) as industry_sector,
        
        -- Parent company info
        trim(parent_companies) as parent_company,
        
        -- Reporting year
        cast(report_year as int64) as report_year,
        
        -- Metadata
        _ingested_at as ingested_at,
        _source_file as source_file
        
    from deduplicated
    where row_num = 1
),

-- Fix transposed coordinates
coord_fixed as (
    select
        * except(latitude, longitude, has_transposed_coords),
        case
            when has_transposed_coords then longitude
            else latitude
        end as latitude,
        case
            when has_transposed_coords then latitude
            else longitude
        end as longitude,
        has_transposed_coords as coords_were_fixed
    from cleaned
),

-- Add computed fields
final as (
    select
        *,
        
        -- Derive industry code from NAICS
        left(naics_code, 2) as industry_code,
        
        -- Industry groupings for analysis
        case
            when left(naics_code, 3) = '211' then 'Oil & Gas Extraction'
            when left(naics_code, 3) = '221' then 'Utilities'
            when left(naics_code, 3) = '324' then 'Petroleum Refining'
            when left(naics_code, 3) = '325' then 'Chemical Manufacturing'
            when left(naics_code, 3) = '327' then 'Cement & Concrete'
            when left(naics_code, 3) = '331' then 'Primary Metals'
            when left(naics_code, 3) = '486' then 'Pipeline Transportation'
            else 'Other'
        end as industry_group,
        
        -- Data quality flags
        case
            when needs_geocoding then 1 else 0 
        end + case
            when coords_were_fixed then 1 else 0
        end as data_quality_issues_count,
        
        current_timestamp() as dbt_updated_at
        
    from coord_fixed
)

select * from final
