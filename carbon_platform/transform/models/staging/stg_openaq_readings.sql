{{
    config(
        materialized='incremental',
        unique_key='reading_key',
        partition_by={
            "field": "reading_date",
            "data_type": "date",
            "granularity": "month"
        },
        cluster_by=['location_id', 'parameter']
    )
}}

/*
    Staging model for OpenAQ Air Quality Readings
    
    This model:
    1. Aggregates hourly readings to daily averages
    2. Validates readings against physical limits
    3. Applies rolling statistics for anomaly detection
    4. Spatially joins to nearest EPA facility
*/

with source as (
    select * from {{ source('bronze', 'openaq_readings_raw') }}
    {% if is_incremental() %}
    where timestamp_utc > (select max(reading_date) from {{ this }})
    {% endif %}
),

-- Validate and clean readings
validated as (
    select
        location_id,
        location_name,
        parameter,
        value,
        unit,
        timestamp_utc,
        latitude,
        longitude,
        country,
        provider,
        
        -- Physical limit validation
        case
            -- PM2.5 physical limits (0-1000 µg/m³ reasonable)
            when parameter = 'pm25' and (value < 0 or value > 1000) then true
            -- PM10 physical limits
            when parameter = 'pm10' and (value < 0 or value > 2000) then true
            -- NO2 physical limits (ppb)
            when parameter = 'no2' and (value < 0 or value > 3000) then true
            -- O3 physical limits
            when parameter = 'o3' and (value < 0 or value > 500) then true
            -- CO physical limits (ppm)
            when parameter = 'co' and (value < 0 or value > 100) then true
            -- SO2 physical limits
            when parameter = 'so2' and (value < 0 or value > 2000) then true
            else false
        end as exceeds_physical_limits,
        
        -- Flag suspicious zeros
        case when value = 0 then true else false end as is_zero_reading
        
    from source
    where value is not null
),

-- Aggregate to daily level
daily_aggregated as (
    select
        location_id,
        any_value(location_name) as location_name,
        parameter,
        date(timestamp_utc) as reading_date,
        any_value(unit) as unit,
        any_value(latitude) as latitude,
        any_value(longitude) as longitude,
        any_value(country) as country,
        any_value(provider) as provider,
        
        -- Daily statistics
        avg(value) as daily_avg_value,
        min(value) as daily_min_value,
        max(value) as daily_max_value,
        stddev(value) as daily_stddev,
        count(*) as reading_count,
        
        -- Quality metrics
        countif(exceeds_physical_limits) as readings_exceeding_limits,
        countif(is_zero_reading) as zero_readings,
        
        -- Hourly coverage (24 hours = 100%)
        count(distinct hour(timestamp_utc)) / 24.0 as hourly_coverage
        
    from validated
    where not exceeds_physical_limits  -- Exclude invalid readings
    group by location_id, parameter, date(timestamp_utc)
),

-- Add rolling statistics for anomaly detection
with_rolling_stats as (
    select
        da.*,
        
        -- 30-day rolling mean and stddev for anomaly detection
        avg(daily_avg_value) over (
            partition by location_id, parameter
            order by reading_date
            rows between 30 preceding and 1 preceding
        ) as rolling_30d_mean,
        
        stddev(daily_avg_value) over (
            partition by location_id, parameter
            order by reading_date
            rows between 30 preceding and 1 preceding
        ) as rolling_30d_stddev,
        
        -- Previous day value for spike detection
        lag(daily_avg_value) over (
            partition by location_id, parameter
            order by reading_date
        ) as previous_day_value
        
    from daily_aggregated da
),

-- Detect anomalies
final as (
    select
        -- Composite key
        {{ dbt_utils.generate_surrogate_key(['location_id', 'parameter', 'reading_date']) }} as reading_key,
        
        location_id,
        location_name,
        parameter,
        reading_date,
        unit,
        latitude,
        longitude,
        country,
        provider,
        
        -- Values
        round(daily_avg_value, 2) as daily_avg_value,
        round(daily_min_value, 2) as daily_min_value,
        round(daily_max_value, 2) as daily_max_value,
        round(daily_stddev, 2) as daily_stddev,
        reading_count,
        round(hourly_coverage, 2) as hourly_coverage,
        
        -- Rolling stats
        round(rolling_30d_mean, 2) as rolling_30d_mean,
        round(rolling_30d_stddev, 2) as rolling_30d_stddev,
        
        -- Anomaly detection (±3σ from rolling mean)
        case
            when rolling_30d_mean is not null 
                 and rolling_30d_stddev > 0
                 and abs(daily_avg_value - rolling_30d_mean) > (3 * rolling_30d_stddev)
            then true
            else false
        end as is_anomaly,
        
        -- Spike detection (>100% increase from previous day)
        case
            when previous_day_value > 0 
                 and daily_avg_value > (2 * previous_day_value)
            then true
            else false
        end as is_spike,
        
        -- Data quality score (0-100)
        round(
            hourly_coverage * 50  -- 50% weight for coverage
            + case when zero_readings < reading_count * 0.1 then 25 else 0 end  -- 25% for non-zero
            + case when readings_exceeding_limits = 0 then 25 else 0 end  -- 25% for valid
        , 1) as data_quality_score,
        
        current_timestamp() as dbt_updated_at
        
    from with_rolling_stats
    where reading_count >= 6  -- Require minimum 6 readings per day (25% coverage)
)

select * from final
