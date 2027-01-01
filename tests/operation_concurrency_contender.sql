SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE
DECLARE
  l_id VARCHAR2(36);
  l_attempt NUMBER;
  l_token VARCHAR2(32);
  l_expiry TIMESTAMP WITH TIME ZONE;
  l_busy VARCHAR2(1);
  l_busy_until TIMESTAMP WITH TIME ZONE;
BEGIN
  pkg_core_operation.begin_and_acquire_operation_p(
    ip_primary_scope => pkg_core_operation.c_scope_schema_lifecycle,
    op_operation_id => l_id, op_attempt_number => l_attempt,
    op_fencing_token => l_token, op_lease_expires_at => l_expiry,
    op_busy => l_busy, op_busy_until => l_busy_until);
  assert(l_busy = 'Y' AND l_busy_until > SYSTIMESTAMP,
         'contender should observe live holder');
  DBMS_OUTPUT.PUT_LINE('CONTENDER_BUSY');
END;
/
EXIT SUCCESS
