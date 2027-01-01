SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE
PROMPT Running PKG_CORE_OPERATION contract checks
DECLARE
   l_primary VARCHAR2(60) := pkg_core_operation.application_scope_f('CHECK_' || SUBSTR(RAWTOHEX(SYS_GUID()),1,20));
   l_part VARCHAR2(60) := pkg_core_operation.application_scope_f('PART_' || SUBSTR(RAWTOHEX(SYS_GUID()),1,20));
   l_id VARCHAR2(36); l_id2 VARCHAR2(36); l_conflict_id VARCHAR2(36);
   l_attempt NUMBER; l_attempt2 NUMBER;
   l_token VARCHAR2(32); l_token2 VARCHAR2(32);
   l_expiry TIMESTAMP WITH TIME ZONE; l_until TIMESTAMP WITH TIME ZONE;
   l_busy VARCHAR2(1); l_type VARCHAR2(30);
   l_status VARCHAR2(11); l_digest VARCHAR2(256);
   l_step_name VARCHAR2(60); l_step_status VARCHAR2(30);
   l_scope VARCHAR2(60); l_primary_flag VARCHAR2(1);
   l_steps SYS_REFCURSOR; l_scopes SYS_REFCURSOR;
   l_step_attempt NUMBER; l_detail VARCHAR2(4000); l_at TIMESTAMP WITH TIME ZONE;
   PROCEDURE cleanup IS
   BEGIN
      DELETE FROM core_operation_scope WHERE operation_id IN (l_id,l_id2);
      DELETE FROM core_operation_step WHERE operation_id IN (l_id,l_id2);
      DELETE FROM core_operation_requested_scope WHERE operation_id IN (l_id,l_id2);
      DELETE FROM core_operation WHERE operation_id IN (l_id,l_id2);
      COMMIT;
   END;
   PROCEDURE start_p(ip_scope VARCHAR2, ip_digest VARCHAR2 DEFAULT NULL, ip_parts VARCHAR_TAB DEFAULT NULL) IS
   BEGIN
      pkg_core_operation.start_operation_p(ip_scope, ip_parts, ip_digest, 'test', 60,
        l_id2,l_attempt2,l_token2,l_expiry,l_busy,l_type,l_conflict_id,l_until);
   END;
   PROCEDURE expect_error(ip_message VARCHAR2) IS
   BEGIN
      IF SQLERRM NOT LIKE '%'||ip_message||'%' THEN raise_application_error(-20001, 'Unexpected error: '||SQLERRM); END IF;
   END;
BEGIN
   start_p(l_primary, 'digest-1', VARCHAR_TAB(l_part,l_part));
   assert(l_busy='N' AND l_attempt2=1, 'start must create attempt one');
   l_id:=l_id2; l_attempt:=l_attempt2; l_token:=l_token2;
   pkg_core_operation.renew_operation_lease_p(l_id,l_attempt,l_token,60,l_expiry);
   assert(l_expiry > SYSTIMESTAMP, 'renewed lease expiry');
   pkg_core_operation.get_current_operation_p(l_primary,l_id2,l_attempt2,l_status,l_digest,
      l_expiry,l_step_name,l_step_status);
   assert(l_id2=l_id AND l_status='RECOVERABLE' AND l_digest='digest-1'
          AND l_expiry > SYSTIMESTAMP, 'current read');
   pkg_core_operation.get_operation_scopes_p(l_id,l_scopes);
   FETCH l_scopes INTO l_scope,l_primary_flag;
   assert(l_scope IN (l_primary,l_part), 'scope read');
   FETCH l_scopes INTO l_scope,l_primary_flag;
   assert(l_scope IN (l_primary,l_part), 'participant read');
   FETCH l_scopes INTO l_scope,l_primary_flag;
   assert(l_scopes%NOTFOUND, 'duplicate scope normalization');
   CLOSE l_scopes;
   pkg_core_operation.resume_operation_p(l_id,'digest-1','test',60,l_attempt2,l_token2,
      l_expiry,l_busy,l_type,l_conflict_id,l_until);
   assert(l_busy='Y' AND l_type='LIVE_LEASE' AND l_conflict_id=l_id, 'own live lease busy');
   start_p(l_part);
   assert(l_busy='Y' AND l_type='LIVE_LEASE' AND l_conflict_id=l_id
          AND l_until > SYSTIMESTAMP, 'live participant conflict');
   pkg_core_operation.record_operation_step_p(l_id,l_attempt,l_token,'DATABASE','COMPLETE','evidence');
   pkg_core_operation.release_operation_lease_p(l_id,l_attempt,l_token);
   start_p(l_part);
   assert(l_busy='Y' AND l_type='RECOVERABLE' AND l_conflict_id=l_id
          AND l_until IS NULL, 'released lease retains reservation');
   BEGIN
      pkg_core_operation.resume_operation_p(l_id,NULL,'test',60,l_attempt2,l_token2,
         l_expiry,l_busy,l_type,l_conflict_id,l_until);
      raise_application_error(-20000,'expected missing digest rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Request digest mismatch'); END;
   BEGIN
      pkg_core_operation.resume_operation_p(l_id,'wrong','test',60,l_attempt2,l_token2,
         l_expiry,l_busy,l_type,l_conflict_id,l_until);
      raise_application_error(-20000,'expected mismatched digest rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Request digest mismatch'); END;
   pkg_core_operation.resume_operation_p(l_id,'digest-1','test',60,l_attempt2,l_token2,
      l_expiry,l_busy,l_type,l_conflict_id,l_until);
   assert(l_busy='N' AND l_attempt2=2 AND l_token2!=l_token, 'exact-ID resume');
   BEGIN
      pkg_core_operation.record_operation_step_p(l_id,l_attempt,l_token,'STALE','X');
      raise_application_error(-20000,'expected stale attempt rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Operation attempt has been superseded'); END;
   pkg_core_operation.record_operation_step_p(l_id,l_attempt2,l_token2,'RUNTIME','COMPLETE');
   pkg_core_operation.get_operation_steps_p(l_id,l_steps);
   FETCH l_steps INTO l_step_attempt,l_step_name,l_step_status,l_detail,l_at;
   assert(l_step_attempt=1 AND l_detail='evidence', 'first attempt history');
   FETCH l_steps INTO l_step_attempt,l_step_name,l_step_status,l_detail,l_at;
   assert(l_step_attempt=2 AND l_step_name='RUNTIME', 'resumed attempt history');
   FETCH l_steps INTO l_step_attempt,l_step_name,l_step_status,l_detail,l_at;
   assert(l_steps%NOTFOUND, 'exact step count'); CLOSE l_steps;
   -- Expiry invalidates the fence, then exact-ID resume reclaims stored scopes.
   UPDATE core_operation SET lease_expires_at = SYSTIMESTAMP - INTERVAL '1' SECOND
    WHERE operation_id = l_id;
   COMMIT;
   l_attempt := l_attempt2; l_token := l_token2;
   start_p(l_part);
   assert(l_busy='Y' AND l_type='RECOVERABLE' AND l_conflict_id=l_id
          AND l_until IS NULL,
          'expired lease retains reservation');
   BEGIN
      pkg_core_operation.record_operation_step_p(l_id,l_attempt,l_token,'EXPIRED','X');
      raise_application_error(-20000,'expected expired lease rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Operation lease has expired'); END;
   pkg_core_operation.resume_operation_p(l_id,'digest-1','test',60,l_attempt2,l_token2,
      l_expiry,l_busy,l_type,l_conflict_id,l_until);
   assert(l_busy='N' AND l_attempt2=3 AND l_token2!=l_token, 'expiry resume');
   pkg_core_operation.complete_operation_p(l_id,l_attempt2,l_token2);
   pkg_core_operation.get_operation_p(l_id,l_scope,l_attempt2,l_status,l_digest,
      l_expiry,l_step_name,l_step_status);
   assert(l_scope=l_primary AND l_status='COMPLETE' AND l_digest='digest-1'
          AND l_expiry IS NULL, 'historical terminal read');
   pkg_core_operation.get_current_operation_p(l_primary,l_id2,l_attempt2,l_status,l_digest,
      l_expiry,l_step_name,l_step_status);
   assert(l_id2 IS NULL, 'terminal run no longer current');
   BEGIN
      pkg_core_operation.resume_operation_p(l_id,'digest-1','test',60,l_attempt2,l_token2,
         l_expiry,l_busy,l_type,l_conflict_id,l_until);
      raise_application_error(-20000,'expected terminal rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Operation is terminal'); END;
   start_p(l_primary);
   assert(l_busy='N' AND l_id2!=l_id AND l_attempt2=1, 'successive runs get distinct IDs');
   BEGIN
      pkg_core_operation.resume_operation_p(l_id2,'unexpected','test',60,l_attempt,l_token,
         l_expiry,l_busy,l_type,l_conflict_id,l_until);
      raise_application_error(-20000,'expected unexpected digest rejection');
   EXCEPTION WHEN OTHERS THEN expect_error('Request digest mismatch'); END;
   pkg_core_operation.abandon_operation_p(l_id2,l_attempt2,l_token2,'test','cancelled');
   cleanup;
   DBMS_OUTPUT.PUT_LINE('PKG_CORE_OPERATION contract checks passed');
EXCEPTION WHEN OTHERS THEN cleanup; RAISE;
END;
/
EXIT SUCCESS
