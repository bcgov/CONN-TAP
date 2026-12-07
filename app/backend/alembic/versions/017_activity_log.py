"""Audit: track organization assignments, and log what users do.

Revision ID: 017_activity_log
Revises: 016_pricebook_archived_runs
Create Date: 2026-12-07

Organization assignments. Every organization a TO admin assigns to or removes
from a user (app.user_organizations) is now kept in audit.record_version
(migration 015). The admin who made the change is the row's assigned_by (in
the logged record). The admin page replaces a user's organization in one
statement, so the old organization's DELETE and the new one's INSERT share the
same updated_at. updated_by stays empty: the frontend does not set
tap.user_id.

Activity log. audit.activity_log gets one row for each action a user takes
that doesn't change data, e.g. signing in, signing out or downloading a chart.

- user_id: who did it (app.users.id).
- action: what they did, e.g. 'sign_in', 'download'. The list of actions is
  kept in the frontend (lib/server/activity-log.ts).
- details: anything else worth keeping about the action, as JSON, e.g.
  {"chart": "Spend by BGE", "format": "csv"}.
- file: for downloads, the downloaded file exactly as the user got it (CSV,
  XLSX, PNG, JPEG or PDF). Postgres keeps large values out of the main table
  (and compresses the ones that compress, like CSV), so the log stays fast to
  read when file isn't selected.

The frontend (tap_web) can only add rows. Nobody can change or remove them
from the app. Nobody can read the log yet; grant SELECT when a screen needs it.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "017_activity_log"
down_revision: Union[str, None] = "016_pricebook_archived_runs"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    # --- Organization assignments ---
    op.execute("SELECT audit.enable_tracking('app.user_organizations')")

    # --- Activity log ---
    op.execute(
        """
        CREATE TABLE audit.activity_log (
            id          bigserial PRIMARY KEY,
            user_id     bigint REFERENCES app.users (id),
            action      text NOT NULL,
            details     jsonb,
            file        bytea,
            created_at  timestamptz NOT NULL DEFAULT now()
        )
        """
    )
    op.execute(
        """
        CREATE INDEX activity_log_user_id_created_at_idx
            ON audit.activity_log (user_id, created_at)
        """
    )

    op.execute("GRANT USAGE ON SCHEMA audit TO tap_web")
    op.execute("GRANT INSERT ON audit.activity_log TO tap_web")
    op.execute("GRANT USAGE ON SEQUENCE audit.activity_log_id_seq TO tap_web")


def downgrade() -> None:
    # Removes the activity log and everything in it.
    op.execute("DROP TABLE IF EXISTS audit.activity_log")
    op.execute("REVOKE USAGE ON SCHEMA audit FROM tap_web")

    # Stops tracking organization assignments. Rows already in the log are kept.
    op.execute("SELECT audit.disable_tracking('app.user_organizations')")
