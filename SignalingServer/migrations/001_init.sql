-- QuickDesk Signaling Server — canonical v1 schema
--
-- NOTE: tables are auto-created by GORM AutoMigrate on startup; this file
-- is the single source of truth for column types/indexes/defaults and is
-- what you'd run by hand on a fresh PostgreSQL instance.
--
-- The schema follows docs/dev/信令服务器API重构方案.md §4 exactly.
-- Cross-cutting design rules to keep in mind:
--   * `devices.online` is INTENTIONALLY ABSENT — online state is derived
--     from Redis presence keys (`qd:presence:device:{id}:hb` and
--     `qd:presence:device:{id}:ws:*`).
--   * `devices.logged_in_intent` only flips on explicit user actions
--     (bind / unbind / session logout); WebSocket churn never touches it.
--   * `devices.device_secret_hash` stores argon2id(device_secret); the
--     plaintext secret is only returned to the host once, at provision.
--   * Auth tokens (access, refresh, admin sessions, SMS codes, signal
--     tokens, rate-limit counters) live entirely in Redis — no DB rows.

-- ---------------------------------------------------------------
-- Businesses (customers of this server) and their app keys
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS businesses (
    id                BIGSERIAL PRIMARY KEY,
    name              VARCHAR(100) UNIQUE NOT NULL,
    status            BOOLEAN      NOT NULL DEFAULT TRUE,   -- FALSE = turned off, every request refused
    device_limit      INTEGER,                              -- NULL = no limit
    allow_support     BOOLEAN      NOT NULL DEFAULT TRUE,   -- business 1 may connect with the access code
    web_access        BOOLEAN      NOT NULL DEFAULT FALSE,  -- accounts may sign in on the web page, without a key
    -- Feature switches for this business's devices
    remote_control    BOOLEAN      NOT NULL DEFAULT TRUE,   -- FALSE = view only
    file_transfer     BOOLEAN      NOT NULL DEFAULT TRUE,
    clipboard         BOOLEAN      NOT NULL DEFAULT TRUE,
    ai_tools          BOOLEAN      NOT NULL DEFAULT TRUE,
    session_recording BOOLEAN      NOT NULL DEFAULT TRUE,
    devices_view      BOOLEAN      NOT NULL DEFAULT TRUE,
    created_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at        TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
ALTER TABLE businesses ADD COLUMN IF NOT EXISTS web_access BOOLEAN NOT NULL DEFAULT FALSE;
-- Business 1 is the server owner's own; accounts and devices from before
-- businesses existed belong to it.
INSERT INTO businesses (id, name) VALUES (1, 'DialPOS') ON CONFLICT DO NOTHING;
SELECT setval(pg_get_serial_sequence('businesses', 'id'),
    GREATEST((SELECT MAX(id) FROM businesses), (SELECT last_value FROM businesses_id_seq)));

CREATE TABLE IF NOT EXISTS business_keys (
    id           BIGSERIAL PRIMARY KEY,
    business_id  BIGINT       NOT NULL REFERENCES businesses(id) ON DELETE CASCADE,
    label        VARCHAR(100) NOT NULL DEFAULT '',
    key_hash     VARCHAR(64)  UNIQUE NOT NULL,              -- hex SHA-256
    secret       TEXT         NOT NULL DEFAULT '',          -- the key, encrypted (enc:v1:...); '' = not known yet
    last4        VARCHAR(4)   NOT NULL DEFAULT '',
    status       BOOLEAN      NOT NULL DEFAULT TRUE,
    last_used_at TIMESTAMPTZ,
    created_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
ALTER TABLE business_keys ADD COLUMN IF NOT EXISTS secret TEXT NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS idx_business_keys_business_id ON business_keys(business_id);

-- ---------------------------------------------------------------
-- Users
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS users (
    id            BIGSERIAL PRIMARY KEY,
    business_id   BIGINT       NOT NULL DEFAULT 1 REFERENCES businesses(id),
    username      VARCHAR(64)  UNIQUE NOT NULL,
    phone         VARCHAR(32)  UNIQUE,
    email         VARCHAR(128) UNIQUE,
    password      VARCHAR(128) NOT NULL,           -- bcrypt hash
    level         VARCHAR(10)  NOT NULL DEFAULT 'V1',     -- V1..V5
    device_count  INTEGER      NOT NULL DEFAULT 0,        -- device quota
    channel_type  VARCHAR(20)  NOT NULL DEFAULT '全球',   -- 全球 (Global) / North America
    status        BOOLEAN      NOT NULL DEFAULT TRUE,     -- enabled
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
-- Added after the table shipped. The default keeps server versions that don't
-- know about businesses working.
ALTER TABLE users ADD COLUMN IF NOT EXISTS business_id BIGINT NOT NULL DEFAULT 1 REFERENCES businesses(id);
CREATE INDEX IF NOT EXISTS idx_users_business_id ON users(business_id);

-- Sign-up used to store a garbled "全球", and 中国大陆 is no longer a choice.
UPDATE users SET channel_type = '全球' WHERE channel_type NOT IN ('全球', 'North America');

-- ---------------------------------------------------------------
-- Devices
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS devices (
    id                   BIGSERIAL PRIMARY KEY,
    device_id            VARCHAR(9)   UNIQUE NOT NULL,
    device_uuid          VARCHAR(64)  UNIQUE NOT NULL,
    device_secret_hash   VARCHAR(128) NOT NULL DEFAULT '',
    machine_fingerprint  VARCHAR(128) NOT NULL DEFAULT '',
    os                   VARCHAR(32),
    os_version           VARCHAR(32),
    app_version          VARCHAR(32),
    business_id          BIGINT       NOT NULL DEFAULT 1 REFERENCES businesses(id),
    user_id              BIGINT       REFERENCES users(id) ON DELETE SET NULL,
    device_name          VARCHAR(128),
    restaurant_name      VARCHAR(128) NOT NULL DEFAULT '',  -- reported by the device (heartbeat)
    station_name         VARCHAR(128) NOT NULL DEFAULT '',  -- reported by the device (heartbeat)
    follows_features     BOOLEAN      NOT NULL DEFAULT FALSE,  -- its app obeys the business's switches (heartbeat)
    pos_restaurant_id    VARCHAR(128) NOT NULL DEFAULT '',  -- the DialPOS Main POS on it (heartbeat); '' = none
    pos_device_id        VARCHAR(128) NOT NULL DEFAULT '',  -- the POS's own id, not device_id
    pos_remote_commands  BOOLEAN      NOT NULL DEFAULT FALSE,  -- the owner's switch on the POS is on
    pos_stop_at          TIMESTAMPTZ,                       -- an emergency stop the POS has not confirmed yet
    pos_stop_by          VARCHAR(100) NOT NULL DEFAULT '',
    access_code          TEXT,  -- encrypted by the server (ACCESS_CODE_KEY)
    logged_in            BOOLEAN      NOT NULL DEFAULT FALSE,  -- user intent; NEVER touched by WS churn
    last_seen_at         TIMESTAMPTZ,
    created_at           TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at           TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
-- Added after the table shipped: keep existing installs in step with the
-- CREATE TABLE above without a separate migration file.
ALTER TABLE devices ADD COLUMN IF NOT EXISTS restaurant_name VARCHAR(128) NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN IF NOT EXISTS station_name    VARCHAR(128) NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN IF NOT EXISTS follows_features BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE devices ADD COLUMN IF NOT EXISTS pos_restaurant_id VARCHAR(128) NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN IF NOT EXISTS pos_device_id VARCHAR(128) NOT NULL DEFAULT '';
ALTER TABLE devices ADD COLUMN IF NOT EXISTS pos_remote_commands BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE devices ADD COLUMN IF NOT EXISTS pos_stop_at TIMESTAMPTZ;
ALTER TABLE devices ADD COLUMN IF NOT EXISTS pos_stop_by VARCHAR(100) NOT NULL DEFAULT '';
ALTER TABLE devices ALTER COLUMN access_code TYPE TEXT;
ALTER TABLE devices ADD COLUMN IF NOT EXISTS business_id BIGINT NOT NULL DEFAULT 1 REFERENCES businesses(id);
CREATE INDEX IF NOT EXISTS idx_devices_business_id ON devices(business_id);
CREATE INDEX IF NOT EXISTS idx_devices_user_id   ON devices(user_id);
CREATE INDEX IF NOT EXISTS idx_devices_last_seen ON devices(last_seen_at);

-- ---------------------------------------------------------------
-- User ↔ Device bindings
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS user_devices (
    id              BIGSERIAL PRIMARY KEY,
    user_id         BIGINT    NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id       VARCHAR(9) NOT NULL,
    remark          VARCHAR(128),
    restaurant_name VARCHAR(128) NOT NULL DEFAULT '',  -- typed by the account; '' = as reported by the device
    station_name    VARCHAR(128) NOT NULL DEFAULT '',  -- typed by the account; '' = as reported by the device
    first_bound_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    last_connect_at TIMESTAMPTZ,
    connect_count   INTEGER     NOT NULL DEFAULT 0,
    status          BOOLEAN     NOT NULL DEFAULT TRUE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_user_device UNIQUE (user_id, device_id)
);
-- Added after the table shipped (existing registrations keep everything they had).
ALTER TABLE user_devices ADD COLUMN IF NOT EXISTS restaurant_name VARCHAR(128) NOT NULL DEFAULT '';
ALTER TABLE user_devices ADD COLUMN IF NOT EXISTS station_name    VARCHAR(128) NOT NULL DEFAULT '';
CREATE INDEX IF NOT EXISTS idx_user_devices_user_id   ON user_devices(user_id);
CREATE INDEX IF NOT EXISTS idx_user_devices_device_id ON user_devices(device_id);

-- ---------------------------------------------------------------
-- Connection history
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS connection_histories (
    id          BIGSERIAL PRIMARY KEY,
    user_id     BIGINT      NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id   VARCHAR(9)  NOT NULL,
    device_name VARCHAR(128),
    connect_ip  VARCHAR(45),
    duration    INTEGER,
    status      VARCHAR(16) NOT NULL,
    error_msg   VARCHAR(255),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_connhist_user_created ON connection_histories(user_id, created_at DESC);

-- ---------------------------------------------------------------
-- Session recording index (media artifact owned by engine)
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS session_recordings (
    id               BIGSERIAL PRIMARY KEY,
    user_id          BIGINT       NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id        VARCHAR(9)   NOT NULL,
    device_name      VARCHAR(128),
    session_id       VARCHAR(64),
    status           VARCHAR(20)  NOT NULL,
    format           VARCHAR(20),
    artifact_path    VARCHAR(500),
    artifact_url     VARCHAR(1000),
    thumbnail_path   VARCHAR(500),
    thumbnail_url    VARCHAR(1000),
    duration_seconds INTEGER      NOT NULL DEFAULT 0,
    size_bytes       BIGINT       NOT NULL DEFAULT 0,
    started_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    ended_at         TIMESTAMPTZ,
    created_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at       TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_session_recordings_user_created ON session_recordings(user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_session_recordings_device ON session_recordings(device_id);
CREATE INDEX IF NOT EXISTS idx_session_recordings_session ON session_recordings(session_id);
-- Added after the table shipped: keep existing installs in step with the
-- CREATE TABLE above without a separate migration file.
ALTER TABLE session_recordings ADD COLUMN IF NOT EXISTS thumbnail_url VARCHAR(1000);

-- ---------------------------------------------------------------
-- Favorites
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS user_favorites (
    id              BIGSERIAL PRIMARY KEY,
    user_id         BIGINT     NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    device_id       VARCHAR(9) NOT NULL,
    device_name     VARCHAR(128),
    access_password TEXT,  -- encrypted by the server (ACCESS_CODE_KEY)
    created_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at      TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_user_favorite UNIQUE (user_id, device_id)
);
ALTER TABLE user_favorites ALTER COLUMN access_password TYPE TEXT;
CREATE INDEX IF NOT EXISTS idx_user_favorites_user_id ON user_favorites(user_id);

-- ---------------------------------------------------------------
-- Admin accounts
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS admin_users (
    id           BIGSERIAL PRIMARY KEY,
    username     VARCHAR(50)  UNIQUE NOT NULL,
    password     VARCHAR(255) NOT NULL,
    email        VARCHAR(100),
    role         VARCHAR(20)  NOT NULL DEFAULT 'admin',
    status       BOOLEAN      NOT NULL DEFAULT TRUE,
    totp_secret  VARCHAR(200) NOT NULL DEFAULT '',
    totp_enabled BOOLEAN      NOT NULL DEFAULT FALSE,
    last_login   TIMESTAMPTZ,
    created_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at   TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_admin_users_email ON admin_users(email);

-- ---------------------------------------------------------------
-- Audit log
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS audit_logs (
    id              BIGSERIAL PRIMARY KEY,
    admin_id        BIGINT,
    admin_username  VARCHAR(100),
    action          VARCHAR(50)  NOT NULL,
    resource_type   VARCHAR(50),
    resource_id     VARCHAR(100),
    details         TEXT,
    ip              VARCHAR(50),
    created_at      TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
CREATE INDEX IF NOT EXISTS idx_audit_logs_admin_id   ON audit_logs(admin_id);
CREATE INDEX IF NOT EXISTS idx_audit_logs_action     ON audit_logs(action);
CREATE INDEX IF NOT EXISTS idx_audit_logs_created_at ON audit_logs(created_at DESC);

-- ---------------------------------------------------------------
-- Commands for the DialPOS POS on a device: the queue and the history
-- (docs/pos-commands.md)
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS pos_commands (
    id             BIGSERIAL PRIMARY KEY,
    command_id     VARCHAR(100) UNIQUE NOT NULL,  -- the POS runs an id only once
    business_id    BIGINT       NOT NULL,
    device_id      VARCHAR(9)   NOT NULL,         -- no foreign key: the history outlives the device
    restaurant_id  VARCHAR(128) NOT NULL,
    pos_device_id  VARCHAR(128) NOT NULL,
    action         VARCHAR(100) NOT NULL,
    dry_run        BOOLEAN      NOT NULL DEFAULT FALSE,
    parameters     TEXT         NOT NULL,             -- encrypted by the server (ACCESS_CODE_KEY)
    answer         TEXT         NOT NULL DEFAULT '',  -- encrypted
    message        TEXT         NOT NULL DEFAULT '',  -- encrypted
    admin_id       BIGINT       NOT NULL,
    requested_by   VARCHAR(100) NOT NULL,
    agent          VARCHAR(100) NOT NULL DEFAULT '',
    status         VARCHAR(20)  NOT NULL,             -- not final: PLANNED, QUEUED, SENT, WAITING
    error_code     VARCHAR(50)  NOT NULL DEFAULT '',
    cancel_by      VARCHAR(100) NOT NULL DEFAULT '',
    expires_at     TIMESTAMPTZ  NOT NULL,
    signed_until   TIMESTAMPTZ,
    next_at        TIMESTAMPTZ  NOT NULL,
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    finished_at    TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_pos_commands_business_id ON pos_commands(business_id);
CREATE INDEX IF NOT EXISTS idx_pos_commands_device_id   ON pos_commands(device_id);
CREATE INDEX IF NOT EXISTS idx_pos_commands_status      ON pos_commands(status);
ALTER TABLE pos_commands ADD COLUMN IF NOT EXISTS agent_key_id BIGINT       NOT NULL DEFAULT 0;   -- 0 = an administrator's own session
ALTER TABLE pos_commands ADD COLUMN IF NOT EXISTS approved_by  VARCHAR(100) NOT NULL DEFAULT '';  -- of a command an AI agent planned
ALTER TABLE pos_commands ADD COLUMN IF NOT EXISTS approved_at  TIMESTAMPTZ;
CREATE INDEX IF NOT EXISTS idx_pos_commands_agent_key_id ON pos_commands(agent_key_id);

-- Keys for AI agents (MCP). One key works for one restaurant.
CREATE TABLE IF NOT EXISTS pos_agent_keys (
    id            BIGSERIAL PRIMARY KEY,
    name          VARCHAR(100) NOT NULL,
    key_hash      VARCHAR(64)  UNIQUE NOT NULL,  -- SHA-256; the key itself is shown once and never stored
    last4         VARCHAR(4)   NOT NULL,
    admin_id      BIGINT       NOT NULL,         -- works only while this administrator is an active super admin
    admin_name    VARCHAR(100) NOT NULL,
    business_id   BIGINT       NOT NULL,
    device_id     VARCHAR(9)   NOT NULL,
    restaurant_id VARCHAR(128) NOT NULL,
    pos_device_id VARCHAR(128) NOT NULL,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    expires_at    TIMESTAMPTZ  NOT NULL,
    last_used_at  TIMESTAMPTZ,
    revoked_at    TIMESTAMPTZ
);
ALTER TABLE pos_agent_keys ADD COLUMN IF NOT EXISTS chat BOOLEAN NOT NULL DEFAULT FALSE;  -- a conversation in the Command Center; nobody has its key

-- The questions of a conversation in the Command Center.
CREATE TABLE IF NOT EXISTS pos_chat_turns (
    id            BIGSERIAL PRIMARY KEY,
    key_id        BIGINT       NOT NULL,             -- pos_agent_keys, with chat
    business_id   BIGINT       NOT NULL,
    question      TEXT         NOT NULL,             -- encrypted by the server (ACCESS_CODE_KEY)
    answer        TEXT         NOT NULL DEFAULT '',  -- encrypted
    items         TEXT         NOT NULL DEFAULT '',  -- encrypted; what the AI is shown again
    steps         TEXT         NOT NULL DEFAULT '[]',
    status        VARCHAR(20)  NOT NULL,             -- RUNNING, DONE, FAILED
    problem       VARCHAR(300) NOT NULL DEFAULT '',
    model         VARCHAR(100) NOT NULL,
    input_tokens  BIGINT       NOT NULL DEFAULT 0,
    output_tokens BIGINT       NOT NULL DEFAULT 0,
    created_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    finished_at   TIMESTAMPTZ
);
CREATE INDEX IF NOT EXISTS idx_pos_chat_turns_key_id      ON pos_chat_turns(key_id);
CREATE INDEX IF NOT EXISTS idx_pos_chat_turns_business_id ON pos_chat_turns(business_id);
CREATE INDEX IF NOT EXISTS idx_pos_chat_turns_status      ON pos_chat_turns(status);

-- ---------------------------------------------------------------
-- Dynamic settings (single row)
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS settings (
    id                    BIGSERIAL PRIMARY KEY,
    site_enabled          BOOLEAN      NOT NULL DEFAULT TRUE,
    site_name             VARCHAR(100) NOT NULL DEFAULT 'DialPOS Support',
    login_logo            VARCHAR(500),
    small_logo            VARCHAR(500),
    favicon               VARCHAR(500),
    turn_urls             TEXT,
    turn_auth_secret      VARCHAR(500),
    turn_credential_ttl   INTEGER      NOT NULL DEFAULT 86400,
    stun_urls             TEXT,
    turn_config_version   BIGINT       NOT NULL DEFAULT 1,
    api_key               VARCHAR(500),  -- first key of business 1; only read when that business has no key yet
    allowed_origins       TEXT,
    admin_ip_whitelist    TEXT,
    sms_access_key_id     VARCHAR(200),
    sms_access_key_secret VARCHAR(200),
    sms_sign_name         VARCHAR(100),
    sms_template_code     VARCHAR(100),
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------
-- Device groups
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS device_groups (
    id          BIGSERIAL PRIMARY KEY,
    name        VARCHAR(100) UNIQUE NOT NULL,
    description VARCHAR(500),
    color       VARCHAR(20),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS device_group_members (
    id         BIGSERIAL PRIMARY KEY,
    group_id   BIGINT     NOT NULL REFERENCES device_groups(id) ON DELETE CASCADE,
    device_id  VARCHAR(20) NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    CONSTRAINT uq_group_device UNIQUE (group_id, device_id)
);

-- ---------------------------------------------------------------
-- Webhooks (system/admin scope, per §2.17 M4)
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS webhooks (
    id             BIGSERIAL PRIMARY KEY,
    name           VARCHAR(100) NOT NULL,
    url            VARCHAR(500) NOT NULL,
    secret         VARCHAR(200),
    events         TEXT         NOT NULL,
    enabled        BOOLEAN      NOT NULL DEFAULT TRUE,
    last_triggered TIMESTAMPTZ,
    last_status    INTEGER      NOT NULL DEFAULT 0,
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW(),
    updated_at     TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);

-- ---------------------------------------------------------------
-- Preset (single-row server config distributed to clients)
-- ---------------------------------------------------------------
CREATE TABLE IF NOT EXISTS presets (
    id            BIGSERIAL PRIMARY KEY,
    notice        TEXT         NOT NULL DEFAULT '',
    links         TEXT         NOT NULL DEFAULT '',
    min_version   VARCHAR(32)  NOT NULL DEFAULT '',
    webclient_url VARCHAR(500) NOT NULL DEFAULT '',
    updated_at    TIMESTAMPTZ  NOT NULL DEFAULT NOW()
);
