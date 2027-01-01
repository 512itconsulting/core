SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE
DECLARE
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
    ip_primary_scope => '&&1',
    ip_participant_scopes => VARCHAR_TAB('&&2'),
    ip_lease_seconds => 60,
    op_operation_id => l_id, op_attempt_number => l_attempt,
    op_fencing_token => l_token, op_lease_expires_at => l_expiry,
    op_busy => l_busy, op_conflict_type => l_conflict_type,
    op_conflicting_operation_id => l_conflict_id, op_busy_until => l_busy_until);
  assert(l_busy = 'N', 'holder could not acquire scope');
  DBMS_OUTPUT.PUT_LINE('HOLDER_ACQUIRED');
  DBMS_SESSION.SLEEP(20);
  pkg_core_operation.complete_operation_p(l_id, l_attempt, l_token);
  DELETE FROM core_operation_scope WHERE operation_id = l_id;
  DELETE FROM core_operation_requested_scope WHERE operation_id = l_id;
  DELETE FROM core_operation_step WHERE operation_id = l_id;
  DELETE FROM core_operation WHERE operation_id = l_id;
  COMMIT;
  DBMS_OUTPUT.PUT_LINE('HOLDER_RELEASED');
END;
/
EXIT SUCCESS
