--
-- PostgreSQL database dump
--

\restrict heze1nOzE191vcwaED7VWofflvZXMrG98lMf2AZQKGoK715TNyeufLgjBiHGfaq

-- Dumped from database version 18.6 (Postgres.app)
-- Dumped by pg_dump version 18.6 (Postgres.app)

-- Started on 2026-12-05 22:31:05 MSK

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- TOC entry 6 (class 2615 OID 19693)
-- Name: league; Type: SCHEMA; Schema: -; Owner: georgijnovikov
--

CREATE SCHEMA league;


ALTER SCHEMA league OWNER TO georgijnovikov;

--
-- TOC entry 252 (class 1255 OID 19965)
-- Name: fn_validate_game_schedule(); Type: FUNCTION; Schema: league; Owner: postgres
--

CREATE FUNCTION league.fn_validate_game_schedule() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_season_start  DATE;
    v_season_end    DATE;
    v_series_season INT;
    v_low_team      INT;
    v_high_team     INT;
BEGIN
    SELECT start_date, end_date
    INTO v_season_start, v_season_end
    FROM league.seasons
    WHERE season_id = NEW.season_id;

    IF NEW.game_date < v_season_start OR NEW.game_date > v_season_end THEN
        RAISE EXCEPTION 'Дата матча (%) выходит за рамки сезона (% — %)',
            NEW.game_date, v_season_start, v_season_end;
    END IF;

    IF NEW.series_id IS NOT NULL THEN
        SELECT season_id, low_seed_team_id, high_seed_team_id
        INTO v_series_season, v_low_team, v_high_team
        FROM league.playoff_series
        WHERE series_id = NEW.series_id;

        IF NEW.season_id <> v_series_season THEN
            RAISE EXCEPTION 'Сезон матча (%) не совпадает с сезоном серии плей-офф (%)',
                NEW.season_id, v_series_season;
        END IF;

        IF NOT (
            (NEW.home_team_id = v_low_team AND NEW.away_team_id = v_high_team) OR
            (NEW.home_team_id = v_high_team AND NEW.away_team_id = v_low_team)
        ) THEN
            RAISE EXCEPTION 'Команды матча (% и %) не соответствуют участникам серии % (% и %)',
                NEW.home_team_id, NEW.away_team_id, NEW.series_id, v_low_team, v_high_team;
        END IF;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION league.fn_validate_game_schedule() OWNER TO postgres;

--
-- TOC entry 251 (class 1255 OID 19963)
-- Name: fn_validate_player_game_stats(); Type: FUNCTION; Schema: league; Owner: postgres
--

CREATE FUNCTION league.fn_validate_player_game_stats() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_player_team INT;
    v_home_team   INT;
    v_away_team   INT;
    v_game_date   DATE;
BEGIN
    SELECT team_id INTO v_player_team
    FROM league.players
    WHERE player_id = NEW.player_id;

    SELECT home_team_id, away_team_id, game_date
    INTO v_home_team, v_away_team, v_game_date
    FROM league.games
    WHERE game_id = NEW.game_id;

    -- Проверка принадлежности к командам-участницам
    IF v_player_team NOT IN (v_home_team, v_away_team) THEN
        RAISE EXCEPTION 'Игрок (id=%) принадлежит команде %, не участвующей в матче %',
            NEW.player_id, v_player_team, NEW.game_id;
    END IF;

    -- Проверка активной травмы (статус Day-to-Day допускает выход на площадку)
    IF EXISTS (
        SELECT 1
        FROM league.injuries i
        WHERE i.player_id = NEW.player_id
          AND i.status <> 'Day-to-Day'
          AND v_game_date BETWEEN i.start_date AND COALESCE(i.return_date, DATE '2099-12-31')
    ) THEN
        RAISE EXCEPTION 'Игрок (id=%) не допущен к матчу % (%) из-за травмы',
            NEW.player_id, NEW.game_id, v_game_date;
    END IF;

    -- Проверка дисквалификации на дату игры
    IF EXISTS (
        SELECT 1
        FROM league.disciplinary_actions da
        WHERE da.player_id = NEW.player_id
          AND da.ban_start IS NOT NULL
          AND v_game_date BETWEEN da.ban_start AND da.ban_end
    ) THEN
        RAISE EXCEPTION 'Игрок (id=%) дисквалифицирован на дату матча % (%)',
            NEW.player_id, NEW.game_id, v_game_date;
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION league.fn_validate_player_game_stats() OWNER TO postgres;

--
-- TOC entry 254 (class 1255 OID 19968)
-- Name: get_series_standings(character varying); Type: FUNCTION; Schema: league; Owner: postgres
--

CREATE FUNCTION league.get_series_standings(p_season_label character varying) RETURNS TABLE(series_id integer, round_num integer, high_seed character varying, low_seed character varying, high_seed_wins bigint, low_seed_wins bigint, series_leader character varying)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT
        ps.series_id,
        ps.round AS round_num,
        ht.abbreviation::VARCHAR AS high_seed,
        lt.abbreviation::VARCHAR AS low_seed,
        COUNT(*) FILTER (WHERE vgr.winner = ht.abbreviation)::BIGINT AS high_seed_wins,
        COUNT(*) FILTER (WHERE vgr.winner = lt.abbreviation)::BIGINT AS low_seed_wins,
        CASE
            WHEN COUNT(*) FILTER (WHERE vgr.winner = ht.abbreviation)
               > COUNT(*) FILTER (WHERE vgr.winner = lt.abbreviation) THEN ht.abbreviation
            WHEN COUNT(*) FILTER (WHERE vgr.winner = lt.abbreviation)
               > COUNT(*) FILTER (WHERE vgr.winner = ht.abbreviation) THEN lt.abbreviation
            ELSE 'Tied'
        END::VARCHAR AS series_leader
    FROM league.playoff_series ps
    JOIN league.seasons s ON s.season_id = ps.season_id
    JOIN league.teams ht ON ht.team_id = ps.high_seed_team_id
    JOIN league.teams lt ON lt.team_id = ps.low_seed_team_id
    LEFT JOIN league.games g ON g.series_id = ps.series_id
    LEFT JOIN league.v_game_results vgr ON vgr.game_id = g.game_id
    WHERE s.label = p_season_label
    GROUP BY ps.series_id, ps.round, ht.abbreviation, lt.abbreviation
    ORDER BY ps.round, ps.series_id;
END;
$$;


ALTER FUNCTION league.get_series_standings(p_season_label character varying) OWNER TO postgres;

--
-- TOC entry 253 (class 1255 OID 19967)
-- Name: get_team_roster_status(character varying, date); Type: FUNCTION; Schema: league; Owner: postgres
--

CREATE FUNCTION league.get_team_roster_status(p_team_abbr character varying, p_check_date date DEFAULT CURRENT_DATE) RETURNS TABLE(player_id integer, full_name character varying, player_position character varying, jersey_number integer, availability text, details text)
    LANGUAGE plpgsql
    AS $$
BEGIN
    RETURN QUERY
    SELECT
        p.player_id,
        p.full_name::VARCHAR,
        p.position::VARCHAR AS player_position,
        p.jersey_number,
        CASE
            WHEN EXISTS (
                SELECT 1 FROM league.disciplinary_actions da
                WHERE da.player_id = p.player_id
                  AND da.ban_start IS NOT NULL
                  AND p_check_date BETWEEN da.ban_start AND da.ban_end
            ) THEN 'Suspended'
            WHEN EXISTS (
                SELECT 1 FROM league.injuries i
                WHERE i.player_id = p.player_id
                  AND i.status <> 'Day-to-Day'
                  AND p_check_date BETWEEN i.start_date AND COALESCE(i.return_date, DATE '2099-12-31')
            ) THEN 'Out'
            WHEN EXISTS (
                SELECT 1 FROM league.injuries i
                WHERE i.player_id = p.player_id
                  AND i.status = 'Day-to-Day'
                  AND p_check_date BETWEEN i.start_date AND COALESCE(i.return_date, DATE '2099-12-31')
            ) THEN 'Day-to-Day'
            ELSE 'Available'
        END::TEXT AS availability,
        COALESCE(
            (SELECT da.reason::TEXT FROM league.disciplinary_actions da
             WHERE da.player_id = p.player_id
               AND da.ban_start IS NOT NULL
               AND p_check_date BETWEEN da.ban_start AND da.ban_end
             LIMIT 1),
            (SELECT i.injury_type::TEXT FROM league.injuries i
             WHERE i.player_id = p.player_id
               AND p_check_date BETWEEN i.start_date AND COALESCE(i.return_date, DATE '2099-12-31')
             ORDER BY i.start_date DESC
             LIMIT 1),
            'Ready to play'
        )::TEXT AS details
    FROM league.players p
    JOIN league.teams t ON t.team_id = p.team_id
    WHERE t.abbreviation = UPPER(p_team_abbr)
    ORDER BY p.jersey_number;
END;
$$;


ALTER FUNCTION league.get_team_roster_status(p_team_abbr character varying, p_check_date date) OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- TOC entry 236 (class 1259 OID 19925)
-- Name: disciplinary_actions; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.disciplinary_actions (
    action_id integer NOT NULL,
    player_id integer NOT NULL,
    game_id integer,
    reason character varying(255) NOT NULL,
    fine_amount integer DEFAULT 0 NOT NULL,
    ban_start date,
    ban_end date,
    CONSTRAINT disciplinary_actions_check CHECK ((((ban_start IS NULL) AND (ban_end IS NULL)) OR ((ban_start IS NOT NULL) AND (ban_end IS NOT NULL) AND (ban_end >= ban_start)))),
    CONSTRAINT disciplinary_actions_fine_amount_check CHECK ((fine_amount >= 0))
);


ALTER TABLE league.disciplinary_actions OWNER TO postgres;

--
-- TOC entry 235 (class 1259 OID 19924)
-- Name: disciplinary_actions_action_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.disciplinary_actions_action_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.disciplinary_actions_action_id_seq OWNER TO postgres;

--
-- TOC entry 3974 (class 0 OID 0)
-- Dependencies: 235
-- Name: disciplinary_actions_action_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.disciplinary_actions_action_id_seq OWNED BY league.disciplinary_actions.action_id;


--
-- TOC entry 221 (class 1259 OID 19736)
-- Name: divisions; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.divisions (
    division_id integer NOT NULL,
    name character varying(150) NOT NULL,
    conference character varying(10) NOT NULL,
    CONSTRAINT divisions_conference_check CHECK (((conference)::text = ANY ((ARRAY['East'::character varying, 'West'::character varying])::text[])))
);


ALTER TABLE league.divisions OWNER TO postgres;

--
-- TOC entry 220 (class 1259 OID 19735)
-- Name: divisions_division_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.divisions_division_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.divisions_division_id_seq OWNER TO postgres;

--
-- TOC entry 3975 (class 0 OID 0)
-- Dependencies: 220
-- Name: divisions_division_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.divisions_division_id_seq OWNED BY league.divisions.division_id;


--
-- TOC entry 231 (class 1259 OID 19838)
-- Name: games; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.games (
    game_id integer NOT NULL,
    season_id integer NOT NULL,
    series_id integer,
    home_team_id integer NOT NULL,
    away_team_id integer NOT NULL,
    game_date date NOT NULL,
    CONSTRAINT games_check CHECK ((home_team_id <> away_team_id))
);


ALTER TABLE league.games OWNER TO postgres;

--
-- TOC entry 230 (class 1259 OID 19837)
-- Name: games_game_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.games_game_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.games_game_id_seq OWNER TO postgres;

--
-- TOC entry 3976 (class 0 OID 0)
-- Dependencies: 230
-- Name: games_game_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.games_game_id_seq OWNED BY league.games.game_id;


--
-- TOC entry 234 (class 1259 OID 19906)
-- Name: injuries; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.injuries (
    injury_id integer NOT NULL,
    player_id integer NOT NULL,
    injury_type character varying(150) NOT NULL,
    status character varying(20) NOT NULL,
    start_date date NOT NULL,
    return_date date,
    CONSTRAINT injuries_check CHECK (((return_date IS NULL) OR (return_date > start_date))),
    CONSTRAINT injuries_status_check CHECK (((status)::text = ANY ((ARRAY['Out'::character varying, 'Day-to-Day'::character varying, 'Recovered'::character varying])::text[])))
);


ALTER TABLE league.injuries OWNER TO postgres;

--
-- TOC entry 233 (class 1259 OID 19905)
-- Name: injuries_injury_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.injuries_injury_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.injuries_injury_id_seq OWNER TO postgres;

--
-- TOC entry 3977 (class 0 OID 0)
-- Dependencies: 233
-- Name: injuries_injury_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.injuries_injury_id_seq OWNED BY league.injuries.injury_id;


--
-- TOC entry 232 (class 1259 OID 19870)
-- Name: player_game_stats; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.player_game_stats (
    game_id integer NOT NULL,
    player_id integer NOT NULL,
    minutes_played integer DEFAULT 0 NOT NULL,
    points integer DEFAULT 0 NOT NULL,
    rebounds integer DEFAULT 0 NOT NULL,
    assists integer DEFAULT 0 NOT NULL,
    steals integer DEFAULT 0 NOT NULL,
    blocks integer DEFAULT 0 NOT NULL,
    personal_fouls integer DEFAULT 0 NOT NULL,
    turnovers integer DEFAULT 0 NOT NULL,
    CONSTRAINT player_game_stats_check CHECK (((minutes_played >= 0) AND (points >= 0) AND (rebounds >= 0) AND (assists >= 0) AND (steals >= 0) AND (blocks >= 0) AND (turnovers >= 0))),
    CONSTRAINT player_game_stats_personal_fouls_check CHECK (((personal_fouls >= 0) AND (personal_fouls <= 6)))
);


ALTER TABLE league.player_game_stats OWNER TO postgres;

--
-- TOC entry 227 (class 1259 OID 19784)
-- Name: players; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.players (
    player_id integer NOT NULL,
    team_id integer NOT NULL,
    full_name character varying(150) NOT NULL,
    "position" character varying(2) NOT NULL,
    jersey_number integer NOT NULL,
    height_cm integer NOT NULL,
    birth_date date NOT NULL,
    CONSTRAINT players_birth_date_check CHECK ((birth_date < CURRENT_DATE)),
    CONSTRAINT players_height_cm_check CHECK ((height_cm > 150)),
    CONSTRAINT players_jersey_number_check CHECK (((jersey_number >= 0) AND (jersey_number <= 99))),
    CONSTRAINT players_position_check CHECK ((("position")::text = ANY ((ARRAY['PG'::character varying, 'SG'::character varying, 'SF'::character varying, 'PF'::character varying, 'C'::character varying])::text[])))
);


ALTER TABLE league.players OWNER TO postgres;

--
-- TOC entry 226 (class 1259 OID 19783)
-- Name: players_player_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.players_player_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.players_player_id_seq OWNER TO postgres;

--
-- TOC entry 3978 (class 0 OID 0)
-- Dependencies: 226
-- Name: players_player_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.players_player_id_seq OWNED BY league.players.player_id;


--
-- TOC entry 229 (class 1259 OID 19809)
-- Name: playoff_series; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.playoff_series (
    series_id integer NOT NULL,
    season_id integer NOT NULL,
    low_seed_team_id integer NOT NULL,
    high_seed_team_id integer NOT NULL,
    round integer NOT NULL,
    CONSTRAINT playoff_series_check CHECK ((low_seed_team_id <> high_seed_team_id)),
    CONSTRAINT playoff_series_round_check CHECK (((round >= 1) AND (round <= 4)))
);


ALTER TABLE league.playoff_series OWNER TO postgres;

--
-- TOC entry 228 (class 1259 OID 19808)
-- Name: playoff_series_series_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.playoff_series_series_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.playoff_series_series_id_seq OWNER TO postgres;

--
-- TOC entry 3979 (class 0 OID 0)
-- Dependencies: 228
-- Name: playoff_series_series_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.playoff_series_series_id_seq OWNED BY league.playoff_series.series_id;


--
-- TOC entry 225 (class 1259 OID 19770)
-- Name: seasons; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.seasons (
    season_id integer NOT NULL,
    label character varying(20) NOT NULL,
    start_date date NOT NULL,
    end_date date NOT NULL,
    CONSTRAINT seasons_check CHECK ((end_date > start_date))
);


ALTER TABLE league.seasons OWNER TO postgres;

--
-- TOC entry 224 (class 1259 OID 19769)
-- Name: seasons_season_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.seasons_season_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.seasons_season_id_seq OWNER TO postgres;

--
-- TOC entry 3980 (class 0 OID 0)
-- Dependencies: 224
-- Name: seasons_season_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.seasons_season_id_seq OWNED BY league.seasons.season_id;


--
-- TOC entry 223 (class 1259 OID 19749)
-- Name: teams; Type: TABLE; Schema: league; Owner: postgres
--

CREATE TABLE league.teams (
    team_id integer NOT NULL,
    division_id integer NOT NULL,
    name character varying(150) NOT NULL,
    city character varying(100) NOT NULL,
    abbreviation character varying(5) NOT NULL
);


ALTER TABLE league.teams OWNER TO postgres;

--
-- TOC entry 222 (class 1259 OID 19748)
-- Name: teams_team_id_seq; Type: SEQUENCE; Schema: league; Owner: postgres
--

CREATE SEQUENCE league.teams_team_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE league.teams_team_id_seq OWNER TO postgres;

--
-- TOC entry 3981 (class 0 OID 0)
-- Dependencies: 222
-- Name: teams_team_id_seq; Type: SEQUENCE OWNED BY; Schema: league; Owner: postgres
--

ALTER SEQUENCE league.teams_team_id_seq OWNED BY league.teams.team_id;


--
-- TOC entry 237 (class 1259 OID 19948)
-- Name: v_game_results; Type: VIEW; Schema: league; Owner: postgres
--

CREATE VIEW league.v_game_results AS
 SELECT g.game_id,
    s.label AS season,
    g.game_date,
        CASE
            WHEN (g.series_id IS NULL) THEN 'Regular Season'::text
            ELSE (('Playoffs (Round '::text || ps.round) || ')'::text)
        END AS stage,
    ht.abbreviation AS home_team,
    at.abbreviation AS away_team,
    COALESCE(sum(
        CASE
            WHEN (p.team_id = g.home_team_id) THEN pgs.points
            ELSE 0
        END), (0)::bigint) AS home_score,
    COALESCE(sum(
        CASE
            WHEN (p.team_id = g.away_team_id) THEN pgs.points
            ELSE 0
        END), (0)::bigint) AS away_score,
    (
        CASE
            WHEN (COALESCE(sum(
            CASE
                WHEN (p.team_id = g.home_team_id) THEN pgs.points
                ELSE 0
            END), (0)::bigint) > COALESCE(sum(
            CASE
                WHEN (p.team_id = g.away_team_id) THEN pgs.points
                ELSE 0
            END), (0)::bigint)) THEN ht.abbreviation
            WHEN (COALESCE(sum(
            CASE
                WHEN (p.team_id = g.away_team_id) THEN pgs.points
                ELSE 0
            END), (0)::bigint) > COALESCE(sum(
            CASE
                WHEN (p.team_id = g.home_team_id) THEN pgs.points
                ELSE 0
            END), (0)::bigint)) THEN at.abbreviation
            ELSE 'TBD'::character varying
        END)::character varying(5) AS winner
   FROM ((((((league.games g
     JOIN league.seasons s ON ((s.season_id = g.season_id)))
     JOIN league.teams ht ON ((ht.team_id = g.home_team_id)))
     JOIN league.teams at ON ((at.team_id = g.away_team_id)))
     LEFT JOIN league.playoff_series ps ON ((ps.series_id = g.series_id)))
     LEFT JOIN league.player_game_stats pgs ON ((pgs.game_id = g.game_id)))
     LEFT JOIN league.players p ON ((p.player_id = pgs.player_id)))
  GROUP BY g.game_id, s.label, g.game_date, g.series_id, ps.round, g.home_team_id, g.away_team_id, ht.abbreviation, at.abbreviation;


ALTER VIEW league.v_game_results OWNER TO postgres;

--
-- TOC entry 239 (class 1259 OID 19958)
-- Name: v_player_season_stats; Type: VIEW; Schema: league; Owner: postgres
--

CREATE VIEW league.v_player_season_stats AS
 SELECT s.label AS season,
    p.player_id,
    p.full_name,
    t.abbreviation AS team,
    p."position",
    count(pgs.game_id) AS games_played,
    round(avg(pgs.minutes_played), 1) AS mpg,
    round(avg(pgs.points), 1) AS ppg,
    round(avg(pgs.rebounds), 1) AS rpg,
    round(avg(pgs.assists), 1) AS apg,
    round(avg(pgs.steals), 1) AS spg,
    round(avg(pgs.blocks), 1) AS bpg,
    round(avg(pgs.turnovers), 1) AS topg,
    round(avg((((((pgs.points + pgs.rebounds) + pgs.assists) + pgs.steals) + pgs.blocks) - pgs.turnovers)), 1) AS avg_eff
   FROM ((((league.player_game_stats pgs
     JOIN league.games g ON ((g.game_id = pgs.game_id)))
     JOIN league.seasons s ON ((s.season_id = g.season_id)))
     JOIN league.players p ON ((p.player_id = pgs.player_id)))
     JOIN league.teams t ON ((t.team_id = p.team_id)))
  GROUP BY s.label, p.player_id, p.full_name, t.abbreviation, p."position";


ALTER VIEW league.v_player_season_stats OWNER TO postgres;

--
-- TOC entry 238 (class 1259 OID 19953)
-- Name: v_standings; Type: VIEW; Schema: league; Owner: postgres
--

CREATE VIEW league.v_standings AS
 WITH reg_games AS (
         SELECT g.season_id,
            g.home_team_id,
            g.away_team_id,
            COALESCE(sum(
                CASE
                    WHEN (p.team_id = g.home_team_id) THEN pgs.points
                    ELSE 0
                END), (0)::bigint) AS home_pts,
            COALESCE(sum(
                CASE
                    WHEN (p.team_id = g.away_team_id) THEN pgs.points
                    ELSE 0
                END), (0)::bigint) AS away_pts
           FROM ((league.games g
             JOIN league.player_game_stats pgs ON ((pgs.game_id = g.game_id)))
             JOIN league.players p ON ((p.player_id = pgs.player_id)))
          WHERE (g.series_id IS NULL)
          GROUP BY g.game_id, g.season_id, g.home_team_id, g.away_team_id
        ), team_games AS (
         SELECT reg_games.season_id,
            reg_games.home_team_id AS team_id,
            reg_games.home_pts AS pts_for,
            reg_games.away_pts AS pts_against,
                CASE
                    WHEN (reg_games.home_pts > reg_games.away_pts) THEN 1
                    ELSE 0
                END AS is_win
           FROM reg_games
        UNION ALL
         SELECT reg_games.season_id,
            reg_games.away_team_id AS team_id,
            reg_games.away_pts AS pts_for,
            reg_games.home_pts AS pts_against,
                CASE
                    WHEN (reg_games.away_pts > reg_games.home_pts) THEN 1
                    ELSE 0
                END AS is_win
           FROM reg_games
        )
 SELECT s.label AS season,
    d.conference,
    d.name AS division,
    t.abbreviation AS team,
    t.name AS team_name,
    count(*) AS games_played,
    sum(tg.is_win) AS wins,
    (count(*) - sum(tg.is_win)) AS losses,
    round(((sum(tg.is_win))::numeric / (count(*))::numeric), 3) AS win_pct,
    sum(tg.pts_for) AS points_for,
    sum(tg.pts_against) AS points_against,
    sum((tg.pts_for - tg.pts_against)) AS point_diff
   FROM (((team_games tg
     JOIN league.seasons s ON ((s.season_id = tg.season_id)))
     JOIN league.teams t ON ((t.team_id = tg.team_id)))
     JOIN league.divisions d ON ((d.division_id = t.division_id)))
  GROUP BY s.label, d.conference, d.name, t.abbreviation, t.name;


ALTER VIEW league.v_standings OWNER TO postgres;

--
-- TOC entry 3741 (class 2604 OID 19928)
-- Name: disciplinary_actions action_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.disciplinary_actions ALTER COLUMN action_id SET DEFAULT nextval('league.disciplinary_actions_action_id_seq'::regclass);


--
-- TOC entry 3726 (class 2604 OID 19739)
-- Name: divisions division_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.divisions ALTER COLUMN division_id SET DEFAULT nextval('league.divisions_division_id_seq'::regclass);


--
-- TOC entry 3731 (class 2604 OID 19841)
-- Name: games game_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games ALTER COLUMN game_id SET DEFAULT nextval('league.games_game_id_seq'::regclass);


--
-- TOC entry 3740 (class 2604 OID 19909)
-- Name: injuries injury_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.injuries ALTER COLUMN injury_id SET DEFAULT nextval('league.injuries_injury_id_seq'::regclass);


--
-- TOC entry 3729 (class 2604 OID 19787)
-- Name: players player_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.players ALTER COLUMN player_id SET DEFAULT nextval('league.players_player_id_seq'::regclass);


--
-- TOC entry 3730 (class 2604 OID 19812)
-- Name: playoff_series series_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.playoff_series ALTER COLUMN series_id SET DEFAULT nextval('league.playoff_series_series_id_seq'::regclass);


--
-- TOC entry 3728 (class 2604 OID 19773)
-- Name: seasons season_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.seasons ALTER COLUMN season_id SET DEFAULT nextval('league.seasons_season_id_seq'::regclass);


--
-- TOC entry 3727 (class 2604 OID 19752)
-- Name: teams team_id; Type: DEFAULT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.teams ALTER COLUMN team_id SET DEFAULT nextval('league.teams_team_id_seq'::regclass);


--
-- TOC entry 3968 (class 0 OID 19925)
-- Dependencies: 236
-- Data for Name: disciplinary_actions; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.disciplinary_actions VALUES (1, 9, 3, 'Excessive verbal abuse directed at game officials', 25000, NULL, NULL);
INSERT INTO league.disciplinary_actions VALUES (2, 29, 4, 'Flagrant foul penalty 2 and on-court altercation', 35000, '2025-12-27', '2025-12-30');
INSERT INTO league.disciplinary_actions VALUES (3, 14, 5, 'Unsportsmanlike conduct during playoff game', 15000, NULL, NULL);
INSERT INTO league.disciplinary_actions VALUES (4, 25, NULL, 'Public criticism of officiating in media interview', 20000, NULL, NULL);
INSERT INTO league.disciplinary_actions VALUES (5, 5, 1, 'Throwing game ball into spectator stands', 50000, '2025-10-23', '2025-10-23');


--
-- TOC entry 3953 (class 0 OID 19736)
-- Dependencies: 221
-- Data for Name: divisions; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.divisions VALUES (1, 'Atlantic', 'East');
INSERT INTO league.divisions VALUES (2, 'Central', 'East');
INSERT INTO league.divisions VALUES (3, 'Southeast', 'East');
INSERT INTO league.divisions VALUES (4, 'Northwest', 'West');
INSERT INTO league.divisions VALUES (5, 'Pacific', 'West');
INSERT INTO league.divisions VALUES (6, 'Southwest', 'West');


--
-- TOC entry 3963 (class 0 OID 19838)
-- Dependencies: 231
-- Data for Name: games; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.games VALUES (1, 1, NULL, 1, 2, '2025-10-21');
INSERT INTO league.games VALUES (2, 1, NULL, 7, 5, '2025-10-22');
INSERT INTO league.games VALUES (3, 1, NULL, 3, 4, '2025-11-15');
INSERT INTO league.games VALUES (4, 1, NULL, 6, 8, '2025-12-25');
INSERT INTO league.games VALUES (5, 1, 1, 1, 4, '2026-04-19');
INSERT INTO league.games VALUES (6, 1, 2, 6, 7, '2026-04-20');
INSERT INTO league.games VALUES (7, 1, 3, 6, 5, '2026-05-20');
INSERT INTO league.games VALUES (8, 1, 4, 1, 6, '2026-06-04');
INSERT INTO league.games VALUES (9, 2, NULL, 1, 7, '2026-10-25');
INSERT INTO league.games VALUES (10, 2, NULL, 5, 8, '2026-11-12');
INSERT INTO league.games VALUES (11, 3, NULL, 1, 2, '2022-10-22');
INSERT INTO league.games VALUES (12, 4, NULL, 1, 2, '2023-10-28');
INSERT INTO league.games VALUES (13, 5, NULL, 1, 2, '2024-10-26');
INSERT INTO league.games VALUES (14, 3, NULL, 2, 3, '2022-10-26');
INSERT INTO league.games VALUES (15, 4, NULL, 2, 3, '2023-11-01');
INSERT INTO league.games VALUES (16, 5, NULL, 2, 3, '2024-10-30');
INSERT INTO league.games VALUES (17, 3, NULL, 3, 4, '2022-10-30');
INSERT INTO league.games VALUES (18, 4, NULL, 3, 4, '2023-11-05');
INSERT INTO league.games VALUES (19, 5, NULL, 3, 4, '2024-11-03');
INSERT INTO league.games VALUES (20, 3, NULL, 4, 5, '2022-11-03');
INSERT INTO league.games VALUES (21, 4, NULL, 4, 5, '2023-11-09');
INSERT INTO league.games VALUES (22, 5, NULL, 4, 5, '2024-11-07');
INSERT INTO league.games VALUES (23, 3, NULL, 5, 6, '2022-11-07');
INSERT INTO league.games VALUES (24, 4, NULL, 5, 6, '2023-11-13');
INSERT INTO league.games VALUES (25, 5, NULL, 5, 6, '2024-11-11');
INSERT INTO league.games VALUES (26, 3, NULL, 6, 7, '2022-11-11');
INSERT INTO league.games VALUES (27, 4, NULL, 6, 7, '2023-11-17');
INSERT INTO league.games VALUES (28, 5, NULL, 6, 7, '2024-11-15');
INSERT INTO league.games VALUES (29, 3, NULL, 7, 8, '2022-11-15');
INSERT INTO league.games VALUES (30, 4, NULL, 7, 8, '2023-11-21');
INSERT INTO league.games VALUES (31, 5, NULL, 7, 8, '2024-11-19');
INSERT INTO league.games VALUES (32, 3, NULL, 8, 1, '2022-11-19');
INSERT INTO league.games VALUES (33, 4, NULL, 8, 1, '2023-11-25');
INSERT INTO league.games VALUES (34, 5, NULL, 8, 1, '2024-11-23');
INSERT INTO league.games VALUES (35, 3, NULL, 1, 3, '2022-12-01');
INSERT INTO league.games VALUES (36, 4, NULL, 1, 3, '2023-12-07');
INSERT INTO league.games VALUES (37, 5, NULL, 1, 3, '2024-12-05');
INSERT INTO league.games VALUES (38, 3, NULL, 2, 4, '2022-12-05');
INSERT INTO league.games VALUES (39, 4, NULL, 2, 4, '2023-12-11');
INSERT INTO league.games VALUES (40, 5, NULL, 2, 4, '2024-12-09');
INSERT INTO league.games VALUES (41, 3, NULL, 3, 5, '2022-12-09');
INSERT INTO league.games VALUES (42, 4, NULL, 3, 5, '2023-12-15');
INSERT INTO league.games VALUES (43, 5, NULL, 3, 5, '2024-12-13');
INSERT INTO league.games VALUES (44, 3, NULL, 4, 6, '2022-12-13');
INSERT INTO league.games VALUES (45, 4, NULL, 4, 6, '2023-12-19');
INSERT INTO league.games VALUES (46, 5, NULL, 4, 6, '2024-12-17');
INSERT INTO league.games VALUES (47, 3, NULL, 5, 7, '2022-12-17');
INSERT INTO league.games VALUES (48, 4, NULL, 5, 7, '2023-12-23');
INSERT INTO league.games VALUES (49, 5, NULL, 5, 7, '2024-12-21');
INSERT INTO league.games VALUES (50, 3, NULL, 6, 8, '2022-12-21');
INSERT INTO league.games VALUES (51, 4, NULL, 6, 8, '2023-12-27');
INSERT INTO league.games VALUES (52, 5, NULL, 6, 8, '2024-12-25');
INSERT INTO league.games VALUES (53, 3, NULL, 7, 1, '2022-12-25');
INSERT INTO league.games VALUES (54, 4, NULL, 7, 1, '2023-12-31');
INSERT INTO league.games VALUES (55, 5, NULL, 7, 1, '2024-12-29');
INSERT INTO league.games VALUES (56, 3, NULL, 8, 2, '2022-12-29');
INSERT INTO league.games VALUES (57, 4, NULL, 8, 2, '2024-01-04');
INSERT INTO league.games VALUES (58, 5, NULL, 8, 2, '2025-01-02');


--
-- TOC entry 3966 (class 0 OID 19906)
-- Dependencies: 234
-- Data for Name: injuries; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.injuries VALUES (1, 11, 'Ankle sprain', 'Recovered', '2025-11-01', '2025-11-28');
INSERT INTO league.injuries VALUES (2, 22, 'Hip contusion', 'Recovered', '2025-12-20', '2026-01-10');
INSERT INTO league.injuries VALUES (3, 13, 'Knee soreness', 'Recovered', '2026-04-15', '2026-04-25');
INSERT INTO league.injuries VALUES (4, 26, 'Back tightness', 'Day-to-Day', '2026-11-24', NULL);
INSERT INTO league.injuries VALUES (5, 2, 'Hamstring strain', 'Out', '2026-11-18', NULL);
INSERT INTO league.injuries VALUES (6, 18, 'Calf strain', 'Out', '2026-11-15', '2026-12-10');
INSERT INTO league.injuries VALUES (7, 1, 'Knee soreness', 'Recovered', '2022-11-21', '2022-11-29');
INSERT INTO league.injuries VALUES (8, 2, 'Hamstring strain', 'Recovered', '2022-12-11', '2022-12-20');
INSERT INTO league.injuries VALUES (9, 3, 'Calf strain', 'Recovered', '2022-12-31', '2023-01-10');
INSERT INTO league.injuries VALUES (10, 4, 'Back tightness', 'Recovered', '2023-01-20', '2023-01-31');
INSERT INTO league.injuries VALUES (11, 5, 'Shoulder soreness', 'Recovered', '2023-02-09', '2023-02-21');
INSERT INTO league.injuries VALUES (12, 6, 'Groin strain', 'Recovered', '2023-03-01', '2023-03-14');
INSERT INTO league.injuries VALUES (13, 7, 'Wrist sprain', 'Recovered', '2023-03-21', '2023-04-04');
INSERT INTO league.injuries VALUES (14, 8, 'Foot contusion', 'Recovered', '2023-04-10', '2023-04-25');
INSERT INTO league.injuries VALUES (15, 9, 'Hip soreness', 'Recovered', '2023-04-30', '2023-05-16');
INSERT INTO league.injuries VALUES (16, 10, 'Ankle sprain', 'Recovered', '2023-05-20', '2023-06-06');
INSERT INTO league.injuries VALUES (17, 11, 'Knee soreness', 'Recovered', '2023-06-09', '2023-06-27');
INSERT INTO league.injuries VALUES (18, 12, 'Hamstring strain', 'Recovered', '2023-06-29', '2023-07-18');
INSERT INTO league.injuries VALUES (19, 13, 'Calf strain', 'Recovered', '2023-07-19', '2023-08-08');
INSERT INTO league.injuries VALUES (20, 14, 'Back tightness', 'Recovered', '2023-08-08', '2023-08-29');
INSERT INTO league.injuries VALUES (21, 15, 'Shoulder soreness', 'Recovered', '2023-08-28', '2023-09-04');
INSERT INTO league.injuries VALUES (22, 16, 'Groin strain', 'Recovered', '2023-09-17', '2023-09-25');
INSERT INTO league.injuries VALUES (23, 17, 'Wrist sprain', 'Recovered', '2023-10-07', '2023-10-16');
INSERT INTO league.injuries VALUES (24, 18, 'Foot contusion', 'Recovered', '2023-10-27', '2023-11-06');
INSERT INTO league.injuries VALUES (25, 19, 'Hip soreness', 'Recovered', '2023-11-16', '2023-11-27');
INSERT INTO league.injuries VALUES (26, 20, 'Ankle sprain', 'Recovered', '2023-12-06', '2023-12-18');
INSERT INTO league.injuries VALUES (27, 21, 'Knee soreness', 'Recovered', '2023-12-26', '2024-01-08');
INSERT INTO league.injuries VALUES (28, 22, 'Hamstring strain', 'Recovered', '2024-01-15', '2024-01-29');
INSERT INTO league.injuries VALUES (29, 23, 'Calf strain', 'Recovered', '2024-02-04', '2024-02-19');
INSERT INTO league.injuries VALUES (30, 24, 'Back tightness', 'Recovered', '2024-02-24', '2024-03-11');
INSERT INTO league.injuries VALUES (31, 25, 'Shoulder soreness', 'Recovered', '2024-03-15', '2024-04-01');
INSERT INTO league.injuries VALUES (32, 26, 'Groin strain', 'Recovered', '2024-04-04', '2024-04-22');
INSERT INTO league.injuries VALUES (33, 27, 'Wrist sprain', 'Recovered', '2024-04-24', '2024-05-13');
INSERT INTO league.injuries VALUES (34, 28, 'Foot contusion', 'Recovered', '2024-05-14', '2024-06-03');
INSERT INTO league.injuries VALUES (35, 29, 'Hip soreness', 'Recovered', '2024-06-03', '2024-06-24');
INSERT INTO league.injuries VALUES (36, 30, 'Ankle sprain', 'Recovered', '2024-06-23', '2024-06-30');
INSERT INTO league.injuries VALUES (37, 31, 'Knee soreness', 'Recovered', '2024-07-13', '2024-07-21');
INSERT INTO league.injuries VALUES (38, 32, 'Hamstring strain', 'Recovered', '2024-08-02', '2024-08-11');
INSERT INTO league.injuries VALUES (39, 33, 'Calf strain', 'Recovered', '2024-08-22', '2024-09-01');
INSERT INTO league.injuries VALUES (40, 34, 'Back tightness', 'Recovered', '2024-09-11', '2024-09-22');
INSERT INTO league.injuries VALUES (41, 35, 'Shoulder soreness', 'Recovered', '2024-10-01', '2024-10-13');
INSERT INTO league.injuries VALUES (42, 36, 'Groin strain', 'Recovered', '2024-10-21', '2024-11-03');
INSERT INTO league.injuries VALUES (43, 37, 'Wrist sprain', 'Recovered', '2024-11-10', '2024-11-24');
INSERT INTO league.injuries VALUES (44, 38, 'Foot contusion', 'Recovered', '2024-11-30', '2024-12-15');
INSERT INTO league.injuries VALUES (45, 39, 'Hip soreness', 'Recovered', '2024-12-20', '2025-01-05');
INSERT INTO league.injuries VALUES (46, 40, 'Ankle sprain', 'Recovered', '2025-01-09', '2025-01-26');
INSERT INTO league.injuries VALUES (47, 41, 'Knee soreness', 'Recovered', '2025-01-29', '2025-02-16');
INSERT INTO league.injuries VALUES (48, 42, 'Hamstring strain', 'Recovered', '2025-02-18', '2025-03-09');
INSERT INTO league.injuries VALUES (49, 43, 'Calf strain', 'Recovered', '2025-03-10', '2025-03-30');
INSERT INTO league.injuries VALUES (50, 44, 'Back tightness', 'Recovered', '2025-03-30', '2025-04-20');
INSERT INTO league.injuries VALUES (51, 45, 'Shoulder soreness', 'Out', '2026-11-16', '2026-12-12');
INSERT INTO league.injuries VALUES (52, 46, 'Groin strain', 'Out', '2026-11-18', NULL);
INSERT INTO league.injuries VALUES (53, 47, 'Wrist sprain', 'Day-to-Day', '2026-11-20', NULL);
INSERT INTO league.injuries VALUES (54, 48, 'Foot contusion', 'Day-to-Day', '2026-11-22', NULL);


--
-- TOC entry 3964 (class 0 OID 19870)
-- Dependencies: 232
-- Data for Name: player_game_stats; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.player_game_stats VALUES (1, 1, 37, 32, 8, 5, 1, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (1, 2, 35, 24, 6, 4, 2, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (1, 3, 33, 16, 4, 7, 2, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (1, 4, 26, 10, 11, 1, 0, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (1, 5, 38, 28, 3, 8, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (1, 6, 35, 22, 12, 3, 0, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (1, 7, 34, 15, 6, 2, 3, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (1, 8, 24, 11, 3, 2, 1, 0, 1, 2);
INSERT INTO league.player_game_stats VALUES (2, 25, 36, 26, 7, 9, 1, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (2, 26, 37, 30, 13, 2, 1, 4, 3, 2);
INSERT INTO league.player_game_stats VALUES (2, 27, 32, 18, 4, 5, 1, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (2, 28, 22, 9, 2, 6, 2, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (2, 17, 38, 31, 14, 10, 1, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (2, 18, 35, 21, 4, 7, 1, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (2, 19, 33, 17, 8, 3, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (2, 20, 25, 16, 3, 2, 1, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (3, 9, 39, 36, 13, 6, 1, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (3, 10, 37, 29, 4, 8, 1, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (3, 12, 28, 14, 10, 1, 0, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (3, 13, 36, 22, 6, 5, 2, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (3, 14, 35, 20, 11, 4, 1, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (3, 15, 34, 24, 4, 3, 1, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (3, 16, 24, 10, 2, 7, 2, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (4, 21, 38, 34, 5, 6, 3, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (4, 23, 36, 25, 6, 5, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (4, 24, 30, 15, 9, 2, 1, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (4, 29, 39, 33, 10, 9, 1, 0, 6, 4);
INSERT INTO league.player_game_stats VALUES (4, 30, 36, 24, 4, 6, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (4, 31, 31, 12, 7, 2, 1, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (4, 32, 23, 9, 8, 1, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (5, 1, 36, 29, 9, 6, 1, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (5, 2, 35, 26, 5, 3, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (5, 3, 34, 18, 4, 6, 1, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (5, 4, 27, 12, 10, 2, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (5, 14, 38, 24, 12, 4, 1, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (5, 15, 37, 27, 3, 5, 0, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (5, 16, 29, 16, 3, 6, 2, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (6, 21, 39, 31, 6, 7, 2, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (6, 22, 34, 19, 10, 2, 1, 4, 3, 1);
INSERT INTO league.player_game_stats VALUES (6, 23, 35, 22, 5, 4, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (6, 24, 26, 12, 7, 1, 0, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (6, 25, 38, 27, 8, 8, 1, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (6, 26, 37, 25, 14, 3, 1, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (6, 27, 33, 16, 4, 4, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (6, 28, 24, 11, 2, 5, 1, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (7, 21, 41, 35, 5, 8, 3, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (7, 22, 36, 21, 9, 3, 0, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (7, 23, 37, 20, 6, 5, 2, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (7, 24, 28, 14, 8, 2, 1, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (7, 17, 42, 34, 15, 11, 1, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (7, 18, 38, 23, 4, 6, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (7, 19, 34, 16, 7, 3, 1, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (7, 20, 24, 13, 3, 1, 0, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (8, 1, 40, 30, 10, 6, 1, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (8, 2, 39, 27, 6, 4, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (8, 3, 36, 19, 5, 7, 2, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (8, 4, 28, 11, 9, 1, 0, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (8, 21, 41, 33, 6, 7, 2, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (8, 22, 35, 18, 11, 2, 1, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (8, 23, 36, 21, 5, 4, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (8, 24, 25, 10, 6, 1, 0, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (9, 1, 36, 28, 8, 5, 1, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (9, 2, 34, 25, 5, 4, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (9, 3, 33, 17, 4, 6, 2, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (9, 4, 26, 13, 9, 2, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (9, 25, 35, 24, 7, 10, 1, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (9, 26, 36, 29, 12, 3, 1, 3, 3, 2);
INSERT INTO league.player_game_stats VALUES (9, 27, 32, 20, 5, 5, 1, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (9, 28, 25, 14, 3, 6, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (10, 17, 37, 29, 13, 11, 2, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (10, 18, 34, 24, 4, 7, 1, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (10, 19, 32, 18, 8, 2, 1, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (10, 20, 26, 15, 4, 2, 1, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (10, 29, 38, 35, 9, 8, 1, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (10, 30, 35, 22, 3, 6, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (10, 31, 31, 14, 7, 2, 1, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (10, 32, 24, 10, 9, 1, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (25, 46, 35, 29, 6, 2, 3, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (25, 45, 22, 10, 6, 4, 0, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (25, 21, 25, 10, 6, 7, 0, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (25, 20, 33, 15, 6, 9, 1, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (25, 47, 27, 24, 6, 9, 2, 1, 5, 0);
INSERT INTO league.player_game_stats VALUES (25, 48, 19, 19, 6, 7, 1, 2, 2, 0);
INSERT INTO league.player_game_stats VALUES (25, 22, 38, 29, 6, 5, 3, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (25, 23, 30, 24, 6, 3, 2, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (25, 49, 32, 14, 6, 5, 0, 3, 4, 0);
INSERT INTO league.player_game_stats VALUES (25, 17, 36, 30, 6, 6, 0, 3, 5, 0);
INSERT INTO league.player_game_stats VALUES (25, 24, 22, 19, 6, 1, 1, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (25, 18, 28, 25, 6, 4, 3, 0, 2, 0);
INSERT INTO league.player_game_stats VALUES (25, 19, 20, 20, 6, 2, 2, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (25, 50, 24, 9, 6, 3, 3, 0, 1, 0);
INSERT INTO league.player_game_stats VALUES (26, 52, 36, 10, 11, 2, 2, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (26, 21, 32, 21, 11, 1, 1, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (26, 26, 34, 20, 11, 9, 0, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (26, 48, 26, 30, 11, 1, 2, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (26, 22, 24, 16, 11, 8, 0, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (26, 23, 37, 11, 11, 6, 3, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (26, 49, 18, 25, 11, 8, 1, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (26, 53, 28, 29, 11, 9, 1, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (26, 28, 18, 10, 11, 5, 2, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (26, 27, 26, 15, 11, 7, 3, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (26, 25, 21, 25, 11, 2, 1, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (26, 24, 29, 30, 11, 4, 2, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (26, 51, 23, 15, 11, 4, 3, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (26, 50, 31, 20, 11, 6, 0, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (17, 10, 36, 25, 10, 5, 3, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (17, 42, 32, 9, 10, 4, 3, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (17, 41, 19, 14, 10, 6, 0, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (17, 16, 30, 19, 10, 2, 1, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (17, 40, 27, 19, 10, 8, 1, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (17, 39, 35, 24, 10, 1, 2, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (17, 43, 24, 28, 10, 2, 2, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (17, 14, 25, 29, 10, 6, 3, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (17, 15, 38, 24, 10, 4, 2, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (17, 11, 28, 20, 10, 3, 2, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (17, 13, 33, 10, 10, 8, 0, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (17, 9, 23, 30, 10, 7, 0, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (17, 44, 37, 23, 10, 9, 1, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (17, 12, 20, 15, 10, 1, 1, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (33, 1, 31, 30, 2, 8, 0, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (33, 55, 19, 24, 2, 8, 2, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (33, 33, 27, 14, 2, 7, 0, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (33, 2, 23, 25, 2, 6, 3, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (33, 34, 19, 9, 2, 5, 3, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (33, 3, 36, 20, 2, 4, 2, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (33, 30, 30, 29, 2, 4, 3, 0, 1, 4);
INSERT INTO league.player_game_stats VALUES (33, 56, 32, 19, 2, 6, 1, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (33, 31, 22, 24, 2, 2, 2, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (33, 35, 32, 28, 2, 3, 2, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (33, 54, 27, 29, 2, 1, 3, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (33, 32, 35, 19, 2, 9, 1, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (33, 4, 28, 15, 2, 2, 1, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (33, 29, 38, 10, 2, 6, 0, 3, 4, 4);
INSERT INTO league.player_game_stats VALUES (47, 46, 21, 31, 6, 5, 1, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (47, 45, 29, 12, 6, 7, 2, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (47, 52, 36, 25, 6, 2, 3, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (47, 20, 19, 17, 6, 3, 3, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (47, 26, 34, 11, 6, 9, 1, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (47, 47, 34, 26, 6, 3, 0, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (47, 53, 28, 20, 6, 9, 2, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (47, 28, 18, 25, 6, 5, 3, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (47, 17, 22, 8, 6, 9, 2, 3, 5, 1);
INSERT INTO league.player_game_stats VALUES (47, 27, 26, 30, 6, 7, 0, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (47, 25, 21, 16, 6, 2, 2, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (47, 18, 35, 27, 6, 7, 1, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (47, 51, 23, 30, 6, 4, 0, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (47, 19, 27, 22, 6, 5, 0, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (15, 10, 22, 27, 11, 8, 1, 0, 1, 0);
INSERT INTO league.player_game_stats VALUES (15, 36, 24, 17, 11, 1, 3, 2, 3, 0);
INSERT INTO league.player_game_stats VALUES (15, 41, 26, 16, 11, 9, 2, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (15, 7, 25, 18, 11, 5, 0, 1, 5, 0);
INSERT INTO league.player_game_stats VALUES (15, 40, 34, 21, 11, 2, 3, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (15, 5, 20, 28, 11, 9, 2, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (15, 39, 21, 26, 11, 4, 0, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (15, 8, 38, 13, 11, 3, 3, 2, 2, 0);
INSERT INTO league.player_game_stats VALUES (15, 11, 35, 22, 11, 6, 0, 1, 3, 0);
INSERT INTO league.player_game_stats VALUES (15, 38, 29, 31, 11, 6, 1, 0, 2, 0);
INSERT INTO league.player_game_stats VALUES (15, 37, 37, 12, 11, 8, 2, 3, 5, 0);
INSERT INTO league.player_game_stats VALUES (15, 6, 33, 23, 11, 7, 1, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (15, 9, 30, 8, 11, 1, 2, 3, 4, 0);
INSERT INTO league.player_game_stats VALUES (15, 12, 27, 17, 11, 4, 3, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (56, 55, 33, 13, 7, 5, 1, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (56, 36, 38, 12, 7, 7, 0, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (56, 7, 18, 13, 7, 2, 1, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (56, 5, 34, 23, 7, 6, 3, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (56, 30, 23, 18, 7, 1, 2, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (56, 8, 31, 8, 7, 9, 0, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (56, 56, 25, 8, 7, 3, 0, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (56, 38, 22, 26, 7, 3, 2, 2, 2, 3);
INSERT INTO league.player_game_stats VALUES (56, 37, 30, 31, 7, 5, 3, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (56, 31, 36, 13, 7, 8, 1, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (56, 54, 20, 18, 7, 7, 2, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (56, 6, 26, 18, 7, 4, 2, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (56, 32, 28, 8, 7, 6, 0, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (56, 29, 31, 23, 7, 3, 3, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (21, 46, 28, 9, 8, 8, 3, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (21, 45, 36, 14, 8, 1, 0, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (21, 42, 18, 29, 8, 7, 3, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (21, 20, 26, 19, 8, 6, 1, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (21, 47, 20, 28, 8, 6, 2, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (21, 16, 37, 15, 8, 5, 1, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (21, 43, 31, 24, 8, 5, 2, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (21, 14, 32, 25, 8, 9, 3, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (21, 15, 24, 20, 8, 7, 2, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (21, 17, 29, 10, 8, 3, 0, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (21, 13, 19, 30, 8, 2, 0, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (21, 18, 21, 29, 8, 1, 3, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (21, 44, 23, 19, 8, 3, 1, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (21, 19, 34, 24, 8, 8, 2, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (52, 21, 25, 19, 9, 7, 3, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (52, 55, 26, 17, 9, 2, 1, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (52, 48, 19, 28, 9, 7, 0, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (52, 22, 38, 14, 9, 5, 2, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (52, 23, 30, 9, 9, 3, 1, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (52, 49, 32, 23, 9, 5, 3, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (52, 30, 37, 22, 9, 7, 2, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (52, 56, 18, 12, 9, 9, 0, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (52, 24, 22, 28, 9, 1, 0, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (52, 31, 29, 17, 9, 5, 1, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (52, 54, 34, 22, 9, 4, 2, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (52, 32, 21, 12, 9, 3, 0, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (52, 50, 24, 18, 9, 3, 2, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (52, 29, 24, 27, 9, 9, 3, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (32, 1, 24, 19, 8, 5, 3, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (32, 55, 33, 13, 8, 5, 1, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (32, 33, 20, 27, 8, 4, 3, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (32, 2, 37, 14, 8, 3, 2, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (32, 34, 33, 22, 8, 2, 2, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (32, 3, 29, 9, 8, 1, 1, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (32, 30, 23, 18, 8, 1, 2, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (32, 56, 25, 8, 8, 3, 0, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (32, 31, 36, 13, 8, 8, 1, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (32, 35, 25, 17, 8, 9, 1, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (32, 54, 20, 18, 8, 7, 2, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (32, 32, 28, 8, 8, 6, 0, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (32, 4, 21, 28, 8, 8, 0, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (32, 29, 31, 23, 8, 3, 3, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (24, 46, 28, 18, 12, 8, 2, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (24, 45, 36, 23, 12, 1, 3, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (24, 21, 18, 23, 12, 4, 3, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (24, 20, 26, 28, 12, 6, 0, 0, 1, 2);
INSERT INTO league.player_game_stats VALUES (24, 47, 20, 13, 12, 6, 1, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (24, 48, 33, 8, 12, 4, 0, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (24, 22, 31, 18, 12, 2, 2, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (24, 23, 23, 13, 12, 9, 1, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (24, 49, 25, 27, 12, 2, 3, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (24, 17, 29, 19, 12, 3, 3, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (24, 24, 36, 8, 12, 7, 0, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (24, 18, 21, 14, 12, 1, 2, 2, 2, 2);
INSERT INTO league.player_game_stats VALUES (24, 19, 34, 9, 12, 8, 1, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (24, 50, 38, 22, 12, 9, 2, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (28, 52, 29, 8, 10, 8, 0, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (28, 21, 25, 19, 10, 7, 3, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (28, 26, 27, 18, 10, 6, 2, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (28, 48, 19, 28, 10, 7, 0, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (28, 22, 38, 14, 10, 5, 2, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (28, 23, 30, 9, 10, 3, 1, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (28, 49, 32, 23, 10, 5, 3, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (28, 53, 21, 27, 10, 6, 3, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (28, 28, 32, 8, 10, 2, 0, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (28, 27, 19, 13, 10, 4, 1, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (28, 25, 35, 23, 10, 8, 3, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (28, 24, 22, 28, 10, 1, 0, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (28, 51, 37, 13, 10, 1, 1, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (28, 50, 24, 18, 10, 3, 2, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (30, 52, 22, 30, 9, 5, 2, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (30, 55, 19, 15, 9, 8, 3, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (30, 26, 20, 16, 9, 3, 0, 2, 3, 0);
INSERT INTO league.player_game_stats VALUES (30, 53, 35, 25, 9, 3, 1, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (30, 30, 30, 20, 9, 4, 0, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (30, 28, 25, 30, 9, 8, 2, 0, 2, 0);
INSERT INTO league.player_game_stats VALUES (30, 27, 33, 11, 9, 1, 3, 3, 5, 0);
INSERT INTO league.player_game_stats VALUES (30, 56, 32, 10, 9, 6, 2, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (30, 25, 28, 21, 9, 5, 1, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (30, 31, 22, 15, 9, 2, 3, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (30, 51, 30, 11, 9, 7, 3, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (30, 54, 27, 20, 9, 1, 0, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (30, 32, 35, 10, 9, 9, 2, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (30, 29, 38, 25, 9, 6, 1, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (29, 52, 36, 19, 4, 2, 1, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (29, 55, 33, 28, 4, 5, 2, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (29, 26, 34, 29, 4, 9, 3, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (29, 53, 28, 14, 4, 9, 0, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (29, 30, 23, 9, 4, 1, 3, 0, 1, 2);
INSERT INTO league.player_game_stats VALUES (29, 28, 18, 19, 4, 5, 1, 2, 2, 2);
INSERT INTO league.player_game_stats VALUES (29, 27, 26, 24, 4, 7, 2, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (29, 56, 25, 23, 4, 3, 1, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (29, 25, 21, 10, 4, 2, 0, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (29, 31, 36, 28, 4, 8, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (29, 51, 23, 24, 4, 4, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (29, 54, 20, 9, 4, 7, 3, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (29, 32, 28, 23, 4, 6, 1, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (29, 29, 31, 14, 4, 3, 0, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (41, 10, 36, 25, 9, 5, 3, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (41, 46, 21, 13, 9, 5, 3, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (41, 45, 29, 18, 9, 7, 0, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (41, 20, 19, 23, 9, 3, 1, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (41, 47, 34, 8, 9, 3, 2, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (41, 41, 19, 14, 9, 6, 0, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (41, 40, 27, 19, 9, 8, 1, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (41, 39, 35, 24, 9, 1, 2, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (41, 17, 22, 14, 9, 9, 0, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (41, 11, 28, 20, 9, 3, 2, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (41, 18, 35, 9, 9, 7, 3, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (41, 9, 23, 30, 9, 7, 0, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (41, 19, 27, 28, 9, 5, 2, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (41, 12, 20, 15, 9, 1, 1, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (54, 1, 31, 21, 8, 8, 1, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (54, 52, 22, 30, 8, 5, 2, 0, 5, 2);
INSERT INTO league.player_game_stats VALUES (54, 26, 20, 16, 8, 3, 0, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (54, 33, 27, 29, 8, 7, 1, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (54, 2, 23, 16, 8, 6, 0, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (54, 34, 19, 24, 8, 5, 0, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (54, 3, 36, 11, 8, 4, 3, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (54, 53, 35, 25, 8, 3, 1, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (54, 28, 25, 30, 8, 8, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (54, 27, 33, 11, 8, 1, 3, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (54, 25, 28, 21, 8, 5, 1, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (54, 51, 30, 11, 8, 7, 3, 3, 3, 2);
INSERT INTO league.player_game_stats VALUES (54, 35, 32, 19, 8, 3, 3, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (54, 4, 28, 30, 8, 2, 2, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (36, 1, 31, 15, 6, 8, 3, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (36, 10, 22, 18, 6, 8, 2, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (36, 33, 27, 23, 6, 7, 3, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (36, 41, 26, 31, 6, 9, 3, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (36, 2, 23, 10, 6, 6, 2, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (36, 34, 19, 18, 6, 5, 2, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (36, 3, 36, 29, 6, 4, 1, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (36, 40, 34, 12, 6, 2, 0, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (36, 39, 21, 17, 6, 4, 1, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (36, 11, 35, 13, 6, 6, 1, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (36, 35, 32, 13, 6, 3, 1, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (36, 9, 30, 23, 6, 1, 3, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (36, 4, 28, 24, 6, 2, 0, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (36, 12, 27, 8, 6, 4, 0, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (53, 1, 24, 10, 3, 5, 0, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (53, 52, 36, 19, 3, 2, 1, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (53, 26, 34, 29, 3, 9, 3, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (53, 33, 20, 18, 3, 4, 0, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (53, 2, 37, 29, 3, 3, 3, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (53, 34, 33, 13, 3, 2, 3, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (53, 3, 29, 24, 3, 1, 2, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (53, 53, 28, 14, 3, 9, 0, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (53, 28, 18, 19, 3, 5, 1, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (53, 27, 26, 24, 3, 7, 2, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (53, 25, 21, 10, 3, 2, 0, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (53, 51, 23, 24, 3, 4, 2, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (53, 35, 25, 8, 3, 9, 2, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (53, 4, 21, 19, 3, 8, 1, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (23, 46, 21, 31, 7, 5, 1, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (23, 45, 29, 12, 7, 7, 2, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (23, 21, 32, 12, 7, 1, 2, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (23, 20, 19, 17, 7, 3, 3, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (23, 47, 34, 26, 7, 3, 0, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (23, 48, 26, 21, 7, 1, 3, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (23, 22, 24, 31, 7, 8, 1, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (23, 23, 37, 26, 7, 6, 0, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (23, 49, 18, 16, 7, 8, 2, 3, 4, 4);
INSERT INTO league.player_game_stats VALUES (23, 17, 22, 8, 7, 9, 2, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (23, 24, 29, 21, 7, 4, 3, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (23, 18, 35, 27, 7, 7, 1, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (23, 19, 27, 22, 7, 5, 0, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (23, 50, 31, 11, 7, 6, 1, 0, 1, 4);
INSERT INTO league.player_game_stats VALUES (44, 42, 32, 18, 2, 4, 2, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (44, 21, 32, 27, 2, 1, 3, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (44, 16, 30, 28, 2, 2, 0, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (44, 48, 26, 12, 2, 1, 0, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (44, 22, 24, 22, 2, 8, 2, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (44, 23, 37, 17, 2, 6, 1, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (44, 49, 18, 31, 2, 8, 3, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (44, 43, 24, 13, 2, 2, 1, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (44, 14, 25, 14, 2, 6, 2, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (44, 15, 38, 9, 2, 4, 1, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (44, 13, 33, 19, 2, 8, 3, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (44, 24, 29, 12, 2, 4, 0, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (44, 44, 37, 8, 2, 9, 0, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (44, 50, 31, 26, 2, 6, 2, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (43, 10, 29, 23, 8, 2, 1, 0, 1, 4);
INSERT INTO league.player_game_stats VALUES (43, 46, 35, 11, 8, 2, 1, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (43, 45, 22, 16, 8, 4, 2, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (43, 20, 33, 21, 8, 9, 3, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (43, 47, 27, 30, 8, 9, 0, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (43, 41, 33, 12, 8, 3, 2, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (43, 40, 20, 17, 8, 5, 3, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (43, 39, 28, 22, 8, 7, 0, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (43, 17, 36, 12, 8, 6, 2, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (43, 11, 21, 18, 8, 9, 0, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (43, 18, 28, 31, 8, 4, 1, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (43, 9, 37, 28, 8, 4, 2, 3, 4, 4);
INSERT INTO league.player_game_stats VALUES (43, 19, 20, 26, 8, 2, 0, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (43, 12, 34, 13, 8, 7, 3, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (35, 1, 24, 28, 12, 5, 2, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (35, 10, 36, 31, 12, 5, 1, 0, 1, 0);
INSERT INTO league.player_game_stats VALUES (35, 33, 20, 12, 12, 4, 2, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (35, 41, 19, 20, 12, 6, 2, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (35, 2, 37, 23, 12, 3, 1, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (35, 34, 33, 31, 12, 2, 1, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (35, 3, 29, 18, 12, 1, 0, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (35, 40, 27, 25, 12, 8, 3, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (35, 39, 35, 30, 12, 1, 0, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (35, 11, 28, 26, 12, 3, 0, 1, 3, 0);
INSERT INTO league.player_game_stats VALUES (35, 35, 25, 26, 12, 9, 0, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (35, 9, 23, 12, 12, 7, 2, 3, 4, 0);
INSERT INTO league.player_game_stats VALUES (35, 4, 21, 13, 12, 8, 3, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (35, 12, 20, 21, 12, 1, 3, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (20, 46, 21, 22, 3, 5, 2, 2, 3, 0);
INSERT INTO league.player_game_stats VALUES (20, 45, 29, 27, 3, 7, 3, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (20, 42, 32, 18, 3, 4, 2, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (20, 20, 19, 8, 3, 3, 0, 0, 1, 0);
INSERT INTO league.player_game_stats VALUES (20, 47, 34, 17, 3, 3, 1, 3, 5, 0);
INSERT INTO league.player_game_stats VALUES (20, 16, 30, 28, 3, 2, 0, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (20, 43, 24, 13, 3, 2, 1, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (20, 14, 25, 14, 3, 6, 2, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (20, 15, 38, 9, 3, 4, 1, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (20, 17, 22, 23, 3, 9, 3, 1, 5, 0);
INSERT INTO league.player_game_stats VALUES (20, 13, 33, 19, 3, 8, 3, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (20, 18, 35, 18, 3, 7, 2, 2, 2, 0);
INSERT INTO league.player_game_stats VALUES (20, 44, 37, 8, 3, 9, 0, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (20, 19, 27, 13, 3, 5, 1, 3, 4, 0);
INSERT INTO league.player_game_stats VALUES (27, 52, 22, 21, 5, 5, 3, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (27, 21, 18, 8, 5, 4, 2, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (27, 26, 20, 31, 5, 3, 1, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (27, 48, 33, 17, 5, 4, 3, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (27, 22, 31, 27, 5, 2, 1, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (27, 23, 23, 22, 5, 9, 0, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (27, 49, 25, 12, 5, 2, 2, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (27, 53, 35, 16, 5, 3, 2, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (27, 28, 25, 21, 5, 8, 3, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (27, 27, 33, 26, 5, 1, 0, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (27, 25, 28, 12, 5, 5, 2, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (27, 24, 36, 17, 5, 7, 3, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (27, 51, 30, 26, 5, 7, 0, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (27, 50, 38, 31, 5, 9, 1, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (11, 1, 24, 28, 2, 5, 2, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (11, 36, 38, 21, 2, 7, 3, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (11, 33, 20, 12, 2, 4, 2, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (11, 2, 37, 23, 2, 3, 1, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (11, 34, 33, 31, 2, 2, 1, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (11, 7, 18, 22, 2, 2, 0, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (11, 3, 29, 18, 2, 1, 0, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (11, 5, 34, 8, 2, 6, 2, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (11, 8, 31, 17, 2, 9, 3, 2, 2, 3);
INSERT INTO league.player_game_stats VALUES (11, 38, 22, 11, 2, 3, 1, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (11, 37, 30, 16, 2, 5, 2, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (11, 35, 25, 26, 2, 9, 0, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (11, 6, 26, 27, 2, 4, 1, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (11, 4, 21, 13, 2, 8, 3, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (39, 42, 18, 11, 10, 7, 1, 0, 5, 2);
INSERT INTO league.player_game_stats VALUES (39, 36, 24, 17, 10, 1, 3, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (39, 16, 37, 21, 10, 5, 3, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (39, 7, 25, 18, 10, 5, 0, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (39, 5, 20, 28, 10, 9, 2, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (39, 43, 31, 30, 10, 5, 0, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (39, 14, 32, 31, 10, 9, 1, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (39, 8, 38, 13, 10, 3, 3, 2, 2, 2);
INSERT INTO league.player_game_stats VALUES (39, 15, 24, 26, 10, 7, 0, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (39, 13, 19, 12, 10, 2, 2, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (39, 38, 29, 31, 10, 6, 1, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (39, 37, 37, 12, 10, 8, 2, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (39, 6, 33, 23, 10, 7, 1, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (39, 44, 23, 25, 10, 3, 3, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (57, 55, 19, 24, 12, 8, 2, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (57, 36, 24, 23, 12, 1, 1, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (57, 7, 25, 24, 12, 5, 2, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (57, 5, 20, 10, 12, 9, 0, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (57, 30, 30, 29, 12, 4, 3, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (57, 8, 38, 19, 12, 3, 1, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (57, 56, 32, 19, 12, 6, 1, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (57, 38, 29, 13, 12, 6, 3, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (57, 37, 37, 18, 12, 8, 0, 3, 5, 1);
INSERT INTO league.player_game_stats VALUES (57, 31, 22, 24, 12, 2, 2, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (57, 54, 27, 29, 12, 1, 3, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (57, 6, 33, 29, 12, 7, 3, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (57, 32, 35, 19, 12, 9, 1, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (57, 29, 38, 10, 12, 6, 0, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (31, 52, 29, 17, 3, 8, 3, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (31, 55, 26, 26, 3, 2, 0, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (31, 26, 27, 27, 3, 6, 1, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (31, 53, 21, 12, 3, 6, 2, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (31, 30, 37, 31, 3, 7, 1, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (31, 28, 32, 17, 3, 2, 3, 2, 2, 3);
INSERT INTO league.player_game_stats VALUES (31, 27, 19, 22, 3, 4, 0, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (31, 56, 18, 21, 3, 9, 3, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (31, 25, 35, 8, 3, 8, 2, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (31, 31, 29, 26, 3, 5, 0, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (31, 51, 37, 22, 3, 1, 0, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (31, 54, 34, 31, 3, 4, 1, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (31, 32, 21, 21, 3, 3, 3, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (31, 29, 24, 12, 3, 9, 2, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (34, 1, 38, 17, 7, 2, 1, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (34, 55, 26, 11, 7, 2, 3, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (34, 33, 34, 25, 7, 1, 1, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (34, 2, 30, 12, 7, 9, 0, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (34, 34, 26, 20, 7, 8, 0, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (34, 3, 22, 31, 7, 7, 3, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (34, 30, 37, 16, 7, 7, 0, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (34, 56, 18, 30, 7, 9, 2, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (34, 31, 29, 11, 7, 5, 3, 3, 3, 2);
INSERT INTO league.player_game_stats VALUES (34, 35, 18, 15, 7, 6, 3, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (34, 54, 34, 16, 7, 4, 0, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (34, 32, 21, 30, 7, 3, 2, 0, 5, 2);
INSERT INTO league.player_game_stats VALUES (34, 4, 35, 26, 7, 5, 2, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (34, 29, 24, 21, 7, 9, 1, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (12, 1, 31, 15, 7, 8, 3, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (12, 36, 24, 8, 7, 1, 0, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (12, 33, 27, 23, 7, 7, 3, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (12, 2, 23, 10, 7, 6, 2, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (12, 34, 19, 18, 7, 5, 2, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (12, 7, 25, 9, 7, 5, 1, 3, 5, 1);
INSERT INTO league.player_game_stats VALUES (12, 3, 36, 29, 7, 4, 1, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (12, 5, 20, 19, 7, 9, 3, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (12, 8, 38, 28, 7, 3, 0, 0, 2, 1);
INSERT INTO league.player_game_stats VALUES (12, 38, 29, 22, 7, 6, 2, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (12, 37, 37, 27, 7, 8, 3, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (12, 35, 32, 13, 7, 3, 1, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (12, 6, 33, 14, 7, 7, 2, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (12, 4, 28, 24, 7, 2, 0, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (18, 10, 22, 12, 4, 8, 0, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (18, 42, 18, 20, 4, 7, 0, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (18, 41, 26, 25, 4, 9, 1, 1, 3, 4);
INSERT INTO league.player_game_stats VALUES (18, 16, 37, 30, 4, 5, 2, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (18, 40, 34, 30, 4, 2, 2, 0, 1, 4);
INSERT INTO league.player_game_stats VALUES (18, 39, 21, 11, 4, 4, 3, 3, 4, 4);
INSERT INTO league.player_game_stats VALUES (18, 43, 31, 15, 4, 5, 3, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (18, 14, 32, 16, 4, 9, 0, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (18, 15, 24, 11, 4, 7, 3, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (18, 11, 35, 31, 4, 6, 3, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (18, 13, 19, 21, 4, 2, 1, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (18, 9, 30, 17, 4, 1, 1, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (18, 44, 23, 10, 4, 3, 2, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (18, 12, 27, 26, 4, 4, 2, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (46, 42, 25, 16, 12, 1, 0, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (46, 21, 25, 25, 12, 7, 1, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (46, 16, 23, 26, 12, 8, 2, 0, 3, 3);
INSERT INTO league.player_game_stats VALUES (46, 48, 19, 10, 12, 7, 2, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (46, 22, 38, 20, 12, 5, 0, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (46, 23, 30, 15, 12, 3, 3, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (46, 49, 32, 29, 12, 5, 1, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (46, 43, 38, 11, 12, 8, 3, 3, 2, 3);
INSERT INTO league.player_game_stats VALUES (46, 14, 18, 12, 12, 3, 0, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (46, 15, 31, 31, 12, 1, 3, 3, 1, 3);
INSERT INTO league.player_game_stats VALUES (46, 13, 26, 17, 12, 5, 1, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (46, 24, 22, 10, 12, 1, 2, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (46, 44, 30, 30, 12, 6, 2, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (46, 50, 24, 24, 12, 3, 0, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (40, 42, 25, 22, 4, 1, 2, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (40, 36, 31, 28, 4, 4, 0, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (40, 16, 23, 8, 4, 8, 0, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (40, 7, 32, 29, 4, 8, 1, 3, 5, 0);
INSERT INTO league.player_game_stats VALUES (40, 5, 27, 15, 4, 3, 3, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (40, 43, 38, 17, 4, 8, 1, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (40, 14, 18, 18, 4, 3, 2, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (40, 8, 24, 24, 4, 6, 0, 0, 2, 0);
INSERT INTO league.player_game_stats VALUES (40, 15, 31, 13, 4, 1, 1, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (40, 13, 26, 23, 4, 5, 3, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (40, 37, 23, 23, 4, 2, 3, 1, 5, 0);
INSERT INTO league.player_game_stats VALUES (40, 6, 19, 10, 4, 1, 2, 2, 3, 0);
INSERT INTO league.player_game_stats VALUES (40, 44, 30, 12, 4, 6, 0, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (13, 1, 38, 26, 12, 2, 0, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (13, 33, 34, 10, 12, 1, 0, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (13, 2, 30, 21, 12, 9, 3, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (13, 34, 26, 29, 12, 8, 3, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (13, 7, 32, 20, 12, 8, 2, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (13, 3, 22, 16, 12, 7, 2, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (13, 5, 27, 30, 12, 3, 0, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (13, 8, 24, 15, 12, 6, 1, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (13, 38, 36, 9, 12, 9, 3, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (13, 37, 23, 14, 12, 2, 0, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (13, 35, 18, 24, 12, 6, 2, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (13, 6, 19, 25, 12, 1, 3, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (13, 4, 35, 11, 12, 5, 1, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (19, 10, 29, 23, 9, 2, 1, 0, 1, 2);
INSERT INTO league.player_game_stats VALUES (19, 42, 25, 31, 9, 1, 1, 0, 5, 2);
INSERT INTO league.player_game_stats VALUES (19, 41, 33, 12, 9, 3, 2, 3, 3, 2);
INSERT INTO league.player_game_stats VALUES (19, 16, 23, 17, 9, 8, 3, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (19, 40, 20, 17, 9, 5, 3, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (19, 39, 28, 22, 9, 7, 0, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (19, 43, 38, 26, 9, 8, 0, 1, 2, 2);
INSERT INTO league.player_game_stats VALUES (19, 14, 18, 27, 9, 3, 1, 0, 4, 2);
INSERT INTO league.player_game_stats VALUES (19, 15, 31, 22, 9, 1, 0, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (19, 11, 21, 18, 9, 9, 0, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (19, 13, 26, 8, 9, 5, 2, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (19, 9, 37, 28, 9, 4, 2, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (19, 44, 30, 21, 9, 6, 3, 2, 4, 2);
INSERT INTO league.player_game_stats VALUES (19, 12, 34, 13, 9, 7, 3, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (37, 1, 38, 26, 11, 2, 0, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (37, 10, 29, 29, 11, 2, 3, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (37, 33, 34, 10, 11, 1, 0, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (37, 41, 33, 18, 11, 3, 0, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (37, 2, 30, 21, 11, 9, 3, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (37, 34, 26, 29, 11, 8, 3, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (37, 3, 22, 16, 11, 7, 2, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (37, 40, 20, 23, 11, 5, 1, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (37, 39, 28, 28, 11, 7, 2, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (37, 11, 21, 24, 11, 9, 2, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (37, 35, 18, 24, 11, 6, 2, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (37, 9, 37, 10, 11, 4, 0, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (37, 4, 35, 11, 11, 5, 1, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (37, 12, 34, 19, 11, 7, 1, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (55, 1, 38, 8, 2, 2, 2, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (55, 52, 29, 17, 2, 8, 3, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (55, 26, 27, 27, 2, 6, 1, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (55, 33, 34, 16, 2, 1, 2, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (55, 2, 30, 27, 2, 9, 1, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (55, 34, 26, 11, 2, 8, 1, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (55, 3, 22, 22, 2, 7, 0, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (55, 53, 21, 12, 2, 6, 2, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (55, 28, 32, 17, 2, 2, 3, 2, 2, 0);
INSERT INTO league.player_game_stats VALUES (55, 27, 19, 22, 2, 4, 0, 1, 5, 0);
INSERT INTO league.player_game_stats VALUES (55, 25, 35, 8, 2, 8, 2, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (55, 51, 37, 22, 2, 1, 0, 1, 3, 0);
INSERT INTO league.player_game_stats VALUES (55, 35, 18, 30, 2, 6, 0, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (55, 4, 35, 17, 2, 5, 3, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (38, 42, 32, 24, 5, 4, 0, 2, 5, 4);
INSERT INTO league.player_game_stats VALUES (38, 36, 38, 30, 5, 7, 2, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (38, 16, 30, 10, 5, 2, 2, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (38, 7, 18, 31, 5, 2, 3, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (38, 5, 34, 17, 5, 6, 1, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (38, 43, 24, 19, 5, 2, 3, 3, 2, 4);
INSERT INTO league.player_game_stats VALUES (38, 14, 25, 20, 5, 6, 0, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (38, 8, 31, 26, 5, 9, 2, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (38, 15, 38, 15, 5, 4, 3, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (38, 13, 33, 25, 5, 8, 1, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (38, 38, 22, 20, 5, 3, 0, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (38, 37, 30, 25, 5, 5, 1, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (38, 6, 26, 12, 5, 4, 0, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (38, 44, 37, 14, 5, 9, 2, 0, 4, 4);
INSERT INTO league.player_game_stats VALUES (48, 46, 28, 18, 11, 8, 2, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (48, 45, 36, 23, 11, 1, 3, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (48, 52, 22, 12, 11, 5, 0, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (48, 20, 26, 28, 11, 6, 0, 0, 1, 4);
INSERT INTO league.player_game_stats VALUES (48, 26, 20, 22, 11, 3, 2, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (48, 47, 20, 13, 11, 6, 1, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (48, 53, 35, 31, 11, 3, 3, 1, 2, 4);
INSERT INTO league.player_game_stats VALUES (48, 28, 25, 12, 11, 8, 0, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (48, 17, 29, 19, 11, 3, 3, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (48, 27, 33, 17, 11, 1, 1, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (48, 25, 28, 27, 11, 5, 3, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (48, 18, 21, 14, 11, 1, 2, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (48, 51, 30, 17, 11, 7, 1, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (48, 19, 34, 9, 11, 8, 1, 3, 4, 4);
INSERT INTO league.player_game_stats VALUES (50, 21, 32, 21, 10, 1, 1, 1, 3, 0);
INSERT INTO league.player_game_stats VALUES (50, 55, 33, 19, 10, 5, 3, 3, 1, 0);
INSERT INTO league.player_game_stats VALUES (50, 48, 26, 30, 10, 1, 2, 0, 2, 0);
INSERT INTO league.player_game_stats VALUES (50, 22, 24, 16, 10, 8, 0, 2, 5, 0);
INSERT INTO league.player_game_stats VALUES (50, 23, 37, 11, 10, 6, 3, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (50, 49, 18, 25, 10, 8, 1, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (50, 30, 23, 24, 10, 1, 0, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (50, 56, 25, 14, 10, 3, 2, 0, 3, 0);
INSERT INTO league.player_game_stats VALUES (50, 24, 29, 30, 10, 4, 2, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (50, 31, 36, 19, 10, 8, 3, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (50, 54, 20, 24, 10, 7, 0, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (50, 32, 28, 14, 10, 6, 2, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (50, 50, 31, 20, 10, 6, 0, 2, 1, 0);
INSERT INTO league.player_game_stats VALUES (50, 29, 31, 29, 10, 3, 1, 1, 4, 0);
INSERT INTO league.player_game_stats VALUES (51, 55, 19, 30, 4, 8, 0, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (51, 48, 33, 17, 4, 4, 3, 2, 2, 3);
INSERT INTO league.player_game_stats VALUES (51, 22, 31, 27, 4, 2, 1, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (51, 23, 23, 22, 4, 9, 0, 1, 2, 3);
INSERT INTO league.player_game_stats VALUES (51, 49, 25, 12, 4, 2, 2, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (51, 30, 30, 11, 4, 4, 1, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (51, 56, 32, 25, 4, 6, 3, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (51, 24, 36, 17, 4, 7, 3, 2, 4, 3);
INSERT INTO league.player_game_stats VALUES (51, 31, 22, 30, 4, 2, 0, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (51, 54, 27, 11, 4, 1, 1, 0, 4, 3);
INSERT INTO league.player_game_stats VALUES (51, 32, 35, 25, 4, 9, 3, 2, 5, 3);
INSERT INTO league.player_game_stats VALUES (51, 50, 38, 31, 4, 9, 1, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (51, 29, 38, 16, 4, 6, 2, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (42, 10, 22, 12, 3, 8, 0, 2, 1, 1);
INSERT INTO league.player_game_stats VALUES (42, 46, 28, 24, 3, 8, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (42, 45, 36, 29, 3, 1, 1, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (42, 47, 20, 19, 3, 6, 3, 3, 5, 1);
INSERT INTO league.player_game_stats VALUES (42, 41, 26, 25, 3, 9, 1, 1, 3, 1);
INSERT INTO league.player_game_stats VALUES (42, 40, 34, 30, 3, 2, 2, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (42, 39, 21, 11, 3, 4, 3, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (42, 17, 29, 25, 3, 3, 1, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (42, 11, 35, 31, 3, 6, 3, 3, 3, 1);
INSERT INTO league.player_game_stats VALUES (42, 18, 21, 20, 3, 1, 0, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (42, 9, 30, 17, 3, 1, 1, 1, 4, 1);
INSERT INTO league.player_game_stats VALUES (42, 19, 34, 15, 3, 8, 3, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (42, 12, 27, 26, 3, 4, 2, 0, 5, 1);
INSERT INTO league.player_game_stats VALUES (16, 10, 29, 14, 5, 2, 2, 2, 1, 3);
INSERT INTO league.player_game_stats VALUES (16, 41, 33, 27, 5, 3, 3, 1, 3, 3);
INSERT INTO league.player_game_stats VALUES (16, 7, 32, 29, 5, 8, 1, 3, 5, 3);
INSERT INTO league.player_game_stats VALUES (16, 40, 20, 8, 5, 5, 0, 0, 1, 3);
INSERT INTO league.player_game_stats VALUES (16, 5, 27, 15, 5, 3, 3, 1, 1, 3);
INSERT INTO league.player_game_stats VALUES (16, 39, 28, 13, 5, 7, 1, 3, 4, 3);
INSERT INTO league.player_game_stats VALUES (16, 8, 24, 24, 5, 6, 0, 0, 2, 3);
INSERT INTO league.player_game_stats VALUES (16, 11, 21, 9, 5, 9, 1, 3, 3, 3);
INSERT INTO league.player_game_stats VALUES (16, 38, 36, 18, 5, 9, 2, 2, 2, 3);
INSERT INTO league.player_game_stats VALUES (16, 37, 23, 23, 5, 2, 3, 1, 5, 3);
INSERT INTO league.player_game_stats VALUES (16, 6, 19, 10, 5, 1, 2, 2, 3, 3);
INSERT INTO league.player_game_stats VALUES (16, 9, 37, 19, 5, 4, 3, 1, 4, 3);
INSERT INTO league.player_game_stats VALUES (16, 12, 34, 28, 5, 7, 0, 0, 5, 3);
INSERT INTO league.player_game_stats VALUES (58, 55, 26, 11, 6, 2, 3, 3, 1, 4);
INSERT INTO league.player_game_stats VALUES (58, 36, 31, 10, 6, 4, 2, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (58, 7, 32, 11, 6, 8, 3, 3, 5, 4);
INSERT INTO league.player_game_stats VALUES (58, 5, 27, 21, 6, 3, 1, 1, 1, 4);
INSERT INTO league.player_game_stats VALUES (58, 30, 37, 16, 6, 7, 0, 2, 1, 4);
INSERT INTO league.player_game_stats VALUES (58, 8, 24, 30, 6, 6, 2, 0, 2, 4);
INSERT INTO league.player_game_stats VALUES (58, 56, 18, 30, 6, 9, 2, 0, 3, 4);
INSERT INTO league.player_game_stats VALUES (58, 38, 36, 24, 6, 9, 0, 2, 2, 4);
INSERT INTO league.player_game_stats VALUES (58, 37, 23, 29, 6, 2, 1, 1, 5, 4);
INSERT INTO league.player_game_stats VALUES (58, 31, 29, 11, 6, 5, 3, 3, 3, 4);
INSERT INTO league.player_game_stats VALUES (58, 54, 34, 16, 6, 4, 0, 2, 4, 4);
INSERT INTO league.player_game_stats VALUES (58, 6, 19, 16, 6, 1, 0, 2, 3, 4);
INSERT INTO league.player_game_stats VALUES (58, 32, 21, 30, 6, 3, 2, 0, 5, 4);
INSERT INTO league.player_game_stats VALUES (58, 29, 24, 21, 6, 9, 1, 1, 4, 4);
INSERT INTO league.player_game_stats VALUES (49, 46, 35, 29, 5, 2, 3, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (49, 45, 22, 10, 5, 4, 0, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (49, 52, 29, 23, 5, 8, 1, 2, 5, 2);
INSERT INTO league.player_game_stats VALUES (49, 20, 33, 15, 5, 9, 1, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (49, 26, 27, 9, 5, 6, 3, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (49, 47, 27, 24, 5, 9, 2, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (49, 53, 21, 18, 5, 6, 0, 3, 2, 2);
INSERT INTO league.player_game_stats VALUES (49, 28, 32, 23, 5, 2, 1, 2, 2, 2);
INSERT INTO league.player_game_stats VALUES (49, 17, 36, 30, 5, 6, 0, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (49, 27, 19, 28, 5, 4, 2, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (49, 25, 35, 14, 5, 8, 0, 3, 1, 2);
INSERT INTO league.player_game_stats VALUES (49, 18, 28, 25, 5, 4, 3, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (49, 51, 37, 28, 5, 1, 2, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (49, 19, 20, 20, 5, 2, 2, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (22, 46, 35, 20, 2, 2, 0, 2, 3, 1);
INSERT INTO league.player_game_stats VALUES (22, 45, 22, 25, 2, 4, 1, 1, 1, 1);
INSERT INTO league.player_game_stats VALUES (22, 42, 25, 16, 2, 1, 0, 2, 5, 1);
INSERT INTO league.player_game_stats VALUES (22, 20, 33, 30, 2, 9, 2, 0, 1, 1);
INSERT INTO league.player_game_stats VALUES (22, 47, 27, 15, 2, 9, 3, 3, 5, 1);
INSERT INTO league.player_game_stats VALUES (22, 16, 23, 26, 2, 8, 2, 0, 3, 1);
INSERT INTO league.player_game_stats VALUES (22, 43, 38, 11, 2, 8, 3, 3, 2, 1);
INSERT INTO league.player_game_stats VALUES (22, 14, 18, 12, 2, 3, 0, 2, 4, 1);
INSERT INTO league.player_game_stats VALUES (22, 15, 31, 31, 2, 1, 3, 3, 1, 1);
INSERT INTO league.player_game_stats VALUES (22, 17, 36, 21, 2, 6, 1, 1, 5, 1);
INSERT INTO league.player_game_stats VALUES (22, 13, 26, 17, 2, 5, 1, 1, 2, 1);
INSERT INTO league.player_game_stats VALUES (22, 18, 28, 16, 2, 4, 0, 2, 2, 1);
INSERT INTO league.player_game_stats VALUES (22, 44, 30, 30, 2, 6, 2, 0, 4, 1);
INSERT INTO league.player_game_stats VALUES (22, 19, 20, 11, 2, 2, 3, 3, 4, 1);
INSERT INTO league.player_game_stats VALUES (45, 42, 18, 29, 7, 7, 3, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (45, 21, 18, 14, 7, 4, 0, 3, 3, 0);
INSERT INTO league.player_game_stats VALUES (45, 16, 37, 15, 7, 5, 1, 2, 3, 0);
INSERT INTO league.player_game_stats VALUES (45, 48, 33, 23, 7, 4, 1, 2, 2, 0);
INSERT INTO league.player_game_stats VALUES (45, 22, 31, 9, 7, 2, 3, 0, 5, 0);
INSERT INTO league.player_game_stats VALUES (45, 23, 23, 28, 7, 9, 2, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (45, 49, 25, 18, 7, 2, 0, 3, 4, 0);
INSERT INTO league.player_game_stats VALUES (45, 43, 31, 24, 7, 5, 2, 1, 2, 0);
INSERT INTO league.player_game_stats VALUES (45, 14, 32, 25, 7, 9, 3, 0, 4, 0);
INSERT INTO league.player_game_stats VALUES (45, 15, 24, 20, 7, 7, 2, 1, 1, 0);
INSERT INTO league.player_game_stats VALUES (45, 13, 19, 30, 7, 2, 0, 3, 2, 0);
INSERT INTO league.player_game_stats VALUES (45, 24, 36, 23, 7, 7, 1, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (45, 44, 23, 19, 7, 3, 1, 2, 4, 0);
INSERT INTO league.player_game_stats VALUES (45, 50, 38, 13, 7, 9, 3, 0, 1, 0);
INSERT INTO league.player_game_stats VALUES (14, 10, 36, 16, 6, 5, 0, 2, 1, 2);
INSERT INTO league.player_game_stats VALUES (14, 36, 38, 30, 6, 7, 2, 0, 3, 2);
INSERT INTO league.player_game_stats VALUES (14, 41, 19, 29, 6, 6, 1, 1, 3, 2);
INSERT INTO league.player_game_stats VALUES (14, 7, 18, 31, 6, 2, 3, 3, 5, 2);
INSERT INTO league.player_game_stats VALUES (14, 40, 27, 10, 6, 8, 2, 0, 1, 2);
INSERT INTO league.player_game_stats VALUES (14, 5, 34, 17, 6, 6, 1, 1, 1, 2);
INSERT INTO league.player_game_stats VALUES (14, 39, 35, 15, 6, 1, 3, 3, 4, 2);
INSERT INTO league.player_game_stats VALUES (14, 8, 31, 26, 6, 9, 2, 0, 2, 2);
INSERT INTO league.player_game_stats VALUES (14, 11, 28, 11, 6, 3, 3, 3, 3, 2);
INSERT INTO league.player_game_stats VALUES (14, 38, 22, 20, 6, 3, 0, 2, 2, 2);
INSERT INTO league.player_game_stats VALUES (14, 37, 30, 25, 6, 5, 1, 1, 5, 2);
INSERT INTO league.player_game_stats VALUES (14, 6, 26, 12, 6, 4, 0, 2, 3, 2);
INSERT INTO league.player_game_stats VALUES (14, 9, 23, 21, 6, 7, 1, 1, 4, 2);
INSERT INTO league.player_game_stats VALUES (14, 12, 20, 30, 6, 1, 2, 0, 5, 2);


--
-- TOC entry 3959 (class 0 OID 19784)
-- Dependencies: 227
-- Data for Name: players; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.players VALUES (1, 1, 'Jayson Tatum', 'SF', 0, 203, '1998-03-03');
INSERT INTO league.players VALUES (2, 1, 'Jaylen Brown', 'SG', 7, 198, '1996-10-24');
INSERT INTO league.players VALUES (3, 1, 'Derrick White', 'PG', 9, 193, '1994-07-02');
INSERT INTO league.players VALUES (4, 1, 'Marcus Hale', 'C', 42, 211, '2001-05-14');
INSERT INTO league.players VALUES (5, 2, 'Jalen Brunson', 'PG', 11, 188, '1996-08-31');
INSERT INTO league.players VALUES (6, 2, 'Karl-Anthony Towns', 'C', 32, 213, '1995-11-15');
INSERT INTO league.players VALUES (7, 2, 'OG Anunoby', 'SF', 8, 201, '1997-07-17');
INSERT INTO league.players VALUES (8, 2, 'Devon Brooks', 'SG', 14, 196, '2002-02-19');
INSERT INTO league.players VALUES (9, 3, 'Giannis Antetokounmpo', 'PF', 34, 211, '1994-12-06');
INSERT INTO league.players VALUES (10, 3, 'Damian Lillard', 'PG', 0, 188, '1990-07-15');
INSERT INTO league.players VALUES (11, 3, 'Khris Middleton', 'SF', 22, 201, '1991-08-12');
INSERT INTO league.players VALUES (12, 3, 'Viktor Kovalenko', 'C', 55, 214, '2003-09-10');
INSERT INTO league.players VALUES (13, 4, 'Jimmy Butler', 'SF', 22, 201, '1989-09-14');
INSERT INTO league.players VALUES (14, 4, 'Bam Adebayo', 'C', 13, 206, '1997-07-18');
INSERT INTO league.players VALUES (15, 4, 'Tyler Herro', 'SG', 14, 196, '2000-01-20');
INSERT INTO league.players VALUES (16, 4, 'Mateo Alvarez', 'PG', 5, 190, '2002-11-04');
INSERT INTO league.players VALUES (17, 5, 'Nikola Jokic', 'C', 15, 211, '1995-02-19');
INSERT INTO league.players VALUES (18, 5, 'Jamal Murray', 'PG', 27, 193, '1997-02-23');
INSERT INTO league.players VALUES (19, 5, 'Aaron Gordon', 'PF', 50, 203, '1995-09-16');
INSERT INTO league.players VALUES (20, 5, 'Caleb Thornton', 'SG', 3, 197, '2001-08-22');
INSERT INTO league.players VALUES (21, 6, 'Shai Gilgeous-Alexander', 'PG', 2, 198, '1998-07-12');
INSERT INTO league.players VALUES (22, 6, 'Chet Holmgren', 'C', 7, 216, '2002-05-01');
INSERT INTO league.players VALUES (23, 6, 'Jalen Williams', 'SF', 8, 196, '2001-04-14');
INSERT INTO league.players VALUES (24, 6, 'Elijah Vance', 'PF', 24, 206, '2003-01-30');
INSERT INTO league.players VALUES (25, 7, 'LeBron James', 'SF', 23, 206, '1984-12-30');
INSERT INTO league.players VALUES (26, 7, 'Anthony Davis', 'C', 3, 208, '1993-03-11');
INSERT INTO league.players VALUES (27, 7, 'Austin Reaves', 'SG', 15, 196, '1998-05-29');
INSERT INTO league.players VALUES (28, 7, 'Noah Sterling', 'PG', 12, 191, '2002-06-18');
INSERT INTO league.players VALUES (29, 8, 'Luka Doncic', 'PG', 77, 201, '1999-02-28');
INSERT INTO league.players VALUES (30, 8, 'Kyrie Irving', 'SG', 11, 188, '1992-03-23');
INSERT INTO league.players VALUES (31, 8, 'PJ Washington', 'PF', 25, 201, '1998-08-23');
INSERT INTO league.players VALUES (32, 8, 'Lukas Novak', 'C', 41, 212, '2003-04-07');
INSERT INTO league.players VALUES (33, 1, 'Jrue Holiday', 'PG', 4, 193, '1990-06-12');
INSERT INTO league.players VALUES (34, 1, 'Kristaps Porzingis', 'C', 8, 218, '1995-08-02');
INSERT INTO league.players VALUES (35, 1, 'Sam Hauser', 'SF', 30, 201, '1997-12-08');
INSERT INTO league.players VALUES (36, 2, 'Josh Hart', 'SG', 3, 193, '1995-03-06');
INSERT INTO league.players VALUES (37, 2, 'Mikal Bridges', 'SF', 25, 198, '1996-08-30');
INSERT INTO league.players VALUES (38, 2, 'Mitchell Robinson', 'C', 23, 213, '1998-04-01');
INSERT INTO league.players VALUES (39, 3, 'Brook Lopez', 'C', 11, 216, '1988-04-01');
INSERT INTO league.players VALUES (40, 3, 'Bobby Portis', 'PF', 9, 208, '1995-02-10');
INSERT INTO league.players VALUES (41, 3, 'Gary Trent Jr.', 'SG', 5, 196, '1999-01-18');
INSERT INTO league.players VALUES (42, 4, 'Terry Rozier', 'PG', 2, 185, '1994-03-17');
INSERT INTO league.players VALUES (43, 4, 'Jaime Jaquez Jr.', 'SF', 11, 198, '2001-02-18');
INSERT INTO league.players VALUES (44, 4, 'Kevin Love', 'PF', 42, 203, '1988-09-07');
INSERT INTO league.players VALUES (45, 5, 'Michael Porter Jr.', 'SF', 1, 208, '1998-06-29');
INSERT INTO league.players VALUES (46, 5, 'Christian Braun', 'SG', 0, 198, '2001-04-17');
INSERT INTO league.players VALUES (47, 5, 'Russell Westbrook', 'PG', 4, 193, '1988-11-12');
INSERT INTO league.players VALUES (48, 6, 'Luguentz Dort', 'SG', 5, 193, '1999-04-19');
INSERT INTO league.players VALUES (49, 6, 'Alex Caruso', 'PG', 9, 196, '1994-02-28');
INSERT INTO league.players VALUES (50, 6, 'Isaiah Hartenstein', 'C', 55, 213, '1998-05-05');
INSERT INTO league.players VALUES (51, 7, 'Rui Hachimura', 'PF', 28, 203, '1998-02-08');
INSERT INTO league.players VALUES (52, 7, 'D''Angelo Russell', 'PG', 1, 191, '1996-02-23');
INSERT INTO league.players VALUES (53, 7, 'Jaxson Hayes', 'C', 11, 213, '2000-05-23');
INSERT INTO league.players VALUES (54, 8, 'Klay Thompson', 'SG', 31, 198, '1990-02-08');
INSERT INTO league.players VALUES (55, 8, 'Dereck Lively II', 'C', 2, 216, '2004-02-12');
INSERT INTO league.players VALUES (56, 8, 'Daniel Gafford', 'C', 21, 208, '1998-10-01');


--
-- TOC entry 3961 (class 0 OID 19809)
-- Dependencies: 229
-- Data for Name: playoff_series; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.playoff_series VALUES (1, 1, 4, 1, 1);
INSERT INTO league.playoff_series VALUES (2, 1, 7, 6, 1);
INSERT INTO league.playoff_series VALUES (3, 1, 5, 6, 3);
INSERT INTO league.playoff_series VALUES (4, 1, 6, 1, 4);
INSERT INTO league.playoff_series VALUES (5, 1, 2, 1, 3);


--
-- TOC entry 3957 (class 0 OID 19770)
-- Dependencies: 225
-- Data for Name: seasons; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.seasons VALUES (1, '2025-26', '2025-10-21', '2026-06-21');
INSERT INTO league.seasons VALUES (2, '2026-27', '2026-10-20', '2027-06-20');
INSERT INTO league.seasons VALUES (3, '2022-23', '2022-10-18', '2023-06-12');
INSERT INTO league.seasons VALUES (4, '2023-24', '2023-10-24', '2024-06-17');
INSERT INTO league.seasons VALUES (5, '2024-25', '2024-10-22', '2025-06-22');


--
-- TOC entry 3955 (class 0 OID 19749)
-- Dependencies: 223
-- Data for Name: teams; Type: TABLE DATA; Schema: league; Owner: postgres
--

INSERT INTO league.teams VALUES (1, 1, 'Boston Celtics', 'Boston', 'BOS');
INSERT INTO league.teams VALUES (2, 1, 'New York Knicks', 'New York', 'NYK');
INSERT INTO league.teams VALUES (3, 2, 'Milwaukee Bucks', 'Milwaukee', 'MIL');
INSERT INTO league.teams VALUES (4, 3, 'Miami Heat', 'Miami', 'MIA');
INSERT INTO league.teams VALUES (5, 4, 'Denver Nuggets', 'Denver', 'DEN');
INSERT INTO league.teams VALUES (6, 4, 'Oklahoma City Thunder', 'Oklahoma City', 'OKC');
INSERT INTO league.teams VALUES (7, 5, 'Los Angeles Lakers', 'Los Angeles', 'LAL');
INSERT INTO league.teams VALUES (8, 6, 'Dallas Mavericks', 'Dallas', 'DAL');


--
-- TOC entry 3982 (class 0 OID 0)
-- Dependencies: 235
-- Name: disciplinary_actions_action_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.disciplinary_actions_action_id_seq', 5, true);


--
-- TOC entry 3983 (class 0 OID 0)
-- Dependencies: 220
-- Name: divisions_division_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.divisions_division_id_seq', 6, true);


--
-- TOC entry 3984 (class 0 OID 0)
-- Dependencies: 230
-- Name: games_game_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.games_game_id_seq', 59, true);


--
-- TOC entry 3985 (class 0 OID 0)
-- Dependencies: 233
-- Name: injuries_injury_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.injuries_injury_id_seq', 54, true);


--
-- TOC entry 3986 (class 0 OID 0)
-- Dependencies: 226
-- Name: players_player_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.players_player_id_seq', 56, true);


--
-- TOC entry 3987 (class 0 OID 0)
-- Dependencies: 228
-- Name: playoff_series_series_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.playoff_series_series_id_seq', 5, true);


--
-- TOC entry 3988 (class 0 OID 0)
-- Dependencies: 224
-- Name: seasons_season_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.seasons_season_id_seq', 5, true);


--
-- TOC entry 3989 (class 0 OID 0)
-- Dependencies: 222
-- Name: teams_team_id_seq; Type: SEQUENCE SET; Schema: league; Owner: postgres
--

SELECT pg_catalog.setval('league.teams_team_id_seq', 8, true);


--
-- TOC entry 3785 (class 2606 OID 19937)
-- Name: disciplinary_actions disciplinary_actions_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.disciplinary_actions
    ADD CONSTRAINT disciplinary_actions_pkey PRIMARY KEY (action_id);


--
-- TOC entry 3759 (class 2606 OID 19747)
-- Name: divisions divisions_name_key; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.divisions
    ADD CONSTRAINT divisions_name_key UNIQUE (name);


--
-- TOC entry 3761 (class 2606 OID 19745)
-- Name: divisions divisions_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.divisions
    ADD CONSTRAINT divisions_pkey PRIMARY KEY (division_id);


--
-- TOC entry 3779 (class 2606 OID 19849)
-- Name: games games_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games
    ADD CONSTRAINT games_pkey PRIMARY KEY (game_id);


--
-- TOC entry 3783 (class 2606 OID 19918)
-- Name: injuries injuries_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.injuries
    ADD CONSTRAINT injuries_pkey PRIMARY KEY (injury_id);


--
-- TOC entry 3781 (class 2606 OID 19894)
-- Name: player_game_stats player_game_stats_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.player_game_stats
    ADD CONSTRAINT player_game_stats_pkey PRIMARY KEY (game_id, player_id);


--
-- TOC entry 3773 (class 2606 OID 19802)
-- Name: players players_jersey_number_team_id_key; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.players
    ADD CONSTRAINT players_jersey_number_team_id_key UNIQUE (jersey_number, team_id);


--
-- TOC entry 3775 (class 2606 OID 19800)
-- Name: players players_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.players
    ADD CONSTRAINT players_pkey PRIMARY KEY (player_id);


--
-- TOC entry 3777 (class 2606 OID 19821)
-- Name: playoff_series playoff_series_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.playoff_series
    ADD CONSTRAINT playoff_series_pkey PRIMARY KEY (series_id);


--
-- TOC entry 3769 (class 2606 OID 19782)
-- Name: seasons seasons_label_key; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.seasons
    ADD CONSTRAINT seasons_label_key UNIQUE (label);


--
-- TOC entry 3771 (class 2606 OID 19780)
-- Name: seasons seasons_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.seasons
    ADD CONSTRAINT seasons_pkey PRIMARY KEY (season_id);


--
-- TOC entry 3763 (class 2606 OID 19763)
-- Name: teams teams_abbreviation_key; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.teams
    ADD CONSTRAINT teams_abbreviation_key UNIQUE (abbreviation);


--
-- TOC entry 3765 (class 2606 OID 19761)
-- Name: teams teams_name_key; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.teams
    ADD CONSTRAINT teams_name_key UNIQUE (name);


--
-- TOC entry 3767 (class 2606 OID 19759)
-- Name: teams teams_pkey; Type: CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.teams
    ADD CONSTRAINT teams_pkey PRIMARY KEY (team_id);


--
-- TOC entry 3800 (class 2620 OID 19966)
-- Name: games trg_validate_game_schedule; Type: TRIGGER; Schema: league; Owner: postgres
--

CREATE TRIGGER trg_validate_game_schedule BEFORE INSERT OR UPDATE ON league.games FOR EACH ROW EXECUTE FUNCTION league.fn_validate_game_schedule();


--
-- TOC entry 3801 (class 2620 OID 19964)
-- Name: player_game_stats trg_validate_player_game_stats; Type: TRIGGER; Schema: league; Owner: postgres
--

CREATE TRIGGER trg_validate_player_game_stats BEFORE INSERT OR UPDATE ON league.player_game_stats FOR EACH ROW EXECUTE FUNCTION league.fn_validate_player_game_stats();


--
-- TOC entry 3798 (class 2606 OID 19943)
-- Name: disciplinary_actions disciplinary_actions_game_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.disciplinary_actions
    ADD CONSTRAINT disciplinary_actions_game_id_fkey FOREIGN KEY (game_id) REFERENCES league.games(game_id) ON UPDATE CASCADE ON DELETE SET NULL;


--
-- TOC entry 3799 (class 2606 OID 19938)
-- Name: disciplinary_actions disciplinary_actions_player_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.disciplinary_actions
    ADD CONSTRAINT disciplinary_actions_player_id_fkey FOREIGN KEY (player_id) REFERENCES league.players(player_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- TOC entry 3791 (class 2606 OID 19865)
-- Name: games games_away_team_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games
    ADD CONSTRAINT games_away_team_id_fkey FOREIGN KEY (away_team_id) REFERENCES league.teams(team_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3792 (class 2606 OID 19860)
-- Name: games games_home_team_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games
    ADD CONSTRAINT games_home_team_id_fkey FOREIGN KEY (home_team_id) REFERENCES league.teams(team_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3793 (class 2606 OID 19850)
-- Name: games games_season_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games
    ADD CONSTRAINT games_season_id_fkey FOREIGN KEY (season_id) REFERENCES league.seasons(season_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3794 (class 2606 OID 19855)
-- Name: games games_series_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.games
    ADD CONSTRAINT games_series_id_fkey FOREIGN KEY (series_id) REFERENCES league.playoff_series(series_id) ON UPDATE CASCADE ON DELETE SET NULL;


--
-- TOC entry 3797 (class 2606 OID 19919)
-- Name: injuries injuries_player_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.injuries
    ADD CONSTRAINT injuries_player_id_fkey FOREIGN KEY (player_id) REFERENCES league.players(player_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- TOC entry 3795 (class 2606 OID 19895)
-- Name: player_game_stats player_game_stats_game_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.player_game_stats
    ADD CONSTRAINT player_game_stats_game_id_fkey FOREIGN KEY (game_id) REFERENCES league.games(game_id) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- TOC entry 3796 (class 2606 OID 19900)
-- Name: player_game_stats player_game_stats_player_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.player_game_stats
    ADD CONSTRAINT player_game_stats_player_id_fkey FOREIGN KEY (player_id) REFERENCES league.players(player_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3787 (class 2606 OID 19803)
-- Name: players players_team_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.players
    ADD CONSTRAINT players_team_id_fkey FOREIGN KEY (team_id) REFERENCES league.teams(team_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3788 (class 2606 OID 19832)
-- Name: playoff_series playoff_series_high_seed_team_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.playoff_series
    ADD CONSTRAINT playoff_series_high_seed_team_id_fkey FOREIGN KEY (high_seed_team_id) REFERENCES league.teams(team_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3789 (class 2606 OID 19827)
-- Name: playoff_series playoff_series_low_seed_team_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.playoff_series
    ADD CONSTRAINT playoff_series_low_seed_team_id_fkey FOREIGN KEY (low_seed_team_id) REFERENCES league.teams(team_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3790 (class 2606 OID 19822)
-- Name: playoff_series playoff_series_season_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.playoff_series
    ADD CONSTRAINT playoff_series_season_id_fkey FOREIGN KEY (season_id) REFERENCES league.seasons(season_id) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- TOC entry 3786 (class 2606 OID 19764)
-- Name: teams teams_division_id_fkey; Type: FK CONSTRAINT; Schema: league; Owner: postgres
--

ALTER TABLE ONLY league.teams
    ADD CONSTRAINT teams_division_id_fkey FOREIGN KEY (division_id) REFERENCES league.divisions(division_id) ON UPDATE CASCADE ON DELETE RESTRICT;


-- Completed on 2026-12-05 22:31:06 MSK

--
-- PostgreSQL database dump complete
--

\unrestrict heze1nOzE191vcwaED7VWofflvZXMrG98lMf2AZQKGoK715TNyeufLgjBiHGfaq

