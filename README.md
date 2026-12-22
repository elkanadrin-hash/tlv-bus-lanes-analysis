# Prioritizing Bus Lanes at Tel Aviv Bottlenecks

Where would a new bus lane save the most time and money, and what would it cost?
This project uses Israel's open public transport data to measure bus delays on every road segment in Tel Aviv, put a price on them, and find the segments where repainting an existing lane would pay off fastest.

**Tools:** Python (Pandas, GeoPandas, OSMnx, Shapely, SciPy, Folium), SQL (T-SQL), Tableau
**Context:** Final project, Data Research Analyst & AI program, NAYA College (2026)

## Key results

- **Economic cost of bus delays:** about 6.23 billion NIS a year on segments without a bus lane, compared with 3.40 billion NIS on segments with one.
- **118 candidate segments (45.66 km)** where a lane can be converted with paint and signage only, with no new construction.
- **Speed:** buses on the candidate segments average 11.6 km/h, against a potential free-flow speed of 19.6 km/h (75th percentile).
- **Business case:** estimated cost of 22–25 million NIS, savings of about 55 million NIS a year, and a payback period of 5–6 months.

## Method

1. **Data collection** (`01`): routes, stops, trips and service-performance data pulled from the [data.gov.il](https://data.gov.il/) API with paging, filtered to the Tel Aviv area.
2. **Segments and speeds** (`02`): stop-to-stop segments built from consecutive stops, with speeds from scheduled distance and time, and anomalies removed. Road attributes (number of lanes, existing bus lanes) come from OpenStreetMap via OSMnx and from Tel Aviv municipality data.
3. **Delay and cost** (`sql/bus_delay_dashboard.sql`):
   - Free-flow speed is the highest speed observed on each segment.
   - Delay is the extra travel time compared with free flow.
   - Weekly validations of each line are split evenly across its segments (1/N), because the data records where passengers board but not where they get off.
   - Lost time is valued at about 100 NIS per hour, based on the PRAT national transport appraisal guidelines.
4. **Candidate filter:** average peak-hour speed of 15 km/h or less, at least 2 lanes, and no existing bus lane.
5. **Comparison** (`03`): the 118 candidate segments compared with 2,515 control segments using a t-test, plus maps and dashboard data.

## Limitations

- The comparison between segments with and without bus lanes is observational, not a randomized A/B test, so roads that already have a lane may differ in other ways.
- The data has no alighting records, so passenger load per segment is an even-split assumption.
- The impact on private cars that lose a lane is not modeled.
- The cost of 100 NIS per hour is an assumption. At 60 NIS per hour, the gap between segments without and with bus lanes is still about 33 million NIS a week.

## Repository structure

```
notebooks/
  01_fetch_routes_trips_performance.ipynb  API extraction and filtering
  02_stations_segments_bottlenecks.ipynb   segments, speeds, OSM lanes, bottleneck filter
  03_maps_and_dashboard_data.ipynb         maps and dashboard tables
sql/
  bus_delay_dashboard.sql                  delay, passenger allocation and economic cost (CTEs, window functions)
data/
  tlv_stations_filtered.csv                Tel Aviv area stops (pipe-separated)
  tlv_segments_lanes_pt_final.csv          segments with lane count and bus-lane flag
  Filtered_Bottlenecks_Final_Precise.csv   top bottlenecks with estimated benefit
  treatment_segments_details.csv           candidate segments, with lines and damage
  treatment_segments_summary.csv           candidate segments, summary metrics
  Results.csv                              segment geometry (points) for mapping
maps/
  ab_test_map.html                         interactive map of candidate and control segments (download and open in a browser)
```

Raw API extracts are not included because of their size. They can be pulled again from data.gov.il with notebook `01`.
