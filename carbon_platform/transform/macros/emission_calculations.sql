{% macro calculate_emission_factor(emission_value, industry_naics, year) %}
{#
    Calculate adjusted emission factor for year-over-year comparability.
    
    This macro applies:
    1. Industry-specific emission factors
    2. Methodology version adjustments
    3. Unit normalization to MT CO2e
    
    Args:
        emission_value: Raw emission value
        industry_naics: NAICS code for the industry
        year: Reporting year
    
    Returns:
        Adjusted emission value in MT CO2e
#}

case
    -- Cement industry (NAICS 327310) has specific methodology adjustment
    when left({{ industry_naics }}, 6) = '327310' then
        case
            when {{ year }} <= 2017 then {{ emission_value }} * 1.0
            when {{ year }} between 2018 and 2020 then {{ emission_value }} * 1.082  -- 8.2% inflation factor
            when {{ year }} >= 2021 then {{ emission_value }} * 1.041
            else {{ emission_value }}
        end
    
    -- Petroleum refining (NAICS 324110)
    when left({{ industry_naics }}, 6) = '324110' then
        case
            when {{ year }} <= 2017 then {{ emission_value }} * 1.0
            when {{ year }} >= 2018 then {{ emission_value }} * 1.02
            else {{ emission_value }}
        end
    
    -- Power generation (NAICS 2211xx)
    when left({{ industry_naics }}, 4) = '2211' then
        case
            when {{ year }} <= 2017 then {{ emission_value }} * 1.0
            when {{ year }} >= 2018 then {{ emission_value }} * 1.015
            else {{ emission_value }}
        end
    
    -- Default: no adjustment
    else {{ emission_value }}
end

{% endmacro %}


{% macro unit_to_mt_co2e(value, unit, ghg_type) %}
{#
    Convert emission value to metric tons CO2 equivalent.
    
    Args:
        value: Raw emission value
        unit: Original unit (short tons, kg, MT, etc.)
        ghg_type: Greenhouse gas type for GWP application
    
    Returns:
        Value in MT CO2e
#}

(
    {{ value }}
    
    -- Unit conversion to MT
    * case lower({{ unit }})
        when 'short tons' then 0.907185
        when 'kg' then 0.001
        when 'lbs' then 0.000453592
        when 'mt' then 1.0
        when 'metric tons' then 1.0
        when 'tonnes' then 1.0
        else 1.0
    end
    
    -- GWP factor (AR5 values)
    * case upper({{ ghg_type }})
        when 'CO2' then 1.0
        when 'CARBON DIOXIDE' then 1.0
        when 'CH4' then 28.0
        when 'METHANE' then 28.0
        when 'N2O' then 265.0
        when 'NITROUS OXIDE' then 265.0
        when 'SF6' then 23500.0
        when 'SULFUR HEXAFLUORIDE' then 23500.0
        else 1.0
    end
)

{% endmacro %}


{% macro haversine_distance_km(lat1, lon1, lat2, lon2) %}
{#
    Calculate great-circle distance between two points using Haversine formula.
    
    Args:
        lat1, lon1: First point coordinates
        lat2, lon2: Second point coordinates
    
    Returns:
        Distance in kilometers
#}

6371 * 2 * asin(sqrt(
    power(sin(radians({{ lat2 }} - {{ lat1 }}) / 2), 2) +
    cos(radians({{ lat1 }})) * cos(radians({{ lat2 }})) *
    power(sin(radians({{ lon2 }} - {{ lon1 }}) / 2), 2)
))

{% endmacro %}


{% macro air_quality_category(parameter, value) %}
{#
    Categorize air quality reading based on EPA AQI breakpoints.
    
    Args:
        parameter: Pollutant type (pm25, pm10, no2, etc.)
        value: Measured value
    
    Returns:
        AQI category string
#}

case
    when {{ parameter }} = 'pm25' then
        case
            when {{ value }} <= 12.0 then 'Good'
            when {{ value }} <= 35.4 then 'Moderate'
            when {{ value }} <= 55.4 then 'Unhealthy for Sensitive Groups'
            when {{ value }} <= 150.4 then 'Unhealthy'
            when {{ value }} <= 250.4 then 'Very Unhealthy'
            else 'Hazardous'
        end
    when {{ parameter }} = 'pm10' then
        case
            when {{ value }} <= 54 then 'Good'
            when {{ value }} <= 154 then 'Moderate'
            when {{ value }} <= 254 then 'Unhealthy for Sensitive Groups'
            when {{ value }} <= 354 then 'Unhealthy'
            else 'Very Unhealthy'
        end
    when {{ parameter }} = 'o3' then
        case
            when {{ value }} <= 54 then 'Good'
            when {{ value }} <= 70 then 'Moderate'
            when {{ value }} <= 85 then 'Unhealthy for Sensitive Groups'
            when {{ value }} <= 105 then 'Unhealthy'
            else 'Very Unhealthy'
        end
    when {{ parameter }} = 'no2' then
        case
            when {{ value }} <= 53 then 'Good'
            when {{ value }} <= 100 then 'Moderate'
            when {{ value }} <= 360 then 'Unhealthy for Sensitive Groups'
            else 'Unhealthy'
        end
    else 'Unknown'
end

{% endmacro %}
