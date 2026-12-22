DROP TABLE IF EXISTS tbl_Dashboard_Summary;

-- 1. מציאת התחנה הבאה במסלול עבור כל תחנה
WITH MetricsWithNextStop AS (
    SELECT 
        m.*,
        LEAD(m.StopCode) OVER (
            PARTITION BY m.unique_line, m.day_time 
            ORDER BY m.StopSequence
        ) AS next_stop_code
    FROM tlv_filtered_metrics_final m
),

-- 2. חיבור לטבלת הנת"צ, הגדרת מזהה מקטע וחישוב נסיעות שבועיות בפועל
CalculatedSegments AS (
    SELECT 
        sub.*,
        CAST(sub.StopCode AS VARCHAR(50)) + '_' + CAST(sub.next_stop_code AS VARCHAR(50)) + '.0' AS calculated_segment_id,
        CASE 
            WHEN s.is_pt_lane = 'True' OR s.is_pt_lane = '1' THEN 1 
            ELSE 0 
        END AS is_pt_lane_int,
        s.num_lanes,
        sub.dist_to_next_stop AS segment_dist,
        ISNULL(sub.number_of_rishui_trips_in_one_week, 0) * (1.0 - (ISNULL(sub.e_bitzua_percentage, 0) / 100.0)) AS actual_weekly_trips
    FROM MetricsWithNextStop sub
    INNER JOIN tlv_segments_lanes_pt_final s 
        ON CAST(sub.StopCode AS VARCHAR(50)) + '_' + CAST(sub.next_stop_code AS VARCHAR(50)) + '.0' = s.segment_id
    WHERE sub.next_stop_code IS NOT NULL
      AND sub.StopCode <> sub.next_stop_code
),

-- 3. חישוב מהירות זרימה חופשית מרבית לכל מקטע
MaxSegmentSpeed AS (
    SELECT 
        calculated_segment_id,
        MAX(speed_to_next_stop) AS free_flow_speed
    FROM CalculatedSegments
    GROUP BY calculated_segment_id
),

-- 4. חישוב זמן העיכוב הבודד בדקות עם הגנת רצפת מהירות (1 קמ"ש)
JoinedData AS (
    SELECT 
        c.*,
        m.free_flow_speed,
        CASE 
            WHEN m.free_flow_speed > c.speed_to_next_stop THEN m.free_flow_speed - c.speed_to_next_stop 
            ELSE 0 
        END AS speed_deficit,
        CASE 
            WHEN m.free_flow_speed > c.speed_to_next_stop AND ISNULL(c.speed_to_next_stop, 0) > 0 
            THEN (c.segment_dist / (CASE WHEN ISNULL(c.speed_to_next_stop, 0) < 1.0 THEN 1.0 ELSE c.speed_to_next_stop END * (1000.0 / 60.0))) 
               - (c.segment_dist / (CASE WHEN ISNULL(m.free_flow_speed, 0) < 1.0 THEN 1.0 ELSE m.free_flow_speed END * (1000.0 / 60.0))) 
            ELSE 0 
        END AS calculated_delay_time,
        st_start.Lat AS start_lat,
        st_start.Long AS start_lon,
        st_end.Lat AS end_lat,
        st_end.Long AS end_lon
    FROM CalculatedSegments c
    INNER JOIN MaxSegmentSpeed m ON c.calculated_segment_id = m.calculated_segment_id
    LEFT JOIN tlv_stations_filtered st_start ON c.StopCode = st_start.StationId
    LEFT JOIN tlv_stations_filtered st_end ON c.next_stop_code = st_end.StationId
),

-- 5. חלוקת התיקופים והאי-ביצוע באופן יחסי בין כל מקטעי הקו (1/N)
RouteSegmentBase AS (
    SELECT 
        j.*,
        COUNT(*) OVER (PARTITION BY j.unique_line, j.day_time) AS total_segments_in_route,
        -- נוסעים מיוחסים למקטע בודד
        CAST(ISNULL(j.tikufim_in_one_week, 0) AS FLOAT) / NULLIF(COUNT(*) OVER (PARTITION BY j.unique_line, j.day_time), 0) AS base_weekly_segment_passengers,
        -- נסיעות מבוטלות מיוחסות למקטע בודד
        (ISNULL(j.number_of_rishui_trips_in_one_week, 0) * (ISNULL(j.e_bitzua_percentage, 0) / 100.0)) 
            / NULLIF(COUNT(*) OVER (PARTITION BY j.unique_line, j.day_time), 0) AS segment_cancelled_trips
    FROM JoinedData j
),

-- 6. סכום מצטבר של נוסעים שבועיים לאורך תחנות הקו
CumulativeRouteData AS (
    SELECT 
        r.*,
        SUM(r.base_weekly_segment_passengers) OVER (
            PARTITION BY r.unique_line, r.day_time 
            ORDER BY r.StopSequence 
            ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
        ) AS cumulative_weekly_passengers
    FROM RouteSegmentBase r
),

-- 7. אגרגציה ברמת קו-מקטע (מניעת כפילות תצפיות ב-day_time)
LineSegmentAggregated AS (
    SELECT 
        calculated_segment_id,
        day_time,
        unique_line,
        MAX(RouteShortName) AS RouteShortName,
        MAX(is_pt_lane_int) AS is_pt_lane_int,
        MAX(num_lanes) AS num_lanes,
        MAX(segment_dist) AS segment_dist,
        AVG(speed_to_next_stop) AS avg_speed_to_next_stop,
        MAX(free_flow_speed) AS free_flow_speed,
        AVG(speed_deficit) AS avg_speed_deficit,
        AVG(calculated_delay_time) AS avg_delay_time,
        AVG(prop_in_time) AS avg_prop_in_time,
        AVG(bakara_late_departure_percentage) AS avg_late_departure_pct,
        AVG(cumulative_weekly_passengers) AS avg_cumulative_weekly_passengers,
        AVG(base_weekly_segment_passengers) AS avg_base_weekly_segment_passengers,
        AVG(segment_cancelled_trips) AS avg_segment_cancelled_trips,
        AVG(e_bitzua_percentage) AS avg_e_bitzua_percentage,
        MAX(start_lat) AS start_lat,
        MAX(start_lon) AS start_lon,
        MAX(end_lat) AS end_lat,
        MAX(end_lon) AS end_lon
    FROM CumulativeRouteData
    GROUP BY calculated_segment_id, day_time, unique_line
),

-- 8. חישוב נפרד לכל רכיב נזק ברמת קו-מקטע
LineSegmentDamage AS (
    SELECT 
        l.*,
        -- נזק עיכוב פיזי במקטע (נוסעים מצטברים במקטע לקו X שעות עיכוב X 100 ש"ח)
        (ISNULL(l.avg_cumulative_weekly_passengers, 0) * (l.avg_delay_time / 60.0) * 100.0) AS segment_delay_damage_nis,
        
        -- נזק אי-ביצוע יחסי למקטע (נוסעי הקו במקטע X אחוז אי-ביצוע X 5/60 שעות עיכוב X 100 ש"ח)
        (ISNULL(l.avg_base_weekly_segment_passengers, 0) * (ISNULL(l.avg_e_bitzua_percentage, 0) / 100.0) * (5.0 / 60.0) * 100.0) AS segment_allocated_cancellation_damage_nis
    FROM LineSegmentAggregated l
),

-- 9. יצירת רשימת הקווים שעוברים בכל מקטע
UniqueLinesRaw AS (
    SELECT DISTINCT 
        calculated_segment_id,
        day_time,
        RouteShortName
    FROM LineSegmentDamage
    WHERE RouteShortName IS NOT NULL
),

UniqueLinesCTE AS (
    SELECT 
        calculated_segment_id,
        day_time,
        STRING_AGG(CAST(RouteShortName AS VARCHAR(10)), ', ') WITHIN GROUP (ORDER BY RouteShortName) AS passing_lines
    FROM UniqueLinesRaw
    GROUP BY calculated_segment_id, day_time
),

-- 10. אגרגציה סופית ברמת מקטע וחלון זמן לדשבורד
AggregatedMetrics AS (
    SELECT 
        calculated_segment_id AS segment_id,
        MAX(is_pt_lane_int) AS is_pt_lane,
        MAX(num_lanes) AS num_lanes,
        MAX(segment_dist) AS dist_to_next_stop,
        day_time,
        AVG(avg_speed_to_next_stop) AS avg_speed,
        MAX(free_flow_speed) AS free_flow_speed,
        AVG(avg_speed_deficit) AS avg_speed_deficit,
        AVG(avg_prop_in_time) AS avg_prop_in_time,
        AVG(avg_late_departure_pct) AS avg_late_departure_pct,
        SUM(avg_cumulative_weekly_passengers) AS total_weekly_passengers,
        AVG(avg_delay_time) AS avg_delay_time,
        SUM(avg_segment_cancelled_trips) AS total_cancelled_trips,
        
        -- עמודה 1: נזק העיכוב הפיזי במקטע בלבד (עבור תעדוף תשתיות וסלילת נת"צ)
        SUM(segment_delay_damage_nis) AS segment_delay_damage_nis,
        
        -- עמודה 2: נזק אי-הביצוע היחסי (Proxy) של הקווים במקטע
        SUM(segment_allocated_cancellation_damage_nis) AS segment_allocated_cancellation_damage_nis,
        
        -- עמודה 3: נזק כלכלי כולל - שילוב העיכובים והאי-ביצוע (עבור השוואת ROI והשפעה כוללת)
        SUM(segment_delay_damage_nis + segment_allocated_cancellation_damage_nis) AS total_economic_damage_nis,
        
        MAX(start_lat) AS start_lat,
        MAX(start_lon) AS start_lon,
        MAX(end_lat) AS end_lat,
        MAX(end_lon) AS end_lon
    FROM LineSegmentDamage
    GROUP BY calculated_segment_id, day_time
)

-- 11. שמירה בטבלה הפיזית
SELECT 
    a.*,
    u.passing_lines
INTO tbl_Dashboard_Summary
FROM AggregatedMetrics a
LEFT JOIN UniqueLinesCTE u ON a.segment_id = u.calculated_segment_id AND a.day_time = u.day_time;

-- 12. אינדקס ראשי לביצועי שליפה מהירים בדשבורד
CREATE CLUSTERED INDEX IX_Dashboard_Summary ON tbl_Dashboard_Summary(segment_id, day_time);