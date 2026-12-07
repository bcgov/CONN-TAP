"""Activity log: what users do that doesn't change data.

Revision ID: 018_activity_log
Revises: 017_track_user_organizations
Create Date: 2026-12-07

audit.activity_log gets one row for each action a user takes, e.g. signing in,
signing out or downloading a chart. Changes to data are not logged here; they
are in audit.record_version (migration 015).

- user_id: who did it (app.users.id).
- action: what they did, e.g. 'sign_in', 'download'. The list of actions is
  kept in the frontend (lib/server/activity-log.ts).
- details: anything else worth keeping about the action, as JSON, e.g.
  {"format": "csv", "chart": "Spend by BGE"}.

The frontend (tap_web) can only add rows. Nobody can change or remove them
from the app. Nobody can read the log yet; grant SELECT when a screen needs it.
"""
from typing import Sequence, Union

from alembic import op

revision: str = "018_activity_log"
down_revision: Union[str, None] = "017_track_user_organizations"
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.execute(
        """
        CREATE TABLE audit.activity_log (
            id          bigserial PRIMARY KEY,
            user_id     bigint REFERENCES app.users (id),
            action      text NOT NULL,
            details     jsonb,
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
    # Removes the log and everything in it.
    op.execute("DROP TABLE IF EXISTS audit.activity_log")
    op.execute("REVOKE USAGE ON SCHEMA audit FROM tap_web")
