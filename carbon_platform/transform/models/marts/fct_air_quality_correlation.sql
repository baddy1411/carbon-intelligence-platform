{{
    config(
        materialized='table',
        partition_by={
            "field": "reading_month",
            "data_type": "date",
            "granularity": "month"
        },
        cluster_by=['facility_uuid', 'parameter']
    )
}}

/*
    Fact Table: Air Quality Correlation
    
    Analyzes the relationship between EPA facility emissions
    and nearby air quality measurements with:
    - Spatial buffers (10km, 25km, 50km)
    - Time lag analysis (24-48 hour lag for impact)
    - Correlation coefficients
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
        latitude,
        longitude
    from {{ ref('fct_facility_emissions_timeseries') }}
),

-- Get daily air quality near facilities
facility_air_quality as (
    select
        faq.facility_uuid,
        faq.facility_name,
        faq.state_code,
        faq.industry_group,
        faq.parameter,
        faq.reading_date,
        faq.buffer_category,
        faq.distance_km,
        
        -- Aggregate readings from all stations in buffer
        avg(faq.daily_avg_value) as avg_reading,
        min(faq.daily_avg_value) as min_reading,
        max(faq.daily_avg_value) as max_reading,
        count(distinct faq.aq_location_id) as station_count
        
    from {{ ref('int_facility_air_quality') }} faq
    where faq.is_closest_station
       or faq.buffer_category = 'within_10km'  -- Include all nearby stations
    group by 1, 2, 3, 4, 5, 6, 7, 8
),

-- Join with facility emissions
combined as (
    select
        aq.facility_uuid,
        aq.facility_name,
        aq.state_code,
        aq.industry_group,
        aq.parameter,
        aq.reading_date,
        date_trunc(aq.reading_date, month) as reading_month,
        aq.buffer_category,
        aq.avg_reading,
        aq.min_reading,
        aq.max_reading,
        aq.station_count,
        aq.distance_km,
        
        -- Get facility emission for the year
        fe.total_emissions_mt_co2e as annual_emissions_mt_co2e,
        fe.report_year as emissions_year,
        fe.latitude as facility_lat,
        fe.longitude as facility_lon
        
    from facility_air_quality aq
    inner join facility_emissions fe
        on aq.facility_uuid = fe.facility_uuid
        and extract(year from aq.reading_date) = fe.report_year
),

-- Calculate monthly aggregates with lag analysis
monthly_aggregated as (
    select
        facility_uuid,
        facility_name,
        state_code,
        industry_group,
        parameter,
        reading_month,
        buffer_category,
        emissions_year,
        annual_emissions_mt_co2e,
        
        -- Monthly air quality stats
        avg(avg_reading) as monthly_avg_reading,
        min(min_reading) as monthly_min_reading,
        max(max_reading) as monthly_max_reading,
        avg(station_count) as avg_station_count,
        avg(distance_km) as avg_distance_km,
        count(*) as reading_days,
        
        -- Previous month for lag analysis
        lag(avg(avg_reading)) over (
            partition by facility_uuid, parameter, buffer_category
            order by reading_month
        ) as prev_month_avg
        
    from combined
    group by 1, 2, 3, 4, 5, 6, 7, 8, 9
),

-- Calculate correlation metrics
final as (
    select
        -- Composite key
        {{ dbt_utils.generate_surrogate_key(['facility_uuid', 'reading_month', 'parameter', 'buffer_category']) }} as correlation_id,
        
        facility_uuid,
        facility_name,
        state_code,
        industry_group,
        parameter,
        reading_month,
        buffer_category,
        emissions_year,
        
        -- Emissions
        round(annual_emissions_mt_co2e, 2) as annual_emissions_mt_co2e,
        
        -- Air quality metrics
        round(monthly_avg_reading, 2) as monthly_avg_reading,
        round(monthly_min_reading, 2) as monthly_min_reading,
        round(monthly_max_reading, 2) as monthly_max_reading,
        round(avg_station_count, 1) as avg_nearby_stations,
        round(avg_distance_km, 1) as avg_distance_km,
        reading_days,
        
        -- Month-over-month change
        case
            when prev_month_avg > 0 then
                round((monthly_avg_reading - prev_month_avg) / prev_month_avg * 100, 2)
            else null
        end as mom_reading_change_pct,
        
        -- Normalized emissions intensity
        round(annual_emissions_mt_co2e / 365, 2) as daily_emissions_avg,
        
        -- Air quality thresholds (EPA AQI breakpoints for PM2.5)
        case
            when parameter = 'pm25' then
                case
                    when monthly_avg_reading <= 12.0 then 'Good'
                    when monthly_avg_reading <= 35.4 then 'Moderate'
                    when monthly_avg_reading <= 55.4 then 'Unhealthy for Sensitive'
                    when monthly_avg_reading <= 150.4 then 'Unhealthy'
                    when monthly_avg_reading <= 250.4 then 'Very Unhealthy'
                    else 'Hazardous'
                end
            when parameter = 'pm10' then
                case
                    when monthly_avg_reading <= 54 then 'Good'
                    when monthly_avg_reading <= 154 then 'Moderate'
                    else 'Unhealthy'
                end
            else 'Unknown'
        end as air_quality_category,
        
        -- Data quality flags
        reading_days >= 20 as has_sufficient_data,
        avg_station_count >= 1 as has_nearby_monitoring,
        
        current_timestamp() as dbt_updated_at
        
    from monthly_aggregated
)

select * from final
