{{
    config(
        materialized='table',
        cluster_by=['facility_uuid', 'reading_date']
    )
}}

/*
    Intermediate model: Facility-to-Air Quality Spatial Join
    
    Joins EPA facilities with nearby OpenAQ monitoring stations
    using spatial buffers (10km, 25km, 50km radius).
    
    This enables correlation analysis between emissions and air quality.
*/

with facilities as (
    select
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        latitude,
        longitude,
        industry_group,
        report_year
    from {{ ref('stg_epa_facilities') }}
    where latitude is not null
      and longitude is not null
      and not needs_geocoding
),

air_quality as (
    select
        reading_key,
        location_id,
        location_name,
        parameter,
        reading_date,
        daily_avg_value,
        latitude as aq_latitude,
        longitude as aq_longitude,
        is_anomaly,
        data_quality_score
    from {{ ref('stg_openaq_readings') }}
    where data_quality_score >= 50  -- Minimum quality threshold
),

-- Calculate distances using Haversine formula
-- BigQuery has ST_DISTANCE but we use manual calculation for portability
spatial_join as (
    select
        f.facility_uuid,
        f.epa_facility_id,
        f.facility_name,
        f.state_code,
        f.industry_group,
        f.latitude as facility_lat,
        f.longitude as facility_lon,
        
        aq.location_id as aq_location_id,
        aq.location_name as aq_station_name,
        aq.parameter,
        aq.reading_date,
        aq.daily_avg_value,
        aq.is_anomaly as aq_is_anomaly,
        aq.data_quality_score as aq_quality_score,
        
        -- Haversine distance calculation (km)
        6371 * 2 * asin(sqrt(
            power(sin(radians(aq.aq_latitude - f.latitude) / 2), 2) +
            cos(radians(f.latitude)) * cos(radians(aq.aq_latitude)) *
            power(sin(radians(aq.aq_longitude - f.longitude) / 2), 2)
        )) as distance_km
        
    from facilities f
    cross join air_quality aq
    -- Only join stations within 50km (rough filter)
    where abs(aq.aq_latitude - f.latitude) < 0.5  -- ~55km lat
      and abs(aq.aq_longitude - f.longitude) < 0.7  -- ~55km lon at mid-latitudes
),

-- Filter to stations within buffer distances
with_buffers as (
    select
        *,
        
        -- Buffer categories
        case
            when distance_km <= {{ var('facility_buffer_km_small') }} then 'within_10km'
            when distance_km <= {{ var('facility_buffer_km_medium') }} then 'within_25km'
            when distance_km <= {{ var('facility_buffer_km_large') }} then 'within_50km'
            else 'outside_buffer'
        end as buffer_category,
        
        -- Is the station downwind? (simplified - would need wind data)
        -- For now, just flag closest stations
        row_number() over (
            partition by facility_uuid, reading_date, parameter
            order by distance_km
        ) as station_rank
        
    from spatial_join
    where distance_km <= {{ var('facility_buffer_km_large') }}  -- 50km max
),

final as (
    select
        -- Generate unique key
        {{ dbt_utils.generate_surrogate_key(['facility_uuid', 'aq_location_id', 'reading_date', 'parameter']) }} as join_key,
        
        facility_uuid,
        epa_facility_id,
        facility_name,
        state_code,
        industry_group,
        facility_lat,
        facility_lon,
        
        aq_location_id,
        aq_station_name,
        parameter,
        reading_date,
        daily_avg_value,
        aq_is_anomaly,
        aq_quality_score,
        
        round(distance_km, 2) as distance_km,
        buffer_category,
        station_rank,
        
        -- Flag if this is the closest station
        station_rank = 1 as is_closest_station,
        
        current_timestamp() as dbt_updated_at
        
    from with_buffers
    where station_rank <= 5  -- Keep top 5 closest stations per facility/date/parameter
)

select * from final
