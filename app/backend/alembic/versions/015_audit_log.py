"""Audit log: keep every change to a tracked table.

Revision ID: 015_audit_log
Revises: 014_database_roles
Create Date: 2026-12-02

audit.record_version gets one row for every row inserted, updated or deleted
in a tracked table, with the whole row as JSON before (old_record) and after
(record) the change. TRUNCATE is logged as one row without the rows it
removed.

- Who made the change:
  - updated_by: the app user (app.users.id, from tap.user_id, set by the
    backend for each request). Empty for loads and scripts.
  - database_user: the login that made the change (session_user), e.g. the
    pricebook loader.
- updated_at is the transaction's start time, so all rows from one load share
  the same updated_at.

To track a table, a migration runs:
    SELECT audit.enable_tracking('schema.table_name');
and audit.disable_tracking('schema.table_name') to stop.

audit.record_change() runs as its owner (SECURITY DEFINER), so the users that
write to tracked tables need no access to the audit schema. Nobody else can
read the log yet; grant SELECT when a screen needs it.

Tracked for now: the NGTA v2 pricebook tables and pricebook_ingestion_run.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "015_audit_log"
down_revision: Union[str, None] = "014_database_roles"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

TRACKED_TABLES = [
    "raw_data.pricebook_ingestion_run",
    "raw_data.raw_telus_v2_cellular_services_pricebook",
    "raw_data.raw_telus_v2_cellular_additional_fee_based_features_pricebook",
    "raw_data.raw_telus_v2_cellular_roaming_pricebook",
    "raw_data.raw_telus_v2_cellular_long_distance_pricebook",
    "raw_data.raw_telus_v2_cellular_mms_pricebook",
    "raw_data.raw_telus_v2_gms_pricebook",
    "raw_data.raw_telus_v2_gms_usage_rate_pricebook",
    "raw_data.raw_telus_v2_control_center_pricebook",
    "raw_data.raw_telus_v2_fleet_complete_pricebook",
    "raw_data.raw_telus_v2_connected_worker_pricebook",
    "raw_data.raw_telus_v2_connected_worker_usage_rate_pricebook",
    "raw_data.raw_telus_v2_cellular_device_pricebook",
    "raw_data.raw_telus_v2_connected_worker_hardware_pricebook",
    "raw_data.raw_telus_v2_data_services_pricebook",
    "raw_data.raw_telus_v2_voice_services_pricebook",
    "raw_data.raw_telus_v2_voice_long_distance_fees_pricebook",
    "raw_data.raw_telus_v2_voice_data_usage_rates_pricebook",
    "raw_data.raw_telus_v2_tls_pricebook",
    "raw_data.raw_telus_v2_professional_services_pricebook",
    "raw_data.raw_telus_v2_connected_worker_professional_services_pricebook",
    "raw_data.raw_rogers_v2_cellular_pricebook",
    "raw_data.raw_rogers_v2_cellular_device_pricebook",
    "raw_data.raw_rogers_v2_data_pricebook",
    "raw_data.raw_rogers_v2_voice_pricebook",
    "raw_data.raw_rogers_v2_professional_services_pricebook",
]


def upgrade() -> None:
    op.execute("CREATE SCHEMA IF NOT EXISTS audit")
    op.execute("REVOKE ALL ON SCHEMA audit FROM PUBLIC")

    # --- The log ---
    op.execute(
        """
        CREATE TABLE audit.record_version (
            id                 bigserial PRIMARY KEY,
            table_schema       text NOT NULL,
            table_name         text NOT NULL,
            operation          text NOT NULL
                CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE', 'TRUNCATE')),
            record             jsonb,
            old_record         jsonb,
            updated_at         timestamptz NOT NULL DEFAULT now(),
            updated_by         bigint DEFAULT nullif(current_setting('tap.user_id', true), '')::bigint,
            database_user      text NOT NULL DEFAULT session_user
        )
        """
    )
    op.execute(
        """
        CREATE INDEX record_version_table_updated_at_idx
            ON audit.record_version (table_schema, table_name, updated_at)
        """
    )

    # --- Trigger function: writes one log row per change ---
    op.execute(
        """
        CREATE OR REPLACE FUNCTION audit.record_change()
        RETURNS trigger
        LANGUAGE plpgsql
        SECURITY DEFINER
        SET search_path = pg_catalog, pg_temp
        AS $$
        BEGIN
            IF TG_OP = 'INSERT' THEN
                INSERT INTO audit.record_version (table_schema, table_name, operation, record)
                VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, to_jsonb(NEW));
            ELSIF TG_OP = 'UPDATE' THEN
                INSERT INTO audit.record_version (table_schema, table_name, operation, record, old_record)
                VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, to_jsonb(NEW), to_jsonb(OLD));
            ELSIF TG_OP = 'DELETE' THEN
                INSERT INTO audit.record_version (table_schema, table_name, operation, old_record)
                VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, to_jsonb(OLD));
            ELSE
                -- TRUNCATE: Postgres doesn't pass the removed rows.
                INSERT INTO audit.record_version (table_schema, table_name, operation)
                VALUES (TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP);
            END IF;
            RETURN NULL;
        END
        $$
        """
    )

    # --- Turn tracking on / off for a table ---
    op.execute(
        """
        CREATE OR REPLACE FUNCTION audit.enable_tracking(target_table regclass)
        RETURNS void
        LANGUAGE plpgsql
        AS $$
        BEGIN
            EXECUTE format(
                'CREATE TRIGGER audit_row_changes
                     AFTER INSERT OR UPDATE OR DELETE ON %s
                     FOR EACH ROW EXECUTE FUNCTION audit.record_change()',
                target_table
            );
            EXECUTE format(
                'CREATE TRIGGER audit_truncate
                     AFTER TRUNCATE ON %s
                     FOR EACH STATEMENT EXECUTE FUNCTION audit.record_change()',
                target_table
            );
        END
        $$
        """
    )
    op.execute(
        """
        CREATE OR REPLACE FUNCTION audit.disable_tracking(target_table regclass)
        RETURNS void
        LANGUAGE plpgsql
        AS $$
        BEGIN
            EXECUTE format('DROP TRIGGER IF EXISTS audit_row_changes ON %s', target_table);
            EXECUTE format('DROP TRIGGER IF EXISTS audit_truncate ON %s', target_table);
        END
        $$
        """
    )

    # Functions can be run by everyone by default. Only the owner (the user
    # running migrations) needs them.
    for function in [
        "record_change()",
        "enable_tracking(regclass)",
        "disable_tracking(regclass)",
    ]:
        op.execute(f"REVOKE EXECUTE ON FUNCTION audit.{function} FROM PUBLIC")

    # --- Tables tracked for now ---
    for table in TRACKED_TABLES:
        op.execute(f"SELECT audit.enable_tracking('{table}')")


def downgrade() -> None:
    # Removes the log and everything in it.
    for table in TRACKED_TABLES:
        op.execute(f"SELECT audit.disable_tracking('{table}')")

    op.execute("DROP FUNCTION IF EXISTS audit.disable_tracking(regclass)")
    op.execute("DROP FUNCTION IF EXISTS audit.enable_tracking(regclass)")
    op.execute("DROP FUNCTION IF EXISTS audit.record_change()")
    op.execute("DROP TABLE IF EXISTS audit.record_version")
    op.execute("DROP SCHEMA IF EXISTS audit")
