"""
Quick API test script for OpenAQ and EPA data sources.
"""
import requests
import os

# Test OpenAQ API
print("=" * 50)
print("Testing OpenAQ API v3")
print("=" * 50)

api_key = "bdd75aa0d91758afbb2c9880ab3a34954177236d4308a256c6342c8a3791c10d"
headers = {"X-API-Key": api_key}

try:
    response = requests.get(
        "https://api.openaq.org/v3/countries",
        headers=headers,
        timeout=30
    )
    print(f"Status Code: {response.status_code}")
    
    if response.status_code == 200:
        data = response.json()
        countries = data.get("results", [])
        print(f"Countries retrieved: {len(countries)}")
        
        # Find US
        us_data = [c for c in countries if c.get("code") == "US"]
        if us_data:
            print(f"US Data: {us_data[0]}")
        
        print("\nFirst 5 countries:")
        for country in countries[:5]:
            print(f"  - {country.get('name', 'Unknown')} ({country.get('code', 'N/A')})")
    else:
        print(f"Error: {response.text[:200]}")
        
except Exception as e:
    print(f"Error connecting to OpenAQ: {e}")

# Test EPA Data Access
print("\n" + "=" * 50)
print("Testing EPA GHGRP Data Access")
print("=" * 50)

epa_url = "https://www.epa.gov/ghgreporting/data-sets"

try:
    response = requests.get(epa_url, timeout=30)
    print(f"Status Code: {response.status_code}")
    
    if response.status_code == 200:
        print("EPA GHGRP data page accessible")
        # Check for 2023 data links
        if "2023" in response.text:
            print("2023 data links found on page")
        if "data_summary" in response.text.lower():
            print("Data summary files detected")
    else:
        print(f"Error: Could not access EPA page")
        
except Exception as e:
    print(f"Error connecting to EPA: {e}")

# Test World Bank
print("\n" + "=" * 50)
print("Testing World Bank Carbon Pricing Access")
print("=" * 50)

wb_url = "https://carbonpricingdashboard.worldbank.org/"

try:
    response = requests.get(wb_url, timeout=30)
    print(f"Status Code: {response.status_code}")
    
    if response.status_code == 200:
        print("World Bank Carbon Pricing Dashboard accessible")
    else:
        print(f"Note: Dashboard may require JavaScript")
        
except Exception as e:
    print(f"Error: {e}")

print("\n" + "=" * 50)
print("All tests completed!")
print("=" * 50)
