\set ON_ERROR_STOP on

-- Marketplace product analytics, v1.
-- Data are synthetic. The script assumes that exact duplicates have already
-- been removed into marketplace_clean; source tables remain in marketplace_raw.
-- Eight queries answer the core case: where paid conversion and GMV changed,
-- what segment explains the break, and how large the observed association is.

-- 1. Data-quality register: which issues can affect interpretation?
WITH checks AS (
    SELECT
        'duplicate rows removed from events'::text AS check_name,
        ((SELECT COUNT(*) FROM marketplace_raw.events)
         - (SELECT COUNT(*) FROM marketplace_clean.events))::bigint AS affected_rows,
        'Raw is unchanged; use the clean layer for analysis'::text AS decision
    UNION ALL
    SELECT
        'duplicate rows removed from sessions',
        (SELECT COUNT(*) FROM marketplace_raw.sessions)
        - (SELECT COUNT(*) FROM marketplace_clean.sessions),
        'Raw is unchanged; use the clean layer for analysis'
    UNION ALL
    SELECT
        'listing_view without listing_id',
        COUNT(*),
        'Keep in total activity; exclude from listing-level cuts'
    FROM marketplace_clean.events
    WHERE event_type = 'listing_view' AND listing_id IS NULL
    UNION ALL
    SELECT
        'session_end before session_start',
        COUNT(*),
        'Exclude from duration metrics'
    FROM marketplace_clean.sessions
    WHERE session_end < session_start
    UNION ALL
    SELECT
        'event before session_start',
        COUNT(*),
        'Exclude only from time-to-event metrics'
    FROM marketplace_clean.events e
    JOIN marketplace_clean.sessions s USING (session_id)
    WHERE e.event_timestamp < s.session_start
    UNION ALL
    SELECT
        'event after session_end',
        COUNT(*),
        'Use event_timestamp for sequence; document session_end ambiguity'
    FROM marketplace_clean.events e
    JOIN marketplace_clean.sessions s USING (session_id)
    WHERE e.event_timestamp > s.session_end
    UNION ALL
    SELECT
        'experiment exposure before assignment',
        COUNT(*),
        'Exclude from exposure-based analysis; keep in ITT assignment check'
    FROM marketplace_clean.experiments
    WHERE exposure_at < assigned_at
)
SELECT
    check_name,
    affected_rows,
    CASE WHEN affected_rows = 0 THEN 'passed' ELSE 'issue_found' END AS status,
    decision
FROM checks
ORDER BY affected_rows DESC, check_name;


-- 2. Weekly GMV decomposition: orders, buyers or average order value?
WITH ranked_charges AS (
    SELECT
        p.*,
        ROW_NUMBER() OVER (
            PARTITION BY p.order_id
            ORDER BY p.payment_timestamp, p.payment_attempt, p.payment_id
        ) AS rn
    FROM marketplace_clean.payments p
    WHERE p.transaction_type = 'charge'
      AND p.payment_status = 'success'
), paid_orders AS (
    SELECT
        o.order_id,
        COALESCE(o.user_id, 'guest_order:' || o.order_id) AS buyer_key,
        COALESCE(o.paid_at, c.payment_timestamp) AS paid_at,
        o.items_amount AS gross_gmv
    FROM marketplace_clean.orders o
    JOIN ranked_charges c
      ON c.order_id = o.order_id AND c.rn = 1
), gross_by_week AS (
    SELECT
        DATE_TRUNC('week', paid_at)::date AS week_start,
        COUNT(*) AS paid_orders,
        COUNT(DISTINCT buyer_key) AS buyers,
        SUM(gross_gmv)::numeric(16, 2) AS gross_gmv,
        COUNT(DISTINCT paid_at::date) AS days_observed
    FROM paid_orders
    GROUP BY 1
), refunds_by_week AS (
    -- Net GMV attributes a refund to the week when the refund was processed,
    -- not to the original purchase week.
    SELECT
        DATE_TRUNC('week', payment_timestamp)::date AS week_start,
        SUM(amount)::numeric(16, 2) AS refunds
    FROM marketplace_clean.payments
    WHERE transaction_type = 'refund'
      AND payment_status = 'success'
    GROUP BY 1
), weekly AS (
    SELECT
        g.week_start,
        g.gross_gmv,
        COALESCE(r.refunds, 0)::numeric(16, 2) AS refunds,
        (g.gross_gmv - COALESCE(r.refunds, 0))::numeric(16, 2) AS net_gmv,
        g.paid_orders,
        g.buyers,
        ROUND(g.gross_gmv / NULLIF(g.paid_orders, 0), 2) AS aov,
        g.days_observed
    FROM gross_by_week g
    LEFT JOIN refunds_by_week r USING (week_start)
), with_lags AS (
    SELECT
        w.*,
        LAG(gross_gmv) OVER (ORDER BY week_start) AS previous_gross_gmv,
        LAG(paid_orders) OVER (ORDER BY week_start) AS previous_paid_orders,
        LAG(buyers) OVER (ORDER BY week_start) AS previous_buyers,
        LAG(aov) OVER (ORDER BY week_start) AS previous_aov
    FROM weekly w
)
SELECT
    week_start,
    gross_gmv,
    refunds,
    net_gmv,
    paid_orders,
    buyers,
    aov,
    ROUND(100.0 * (gross_gmv - previous_gross_gmv)
          / NULLIF(previous_gross_gmv, 0), 2) AS gross_gmv_wow_pct,
    ROUND(100.0 * (paid_orders - previous_paid_orders)
          / NULLIF(previous_paid_orders, 0), 2) AS paid_orders_wow_pct,
    ROUND(100.0 * (buyers - previous_buyers)
          / NULLIF(previous_buyers, 0), 2) AS buyers_wow_pct,
    ROUND(100.0 * (aov - previous_aov)
          / NULLIF(previous_aov, 0), 2) AS aov_wow_pct
FROM with_lags
WHERE days_observed = 7
ORDER BY week_start;


-- 3. Event sequence linked by session_id: on which transition did conversion break?
-- Because many events occur after recorded session_end, this is not treated as a
-- fully reliable session-boundary funnel. Ordering relies on event_timestamp.
WITH session_funnel AS (
    SELECT
        s.session_id,
        s.session_start,
        view_step.view_at,
        cart_step.cart_at,
        checkout_step.checkout_at,
        order_step.order_at,
        attempt_step.attempt_at,
        success_step.success_at
    FROM marketplace_clean.sessions s
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS view_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'listing_view'
          AND e.event_timestamp >= s.session_start
    ) view_step ON TRUE
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS cart_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'add_to_cart'
          AND e.event_timestamp >= view_step.view_at
    ) cart_step ON TRUE
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS checkout_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'checkout_started'
          AND e.event_timestamp >= cart_step.cart_at
    ) checkout_step ON TRUE
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS order_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'order_created'
          AND e.event_timestamp >= checkout_step.checkout_at
    ) order_step ON TRUE
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS attempt_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'payment_attempt'
          AND e.event_timestamp >= order_step.order_at
    ) attempt_step ON TRUE
    LEFT JOIN LATERAL (
        SELECT MIN(e.event_timestamp) AS success_at
        FROM marketplace_clean.events e
        WHERE e.session_id = s.session_id
          AND e.event_type = 'payment_success'
          AND e.event_timestamp >= attempt_step.attempt_at
    ) success_step ON TRUE
), counts AS (
    SELECT
        DATE_TRUNC('week', session_start)::date AS week_start,
        COUNT(*) AS sessions,
        COUNT(view_at) AS views,
        COUNT(cart_at) AS carts,
        COUNT(checkout_at) AS checkouts,
        COUNT(order_at) AS orders,
        COUNT(attempt_at) AS payment_attempts,
        COUNT(success_at) AS payment_successes,
        COUNT(DISTINCT session_start::date) AS days_observed
    FROM session_funnel
    GROUP BY 1
), rates AS (
    SELECT
        *,
        ROUND(100.0 * views / NULLIF(sessions, 0), 2) AS session_to_view_pct,
        ROUND(100.0 * carts / NULLIF(views, 0), 2) AS view_to_cart_pct,
        ROUND(100.0 * checkouts / NULLIF(carts, 0), 2) AS cart_to_checkout_pct,
        ROUND(100.0 * orders / NULLIF(checkouts, 0), 2) AS checkout_to_order_pct,
        ROUND(100.0 * payment_successes / NULLIF(payment_attempts, 0), 2)
            AS payment_success_pct,
        ROUND(100.0 * payment_successes / NULLIF(sessions, 0), 2)
            AS paid_conversion_pct
    FROM counts
), changes AS (
    SELECT
        *,
        paid_conversion_pct
          - LAG(paid_conversion_pct) OVER (ORDER BY week_start)
            AS paid_conversion_change_pp,
        payment_success_pct
          - LAG(payment_success_pct) OVER (ORDER BY week_start)
            AS payment_success_change_pp
    FROM rates
)
SELECT *
FROM changes
WHERE days_observed = 7
ORDER BY week_start;


-- 4. Weekly GMV by platform, acquisition channel and product category.
WITH ranked_charges AS (
    SELECT
        p.*,
        ROW_NUMBER() OVER (
            PARTITION BY p.order_id
            ORDER BY p.payment_timestamp, p.payment_attempt, p.payment_id
        ) AS rn
    FROM marketplace_clean.payments p
    WHERE p.transaction_type = 'charge' AND p.payment_status = 'success'
), paid_orders AS (
    SELECT
        o.order_id,
        o.session_id,
        COALESCE(o.paid_at, c.payment_timestamp) AS paid_at,
        o.items_amount AS gross_gmv
    FROM marketplace_clean.orders o
    JOIN ranked_charges c ON c.order_id = o.order_id AND c.rn = 1
), order_dimensions AS (
    SELECT
        p.paid_at,
        p.order_id,
        p.gross_gmv AS segment_gmv,
        'platform'::text AS dimension_name,
        COALESCE(s.platform, 'unknown')::text AS dimension_value
    FROM paid_orders p
    LEFT JOIN marketplace_clean.sessions s USING (session_id)
    UNION ALL
    SELECT
        p.paid_at,
        p.order_id,
        p.gross_gmv,
        'acquisition_channel',
        COALESCE(u.acquisition_channel, 'unknown')
    FROM paid_orders p
    LEFT JOIN marketplace_clean.orders o USING (order_id)
    LEFT JOIN marketplace_clean.users u USING (user_id)
), category_dimensions AS (
    SELECT
        p.paid_at,
        p.order_id,
        oi.item_amount AS segment_gmv,
        'category'::text AS dimension_name,
        COALESCE(l.category, 'unknown')::text AS dimension_value
    FROM paid_orders p
    JOIN marketplace_clean.order_items oi USING (order_id)
    LEFT JOIN marketplace_clean.listings l USING (listing_id)
), aggregated AS (
    SELECT
        DATE_TRUNC('week', paid_at)::date AS week_start,
        dimension_name,
        dimension_value,
        SUM(segment_gmv)::numeric(16, 2) AS gross_gmv,
        COUNT(DISTINCT order_id) AS paid_orders
    FROM (
        SELECT * FROM order_dimensions
        UNION ALL
        SELECT * FROM category_dimensions
    ) d
    GROUP BY 1, 2, 3
), with_changes AS (
    SELECT
        *,
        ROUND(100.0 * gross_gmv
              / NULLIF(SUM(gross_gmv) OVER (
                    PARTITION BY week_start, dimension_name
                ), 0), 2) AS dimension_share_pct,
        gross_gmv - LAG(gross_gmv) OVER (
            PARTITION BY dimension_name, dimension_value
            ORDER BY week_start
        ) AS gross_gmv_delta
    FROM aggregated
)
SELECT *
FROM with_changes
ORDER BY week_start, dimension_name, gross_gmv_delta;


-- 5. App-version adoption: when did a new version appear and gain share?
WITH version_weekly AS (
    SELECT
        DATE_TRUNC('week', session_start)::date AS week_start,
        platform,
        app_version,
        COUNT(*) AS sessions
    FROM marketplace_clean.sessions
    GROUP BY 1, 2, 3
)
SELECT
    week_start,
    platform,
    app_version,
    sessions,
    ROUND(100.0 * sessions
          / SUM(sessions) OVER (PARTITION BY week_start, platform), 2)
        AS share_within_platform_pct
FROM version_weekly
ORDER BY week_start, platform, app_version;


-- 6. Payment success by platform, app version and payment method.
WITH order_outcomes AS (
    SELECT
        DATE_TRUNC('week', p.payment_timestamp)::date AS week_start,
        COALESCE(s.platform, 'unknown') AS platform,
        COALESCE(s.app_version, 'unknown') AS app_version,
        COALESCE(p.payment_method, 'unknown') AS payment_method,
        p.order_id,
        MAX((p.payment_status = 'success')::integer) AS has_success
    FROM marketplace_clean.payments p
    JOIN marketplace_clean.orders o USING (order_id)
    LEFT JOIN marketplace_clean.sessions s ON s.session_id = o.session_id
    WHERE p.transaction_type = 'charge'
    GROUP BY 1, 2, 3, 4, 5
)
SELECT
    week_start,
    platform,
    app_version,
    payment_method,
    COUNT(*) AS attempted_orders,
    SUM(has_success) AS successful_orders,
    ROUND(100.0 * SUM(has_success) / NULLIF(COUNT(*), 0), 2)
        AS payment_success_pct
FROM order_outcomes
WHERE week_start BETWEEN DATE '2025-03-10' AND DATE '2025-04-21'
GROUP BY 1, 2, 3, 4
HAVING COUNT(*) >= 5
ORDER BY week_start, payment_success_pct, attempted_orders DESC;


-- 7. Failure reasons for the diagnosed Android 5.4.0 + bank_card segment.
SELECT
    DATE_TRUNC('week', p.payment_timestamp)::date AS week_start,
    COALESCE(p.failure_reason, 'unknown') AS failure_reason,
    COUNT(*) AS failed_attempts,
    COUNT(DISTINCT p.order_id) AS affected_orders
FROM marketplace_clean.payments p
JOIN marketplace_clean.orders o USING (order_id)
JOIN marketplace_clean.sessions s ON s.session_id = o.session_id
WHERE p.transaction_type = 'charge'
  AND p.payment_status = 'failed'
  AND p.payment_method = 'bank_card'
  AND s.platform = 'android'
  AND s.app_version = '5.4.0'
  AND p.payment_timestamp::date BETWEEN DATE '2025-03-10' AND DATE '2025-04-27'
GROUP BY 1, 2
ORDER BY week_start, failed_attempts DESC;


-- 8. Descriptive scale estimate, not a causal effect and not an A/B result.
-- Benchmark: other Android versions using bank_card in the same period.
WITH order_outcomes AS (
    SELECT
        o.order_id,
        o.items_amount,
        s.app_version,
        MAX((p.payment_status = 'success')::integer) AS has_success
    FROM marketplace_clean.payments p
    JOIN marketplace_clean.orders o USING (order_id)
    JOIN marketplace_clean.sessions s ON s.session_id = o.session_id
    WHERE p.transaction_type = 'charge'
      AND p.payment_method = 'bank_card'
      AND s.platform = 'android'
      AND p.payment_timestamp::date BETWEEN DATE '2025-03-17' AND DATE '2025-04-27'
    GROUP BY o.order_id, o.items_amount, s.app_version
), rates AS (
    SELECT
        AVG(has_success::numeric) FILTER (WHERE app_version = '5.4.0') AS target_rate,
        AVG(has_success::numeric) FILTER (WHERE app_version <> '5.4.0') AS benchmark_rate,
        COUNT(*) FILTER (WHERE app_version = '5.4.0') AS target_attempted_orders,
        AVG(items_amount) FILTER (WHERE app_version = '5.4.0') AS target_aov
    FROM order_outcomes
)
SELECT
    ROUND(100.0 * target_rate, 2) AS target_success_rate_pct,
    ROUND(100.0 * benchmark_rate, 2) AS benchmark_success_rate_pct,
    target_attempted_orders,
    ROUND(target_attempted_orders * (benchmark_rate - target_rate), 1)
        AS estimated_lost_orders,
    ROUND(target_aov, 2) AS target_aov,
    ROUND(target_attempted_orders * (benchmark_rate - target_rate) * target_aov, 2)
        AS estimated_lost_gmv
FROM rates;
