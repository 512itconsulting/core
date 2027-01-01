SET HEADING OFF
SET FEEDBACK OFF
WHENEVER SQLERROR EXIT FAILURE
SELECT CASE WHEN COUNT(*) = 1 THEN 'HOLDER_READY' ELSE 'HOLDER_PENDING' END
  FROM core_operation_scope s
  JOIN core_operation o ON o.operation_id = s.operation_id
 WHERE s.scope_key = '&&1'
   AND o.lifecycle_status = 'RECOVERABLE' AND o.fencing_token IS NOT NULL
   AND o.lease_expires_at > SYSTIMESTAMP;
EXIT SUCCESS
