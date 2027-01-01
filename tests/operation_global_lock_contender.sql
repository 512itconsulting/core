SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE
BEGIN
  DBMS_OUTPUT.PUT_LINE('CONTENDER_ENTERING_API');
END;
/
DECLARE
  l_scope VARCHAR2(60) := 'APPLICATION:CHECK_LOCK_' || SUBSTR(RAWTOHEX(SYS_GUID()), 1, 20);
  l_id VARCHAR2(36);
  l_attempt NUMBER;
  l_token VARCHAR2(32);
  l_expiry TIMESTAMP WITH TIME ZONE;
  l_busy VARCHAR2(1);
  l_busy_until TIMESTAMP WITH TIME ZONE;
  l_conflict_type VARCHAR2(30);
  l_conflict_id VARCHAR2(36);
BEGIN
  pkg_core_operation.start_operation_p(
    ip_primary_scope => l_scope,
    op_operation_id => l_id, op_attempt_number => l_attempt,
    op_fencing_token => l_token, op_lease_expires_at => l_expiry,
    op_busy => l_busy, op_conflict_type => l_conflict_type,
    op_conflicting_operation_id => l_conflict_id, op_busy_until => l_busy_until);
  assert(l_busy = 'N', 'contender should acquire scope after global lock commits');
  pkg_core_operation.complete_operation_p(l_id, l_attempt, l_token);
  DELETE FROM core_operation_scope WHERE operation_id = l_id;
  DELETE FROM core_operation_requested_scope WHERE operation_id = l_id;
  DELETE FROM core_operation_step WHERE operation_id = l_id;
  DELETE FROM core_operation WHERE operation_id = l_id;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('GLOBAL_LOCK_CONTENDER_COMPLETE');
END;
/
EXIT SUCCESS
