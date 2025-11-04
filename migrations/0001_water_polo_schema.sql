BEGIN;

-- Core requirements and schema ------------------------------------------------
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE SCHEMA IF NOT EXISTS water_polo;

SET search_path = water_polo, public;

-- Enumerations
CREATE TYPE IF NOT EXISTS water_polo.gender_enum AS ENUM
    ('male', 'female', 'non_binary', 'unspecified');

CREATE TYPE IF NOT EXISTS water_polo.metric_unit_enum AS ENUM
    ('milliseconds', 'seconds', 'count', 'meters');

CREATE TYPE IF NOT EXISTS water_polo.user_role_enum AS ENUM
    ('parent', 'child', 'coach', 'admin');

CREATE TYPE IF NOT EXISTS water_polo.guardian_relationship_enum AS ENUM
    ('mother', 'father', 'parent', 'guardian', 'sibling', 'relative', 'other');

-- Base tables -----------------------------------------------------------------
CREATE TABLE IF NOT EXISTS water_polo.tenants (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name text NOT NULL,
    slug text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE (slug)
);

CREATE TABLE IF NOT EXISTS water_polo.users (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES water_polo.tenants(id) ON DELETE CASCADE,
    email text NOT NULL,
    password_hash text NOT NULL,
    role water_polo.user_role_enum NOT NULL,
    first_name text NOT NULL,
    last_name text NOT NULL,
    child_account_id uuid NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT users_email_tenant_key UNIQUE (tenant_id, email),
    CONSTRAINT users_child_account_fk FOREIGN KEY (child_account_id) REFERENCES water_polo.users(id) ON DELETE SET NULL,
    CONSTRAINT users_child_link_only_parent CHECK (
        child_account_id IS NULL OR role = 'parent'
    ),
    CONSTRAINT users_password_bcrypt CHECK (
        password_hash ~ '^\\$2[aby]\\$[0-9]{2}\\$[./A-Za-z0-9]{53}$'
    )
);

CREATE TABLE IF NOT EXISTS water_polo.teams (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES water_polo.tenants(id) ON DELETE CASCADE,
    name text NOT NULL,
    age_division text NOT NULL,
    primary_coach_id uuid NULL REFERENCES water_polo.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    archived_at timestamptz NULL,
    CONSTRAINT teams_tenant_name_key UNIQUE (tenant_id, name)
);

CREATE TABLE IF NOT EXISTS water_polo.team_staff (
    team_id uuid NOT NULL REFERENCES water_polo.teams(id) ON DELETE CASCADE,
    user_id uuid NOT NULL REFERENCES water_polo.users(id) ON DELETE CASCADE,
    staff_role water_polo.user_role_enum NOT NULL,
    assigned_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (team_id, user_id),
    CHECK (staff_role IN ('coach', 'admin'))
);

CREATE TABLE IF NOT EXISTS water_polo.athletes (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES water_polo.tenants(id) ON DELETE CASCADE,
    first_name text NOT NULL,
    last_name text NOT NULL,
    gender water_polo.gender_enum NOT NULL,
    birthdate date NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT athletes_name_tenant_idx UNIQUE (tenant_id, first_name, last_name, birthdate)
);

CREATE TABLE IF NOT EXISTS water_polo.athlete_team (
    athlete_id uuid NOT NULL REFERENCES water_polo.athletes(id) ON DELETE CASCADE,
    team_id uuid NOT NULL REFERENCES water_polo.teams(id) ON DELETE CASCADE,
    started_on date NOT NULL,
    ended_on date NULL,
    PRIMARY KEY (athlete_id, team_id, started_on),
    CHECK (ended_on IS NULL OR ended_on >= started_on)
);

CREATE TABLE IF NOT EXISTS water_polo.guardianship (
    guardian_user_id uuid NOT NULL REFERENCES water_polo.users(id) ON DELETE CASCADE,
    athlete_id uuid NOT NULL REFERENCES water_polo.athletes(id) ON DELETE CASCADE,
    relationship water_polo.guardian_relationship_enum NOT NULL,
    child_user_id uuid NULL REFERENCES water_polo.users(id) ON DELETE SET NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (guardian_user_id, athlete_id),
    CHECK (guardian_user_id <> child_user_id)
);

CREATE TABLE IF NOT EXISTS water_polo.metrics (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES water_polo.tenants(id) ON DELETE CASCADE,
    metric_code text NOT NULL,
    description text NULL,
    unit water_polo.metric_unit_enum NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    CONSTRAINT metrics_tenant_code_key UNIQUE (tenant_id, metric_code)
);

CREATE TABLE IF NOT EXISTS water_polo.performances (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    tenant_id uuid NOT NULL REFERENCES water_polo.tenants(id) ON DELETE CASCADE,
    athlete_id uuid NOT NULL REFERENCES water_polo.athletes(id) ON DELETE CASCADE,
    metric_id uuid NOT NULL REFERENCES water_polo.metrics(id) ON DELETE CASCADE,
    value_ms bigint NOT NULL CHECK (value_ms > 0),
    recorded_at timestamptz NOT NULL DEFAULT now(),
    source text NOT NULL,
    recorded_by uuid NULL REFERENCES water_polo.users(id) ON DELETE SET NULL,
    CONSTRAINT performances_unique_sample UNIQUE (athlete_id, metric_id, recorded_at, source)
);

-- Useful indexes
CREATE INDEX IF NOT EXISTS idx_users_tenant_role ON water_polo.users (tenant_id, role);
CREATE INDEX IF NOT EXISTS idx_teams_primary_coach ON water_polo.teams (primary_coach_id);
CREATE INDEX IF NOT EXISTS idx_team_staff_user ON water_polo.team_staff (user_id);
CREATE INDEX IF NOT EXISTS idx_athletes_tenant_name ON water_polo.athletes (tenant_id, last_name, first_name);
CREATE INDEX IF NOT EXISTS idx_guardianship_athlete ON water_polo.guardianship (athlete_id);
CREATE INDEX IF NOT EXISTS idx_guardianship_child_user ON water_polo.guardianship (child_user_id);
CREATE INDEX IF NOT EXISTS idx_performances_metric_value ON water_polo.performances (metric_id, value_ms);
CREATE INDEX IF NOT EXISTS idx_performances_athlete_recorded_at ON water_polo.performances (athlete_id, recorded_at DESC);

-- Helper functions for RLS ----------------------------------------------------
CREATE OR REPLACE FUNCTION water_polo.current_user_id()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
DECLARE
    setting text;
    user_id uuid;
BEGIN
    setting := current_setting('app.user_id', true);
    IF setting IS NULL OR length(trim(setting)) = 0 THEN
        RETURN NULL;
    END IF;

    BEGIN
        user_id := setting::uuid;
    EXCEPTION
        WHEN invalid_text_representation THEN
            RETURN NULL;
    END;

    RETURN user_id;
END;
$$;

CREATE OR REPLACE FUNCTION water_polo.user_context()
RETURNS TABLE(id uuid, tenant_id uuid, role water_polo.user_role_enum)
LANGUAGE sql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
    SELECT u.id, u.tenant_id, u.role
    FROM water_polo.users AS u
    WHERE u.id = water_polo.current_user_id();
$$;

CREATE OR REPLACE FUNCTION water_polo.user_can_access_team(target_team uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
DECLARE
    ctx record;
    team_tenant uuid;
BEGIN
    SELECT * INTO ctx FROM water_polo.user_context();
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    SELECT tenant_id INTO team_tenant FROM water_polo.teams WHERE id = target_team;
    IF NOT FOUND OR team_tenant <> ctx.tenant_id THEN
        RETURN FALSE;
    END IF;

    IF ctx.role = 'admin' THEN
        RETURN TRUE;
    END IF;

    IF ctx.role = 'coach' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.team_staff ts
            WHERE ts.team_id = target_team
              AND ts.user_id = ctx.id
        );
    END IF;

    -- parents / children need linkage through an athlete on the team
    RETURN EXISTS (
        SELECT 1
        FROM water_polo.guardianship g
        JOIN water_polo.athlete_team at
             ON at.athlete_id = g.athlete_id
            AND (at.ended_on IS NULL OR at.ended_on >= CURRENT_DATE)
        WHERE at.team_id = target_team
          AND ctx.role IN ('parent', 'child')
          AND (g.guardian_user_id = ctx.id OR g.child_user_id = ctx.id)
    );
END;
$$;

CREATE OR REPLACE FUNCTION water_polo.user_can_manage_team(target_team uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
DECLARE
    ctx record;
BEGIN
    SELECT * INTO ctx FROM water_polo.user_context();
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF ctx.role = 'admin' THEN
        RETURN EXISTS (
            SELECT 1 FROM water_polo.teams t
            WHERE t.id = target_team AND t.tenant_id = ctx.tenant_id
        );
    END IF;

    IF ctx.role = 'coach' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.team_staff ts
            WHERE ts.team_id = target_team
              AND ts.user_id = ctx.id
        );
    END IF;

    RETURN FALSE;
END;
$$;

CREATE OR REPLACE FUNCTION water_polo.user_can_access_athlete(target_athlete uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
DECLARE
    ctx record;
    athlete_tenant uuid;
BEGIN
    SELECT * INTO ctx FROM water_polo.user_context();
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    SELECT tenant_id INTO athlete_tenant FROM water_polo.athletes WHERE id = target_athlete;
    IF NOT FOUND OR ctx.tenant_id <> athlete_tenant THEN
        RETURN FALSE;
    END IF;

    IF ctx.role = 'admin' THEN
        RETURN TRUE;
    END IF;

    IF ctx.role = 'coach' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.athlete_team at
            JOIN water_polo.team_staff ts ON ts.team_id = at.team_id
            WHERE at.athlete_id = target_athlete
              AND ts.user_id = ctx.id
              AND (at.ended_on IS NULL OR at.ended_on >= CURRENT_DATE)
        );
    END IF;

    IF ctx.role = 'parent' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.guardianship g
            WHERE g.guardian_user_id = ctx.id
              AND g.athlete_id = target_athlete
        );
    END IF;

    IF ctx.role = 'child' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.guardianship g
            WHERE (g.child_user_id = ctx.id OR g.guardian_user_id = ctx.id)
              AND g.athlete_id = target_athlete
        );
    END IF;

    RETURN FALSE;
END;
$$;

CREATE OR REPLACE FUNCTION water_polo.user_can_manage_athlete(target_athlete uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = water_polo, public
AS $$
DECLARE
    ctx record;
BEGIN
    SELECT * INTO ctx FROM water_polo.user_context();
    IF NOT FOUND THEN
        RETURN FALSE;
    END IF;

    IF ctx.role = 'admin' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.athletes a
            WHERE a.id = target_athlete
              AND a.tenant_id = ctx.tenant_id
        );
    END IF;

    IF ctx.role = 'coach' THEN
        RETURN EXISTS (
            SELECT 1
            FROM water_polo.athlete_team at
            JOIN water_polo.team_staff ts ON ts.team_id = at.team_id
            WHERE at.athlete_id = target_athlete
              AND ts.user_id = ctx.id
              AND (at.ended_on IS NULL OR at.ended_on >= CURRENT_DATE)
        );
    END IF;

    RETURN FALSE;
END;
$$;

-- RLS enablement --------------------------------------------------------------
ALTER TABLE water_polo.tenants ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.users ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.teams ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.team_staff ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.athletes ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.athlete_team ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.guardianship ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.metrics ENABLE ROW LEVEL SECURITY;
ALTER TABLE water_polo.performances ENABLE ROW LEVEL SECURITY;

ALTER TABLE water_polo.users FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.teams FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.team_staff FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.athletes FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.athlete_team FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.guardianship FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.metrics FORCE ROW LEVEL SECURITY;
ALTER TABLE water_polo.performances FORCE ROW LEVEL SECURITY;

-- Tenant policy (admins only)
DROP POLICY IF EXISTS tenants_admin_only ON water_polo.tenants;
CREATE POLICY tenants_admin_only ON water_polo.tenants
    USING (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.tenant_id = tenants.id AND ctx.role = 'admin'
        )
    );

-- Users: self visibility + admin
DROP POLICY IF EXISTS users_self_or_admin ON water_polo.users;
CREATE POLICY users_self_or_admin ON water_polo.users
    FOR SELECT
    USING (
        id = water_polo.current_user_id()
        OR EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.role = 'admin' AND ctx.tenant_id = users.tenant_id
        )
    );

DROP POLICY IF EXISTS users_admin_manage ON water_polo.users;
CREATE POLICY users_admin_manage ON water_polo.users
    FOR ALL
    USING (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.role = 'admin' AND ctx.tenant_id = users.tenant_id
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.role = 'admin' AND ctx.tenant_id = users.tenant_id
        )
    );

-- Teams
DROP POLICY IF EXISTS teams_read_policy ON water_polo.teams;
CREATE POLICY teams_read_policy ON water_polo.teams
    FOR SELECT
    USING (water_polo.user_can_access_team(id));

DROP POLICY IF EXISTS teams_manage_policy ON water_polo.teams;
CREATE POLICY teams_manage_policy ON water_polo.teams
    FOR ALL
    USING (water_polo.user_can_manage_team(id))
    WITH CHECK (water_polo.user_can_manage_team(id));

-- Team staff
DROP POLICY IF EXISTS team_staff_read_policy ON water_polo.team_staff;
CREATE POLICY team_staff_read_policy ON water_polo.team_staff
    FOR SELECT
    USING (
        water_polo.user_can_manage_team(team_id)
        OR water_polo.user_can_access_team(team_id)
    );

DROP POLICY IF EXISTS team_staff_manage_policy ON water_polo.team_staff;
CREATE POLICY team_staff_manage_policy ON water_polo.team_staff
    FOR ALL
    USING (water_polo.user_can_manage_team(team_id))
    WITH CHECK (water_polo.user_can_manage_team(team_id));

-- Athletes
DROP POLICY IF EXISTS athletes_read_policy ON water_polo.athletes;
CREATE POLICY athletes_read_policy ON water_polo.athletes
    FOR SELECT
    USING (water_polo.user_can_access_athlete(id));

DROP POLICY IF EXISTS athletes_manage_policy ON water_polo.athletes;
CREATE POLICY athletes_manage_policy ON water_polo.athletes
    FOR ALL
    USING (water_polo.user_can_manage_athlete(id))
    WITH CHECK (water_polo.user_can_manage_athlete(id));

-- Athlete history
DROP POLICY IF EXISTS athlete_team_read_policy ON water_polo.athlete_team;
CREATE POLICY athlete_team_read_policy ON water_polo.athlete_team
    FOR SELECT
    USING (water_polo.user_can_access_athlete(athlete_id));

DROP POLICY IF EXISTS athlete_team_manage_policy ON water_polo.athlete_team;
CREATE POLICY athlete_team_manage_policy ON water_polo.athlete_team
    FOR ALL
    USING (water_polo.user_can_manage_athlete(athlete_id))
    WITH CHECK (water_polo.user_can_manage_athlete(athlete_id));

-- Guardianship
DROP POLICY IF EXISTS guardianship_read_policy ON water_polo.guardianship;
CREATE POLICY guardianship_read_policy ON water_polo.guardianship
    FOR SELECT
    USING (
        water_polo.user_can_access_athlete(athlete_id)
        OR guardian_user_id = water_polo.current_user_id()
        OR child_user_id = water_polo.current_user_id()
    );

DROP POLICY IF EXISTS guardianship_manage_policy ON water_polo.guardianship;
CREATE POLICY guardianship_manage_policy ON water_polo.guardianship
    FOR ALL
    USING (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.role IN ('coach', 'admin')
              AND ctx.id = guardian_user_id
        )
        OR water_polo.user_can_manage_athlete(athlete_id)
    )
    WITH CHECK (
        water_polo.user_can_manage_athlete(athlete_id)
    );

-- Metrics (coaches/admin manage, everyone sees via tenant linkage)
DROP POLICY IF EXISTS metrics_read_policy ON water_polo.metrics;
CREATE POLICY metrics_read_policy ON water_polo.metrics
    FOR SELECT
    USING (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.tenant_id = metrics.tenant_id
        )
    );

DROP POLICY IF EXISTS metrics_manage_policy ON water_polo.metrics;
CREATE POLICY metrics_manage_policy ON water_polo.metrics
    FOR ALL
    USING (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.tenant_id = metrics.tenant_id
              AND ctx.role IN ('coach', 'admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM water_polo.user_context ctx
            WHERE ctx.tenant_id = metrics.tenant_id
              AND ctx.role IN ('coach', 'admin')
        )
    );

-- Performances
DROP POLICY IF EXISTS performances_read_policy ON water_polo.performances;
CREATE POLICY performances_read_policy ON water_polo.performances
    FOR SELECT
    USING (water_polo.user_can_access_athlete(athlete_id));

DROP POLICY IF EXISTS performances_manage_policy ON water_polo.performances;
CREATE POLICY performances_manage_policy ON water_polo.performances
    FOR ALL
    USING (water_polo.user_can_manage_athlete(athlete_id))
    WITH CHECK (water_polo.user_can_manage_athlete(athlete_id));

-- Seed data -------------------------------------------------------------------
WITH tenant_upsert AS (
    INSERT INTO water_polo.tenants (slug, name)
    VALUES ('coronado-12u', 'Coronado Aquatics Club')
    ON CONFLICT (slug) DO UPDATE SET name = EXCLUDED.name
    RETURNING id
),
tenant_row AS (
    SELECT id FROM tenant_upsert
),
coach_user AS (
    INSERT INTO water_polo.users (tenant_id, email, password_hash, role, first_name, last_name)
    SELECT id,
           'coach.jordan@example.com',
           '$2b$12$C/.1qFmS6r30YIOCwRvDDeb6.aGEKMluSleqrs9jw.Cyhl725LLH2',
           'coach',
           'Jordan',
           'Lee'
    FROM tenant_row
    ON CONFLICT (tenant_id, email) DO UPDATE
        SET first_name = EXCLUDED.first_name,
            last_name = EXCLUDED.last_name,
            role = EXCLUDED.role,
            password_hash = EXCLUDED.password_hash,
            updated_at = now()
    RETURNING id, tenant_id
),
parent_user AS (
    INSERT INTO water_polo.users (tenant_id, email, password_hash, role, first_name, last_name)
    SELECT id,
           'taylor.smith@example.com',
           '$2b$12$7GJ8sELpAo0P5NdQ4KJ05.8qxabWWMwBLT/gRghOAqxCLv7saEh.g',
           'parent',
           'Taylor',
           'Smith'
    FROM tenant_row
    ON CONFLICT (tenant_id, email) DO UPDATE
        SET first_name = EXCLUDED.first_name,
            last_name = EXCLUDED.last_name,
            role = EXCLUDED.role,
            password_hash = EXCLUDED.password_hash,
            updated_at = now()
    RETURNING id, tenant_id
),
child_user AS (
    INSERT INTO water_polo.users (tenant_id, email, password_hash, role, first_name, last_name)
    SELECT id,
           'brooks.smith@example.com',
           '$2b$12$X9YwK7Euq8dOJ3G4GHBxeOd96D65gis6pZeRAEIJ5zsxFrqOeE0fC',
           'child',
           'Brooks',
           'Smith'
    FROM tenant_row
    ON CONFLICT (tenant_id, email) DO UPDATE
        SET first_name = EXCLUDED.first_name,
            last_name = EXCLUDED.last_name,
            role = EXCLUDED.role,
            password_hash = EXCLUDED.password_hash,
            updated_at = now()
    RETURNING id, tenant_id
),
team_row AS (
    INSERT INTO water_polo.teams (tenant_id, name, age_division, primary_coach_id)
    SELECT tenant_row.id,
           'Coronado 12U',
           '12U',
           coach_user.id
    FROM tenant_row
    CROSS JOIN coach_user
    ON CONFLICT (tenant_id, name) DO UPDATE
        SET age_division = EXCLUDED.age_division,
            primary_coach_id = EXCLUDED.primary_coach_id
    RETURNING id, tenant_id
),
team_staff_row AS (
    INSERT INTO water_polo.team_staff (team_id, user_id, staff_role)
    SELECT team_row.id, coach_user.id, 'coach'
    FROM team_row
    CROSS JOIN coach_user
    ON CONFLICT (team_id, user_id) DO UPDATE
        SET staff_role = EXCLUDED.staff_role,
            assigned_at = now()
    RETURNING 1
),
athlete_row AS (
    INSERT INTO water_polo.athletes (tenant_id, first_name, last_name, gender, birthdate)
    SELECT tenant_row.id,
           'Brooks',
           'Smith',
           'male',
           DATE '2012-04-15'
    FROM tenant_row
    ON CONFLICT (tenant_id, first_name, last_name, birthdate) DO UPDATE
        SET gender = EXCLUDED.gender
    RETURNING id, tenant_id
),
athlete_team_row AS (
    INSERT INTO water_polo.athlete_team (athlete_id, team_id, started_on, ended_on)
    SELECT athlete_row.id, team_row.id, DATE '2024-01-01', NULL
    FROM athlete_row
    CROSS JOIN team_row
    ON CONFLICT (athlete_id, team_id, started_on) DO NOTHING
    RETURNING 1
),
guardian_row AS (
    INSERT INTO water_polo.guardianship (guardian_user_id, athlete_id, relationship, child_user_id)
    SELECT parent_user.id,
           athlete_row.id,
           'parent',
           child_user.id
    FROM parent_user
    CROSS JOIN athlete_row
    CROSS JOIN child_user
    ON CONFLICT (guardian_user_id, athlete_id) DO UPDATE
        SET relationship = EXCLUDED.relationship,
            child_user_id = EXCLUDED.child_user_id,
            created_at = water_polo.guardianship.created_at
    RETURNING 1
),
link_parent_child AS (
    UPDATE water_polo.users p
       SET child_account_id = child_user.id,
           updated_at = now()
    FROM parent_user
    CROSS JOIN child_user
    WHERE p.id = parent_user.id
      AND (p.child_account_id IS DISTINCT FROM child_user.id)
    RETURNING 1
),
metric_row AS (
    INSERT INTO water_polo.metrics (tenant_id, metric_code, description, unit)
    SELECT tenant_row.id,
           '100m_swim',
           'Timed 100 meter swim from wall push',
           'milliseconds'
    FROM tenant_row
    ON CONFLICT (tenant_id, metric_code) DO UPDATE
        SET description = EXCLUDED.description,
            unit = EXCLUDED.unit
    RETURNING id, tenant_id
),
performance_seed AS (
    INSERT INTO water_polo.performances (tenant_id, athlete_id, metric_id, value_ms, recorded_at, source, recorded_by)
    SELECT athlete_row.tenant_id,
           athlete_row.id,
           metric_row.id,
           vals.value_ms,
           vals.recorded_at,
           vals.source,
           coach_user.id
    FROM athlete_row
    CROSS JOIN metric_row
    CROSS JOIN coach_user
    JOIN LATERAL (
        VALUES
            (72050::bigint, TIMESTAMPTZ '2024-05-10 09:15:00-07', 'practice-stopwatch'),
            (70520::bigint, TIMESTAMPTZ '2024-06-02 08:45:00-07', 'meet-official')
    ) AS vals(value_ms, recorded_at, source) ON TRUE
    ON CONFLICT (athlete_id, metric_id, recorded_at, source) DO NOTHING
    RETURNING 1
)
SELECT 1;

-- Example queries -------------------------------------------------------------
-- Example Query 1: List athletes by team and gender (requires SET app.user_id)
-- SELECT tm.name AS team_name,
--        a.gender,
--        json_agg(json_build_object('athlete_id', a.id, 'name', a.first_name || ' ' || a.last_name)
--                 ORDER BY a.last_name, a.first_name) AS athletes
-- FROM water_polo.athletes a
-- JOIN water_polo.athlete_team at
--   ON at.athlete_id = a.id
--  AND (at.ended_on IS NULL OR at.ended_on >= CURRENT_DATE)
-- JOIN water_polo.teams tm
--   ON tm.id = at.team_id
-- GROUP BY tm.name, a.gender
-- ORDER BY tm.name, a.gender;

-- Example Query 2: Team leaderboard for best 100m swim (lower value is better)
-- SELECT tm.name AS team_name,
--        a.first_name || ' ' || a.last_name AS athlete_name,
--        MIN(p.value_ms) AS best_100m_ms
-- FROM water_polo.performances p
-- JOIN water_polo.metrics m ON m.id = p.metric_id AND m.metric_code = '100m_swim'
-- JOIN water_polo.athletes a ON a.id = p.athlete_id
-- JOIN water_polo.athlete_team at
--   ON at.athlete_id = a.id
--  AND (at.ended_on IS NULL OR at.ended_on >= CURRENT_DATE)
-- JOIN water_polo.teams tm ON tm.id = at.team_id
-- GROUP BY tm.name, athlete_name
-- ORDER BY tm.name, best_100m_ms ASC, athlete_name;

-- Example Query 3: Insert a new performance safely as an authorized coach/admin
-- SET app.user_id = (SELECT id FROM water_polo.users WHERE email = 'coach.jordan@example.com');
-- INSERT INTO water_polo.performances (tenant_id, athlete_id, metric_id, value_ms, recorded_at, source, recorded_by)
-- SELECT a.tenant_id, a.id, m.id, 69875, now(), 'practice-stopwatch', water_polo.current_user_id()
-- FROM water_polo.athletes a
-- JOIN water_polo.metrics m
--   ON m.metric_code = '100m_swim'
--  AND m.tenant_id = a.tenant_id
-- WHERE a.first_name = 'Brooks' AND a.last_name = 'Smith'
-- LIMIT 1;
-- RESET app.user_id;

COMMIT;
