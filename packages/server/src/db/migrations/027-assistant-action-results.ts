/** Exact result identity for confirmed assistant actions; historical rows remain nullable. */
export const MIGRATION_027_ASSISTANT_ACTION_RESULTS = `
ALTER TABLE assistant_pending_actions ADD COLUMN result_message_id TEXT DEFAULT NULL REFERENCES assistant_messages(id);
CREATE UNIQUE INDEX idx_assistant_pending_actions_result_message
  ON assistant_pending_actions(result_message_id) WHERE result_message_id IS NOT NULL;
`;
