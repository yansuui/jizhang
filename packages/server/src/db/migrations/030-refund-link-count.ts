/**
 * Keep the size of the original selection on surviving links. Soft delete removes
 * a link permanently, but cannot make the whole receipt belong to its sibling.
 */
export const MIGRATION_030_REFUND_LINK_COUNT = `
  ALTER TABLE refund_links ADD COLUMN original_count INTEGER NOT NULL DEFAULT 1 CHECK (original_count > 0);
  UPDATE refund_links AS link SET original_count = sizes.n
    FROM (SELECT refund_tx_id, COUNT(DISTINCT original_tx_id) AS n
            FROM refund_links GROUP BY refund_tx_id HAVING COUNT(DISTINCT original_tx_id) > 1) AS sizes
   WHERE link.refund_tx_id = sizes.refund_tx_id;
`;
