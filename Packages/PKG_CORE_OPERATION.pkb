CREATE OR REPLACE PACKAGE BODY PKG_CORE_OPERATION AS
   FUNCTION format_guid_f(ip_raw IN RAW) RETURN VARCHAR2 IS
      l_hex VARCHAR2(32) := LOWER(RAWTOHEX(ip_raw));
   BEGIN
      RETURN SUBSTR(l_hex,1,8)||'-'||SUBSTR(l_hex,9,4)||'-'||SUBSTR(l_hex,13,4)||'-'||SUBSTR(l_hex,17,4)||'-'||SUBSTR(l_hex,21,12);
   END;

   FUNCTION application_scope_f(ip_application_name IN VARCHAR2) RETURN VARCHAR2 IS
   BEGIN
      assert(ip_application_name IS NOT NULL, 'ip_application_name is required');
      assert(LENGTH(ip_application_name) <= 48 AND REGEXP_LIKE(ip_application_name, '^[A-Za-z][A-Za-z0-9_$#]*$'), 'Invalid application scope name');
      RETURN c_scope_application_prefix || UPPER(ip_application_name);
   END;

   PROCEDURE validate_lease_p(ip_lease_seconds IN NUMBER) IS
   BEGIN
      assert(ip_lease_seconds BETWEEN c_lease_seconds_min AND c_lease_seconds_max,
             'ip_lease_seconds must be between '||c_lease_seconds_min||' and '||c_lease_seconds_max);
   END;

   PROCEDURE validate_scope_p(ip_scope IN VARCHAR2, ip_label IN VARCHAR2) IS
   BEGIN
      assert(ip_scope IN (c_scope_schema_lifecycle, c_scope_schema_runtime)
             OR (SUBSTR(ip_scope, 1, LENGTH(c_scope_application_prefix)) = c_scope_application_prefix
                 AND ip_scope = application_scope_f(SUBSTR(ip_scope, LENGTH(c_scope_application_prefix) + 1))),
             'Invalid '||ip_label||' scope');
   END;

   FUNCTION normalized_scopes_f(ip_primary_scope IN VARCHAR2, ip_participant_scopes IN VARCHAR_TAB)
      RETURN VARCHAR_TAB IS
      l_scopes VARCHAR_TAB := VARCHAR_TAB(ip_primary_scope);
      l_found BOOLEAN;
   BEGIN
      validate_scope_p(ip_primary_scope, 'primary');
      IF ip_participant_scopes IS NOT NULL THEN
         FOR i IN 1 .. ip_participant_scopes.COUNT LOOP
            assert(ip_participant_scopes(i) IS NOT NULL, 'Participant scope is required');
            validate_scope_p(ip_participant_scopes(i), 'participant');
            assert(ip_primary_scope = c_scope_schema_lifecycle OR ip_participant_scopes(i) != c_scope_schema_lifecycle,
                   'SCHEMA_LIFECYCLE requires a SCHEMA_LIFECYCLE primary scope');
            l_found := FALSE;
            FOR j IN 1 .. l_scopes.COUNT LOOP
               IF l_scopes(j) = ip_participant_scopes(i) THEN l_found := TRUE; END IF;
            END LOOP;
            IF NOT l_found THEN l_scopes.EXTEND; l_scopes(l_scopes.LAST) := ip_participant_scopes(i); END IF;
         END LOOP;
      END IF;
      RETURN l_scopes;
   END;

   PROCEDURE lock_gate_p IS l_id core_operation_lock.lock_id%TYPE;
   BEGIN
      SELECT lock_id INTO l_id FROM core_operation_lock WHERE lock_id = 'X' FOR UPDATE;
   END;

   PROCEDURE clear_conflict_p(op_busy OUT VARCHAR2, op_conflict_type OUT VARCHAR2,
      op_conflicting_operation_id OUT VARCHAR2, op_busy_until OUT TIMESTAMP WITH TIME ZONE) IS
   BEGIN
      op_busy := 'N'; op_conflict_type := NULL; op_conflicting_operation_id := NULL; op_busy_until := NULL;
   END;

   -- Called while holding the global gate. Requested scope definitions reserve
   -- conflicts even after release or expiry; live claims are checked separately.
   PROCEDURE find_conflict_p(ip_scopes IN VARCHAR_TAB, ip_exclude_id IN VARCHAR2,
      op_busy OUT VARCHAR2, op_conflict_type OUT VARCHAR2,
      op_conflicting_operation_id OUT VARCHAR2, op_busy_until OUT TIMESTAMP WITH TIME ZONE) IS
   BEGIN
      clear_conflict_p(op_busy, op_conflict_type, op_conflicting_operation_id, op_busy_until);
      FOR i IN 1 .. ip_scopes.COUNT LOOP
         BEGIN
            SELECT operation_id, lease_expires_at INTO op_conflicting_operation_id, op_busy_until
              FROM (SELECT o.operation_id, o.lease_expires_at
                      FROM core_operation_scope s
                      JOIN core_operation o ON o.operation_id = s.operation_id
                     WHERE (ip_exclude_id IS NULL OR o.operation_id != ip_exclude_id)
                       AND o.fencing_token IS NOT NULL AND o.lease_expires_at > SYSTIMESTAMP
                       AND (s.scope_key = ip_scopes(i) OR s.scope_key = c_scope_schema_lifecycle
                            OR ip_scopes(i) = c_scope_schema_lifecycle)
                     ORDER BY o.created_at, o.operation_id)
             WHERE ROWNUM = 1;
            op_busy := 'Y'; op_conflict_type := 'LIVE_LEASE'; RETURN;
         EXCEPTION WHEN NO_DATA_FOUND THEN NULL;
         END;
      END LOOP;
      FOR i IN 1 .. ip_scopes.COUNT LOOP
         BEGIN
            SELECT operation_id, lease_expires_at INTO op_conflicting_operation_id, op_busy_until
              FROM (SELECT o.operation_id, o.lease_expires_at
                      FROM core_operation_requested_scope rs
                      JOIN core_operation o ON o.operation_id = rs.operation_id
                     WHERE o.lifecycle_status = 'RECOVERABLE'
                       AND (ip_exclude_id IS NULL OR o.operation_id != ip_exclude_id)
                       AND (rs.scope_key = ip_scopes(i) OR rs.scope_key = c_scope_schema_lifecycle
                            OR ip_scopes(i) = c_scope_schema_lifecycle)
                     ORDER BY o.created_at, o.operation_id)
             WHERE ROWNUM = 1;
            op_busy := 'Y'; op_conflict_type := 'RECOVERABLE';
            op_busy_until := NULL;
            RETURN;
         EXCEPTION WHEN NO_DATA_FOUND THEN NULL;
         END;
      END LOOP;
   END;

   PROCEDURE claim_scopes_p(ip_operation_id IN VARCHAR2, ip_primary_scope IN VARCHAR2,
                            ip_scopes IN VARCHAR_TAB) IS
      l_sorted_scopes VARCHAR_TAB;
   BEGIN
      SELECT column_value BULK COLLECT INTO l_sorted_scopes
        FROM TABLE(ip_scopes)
       ORDER BY NLSSORT(column_value, 'NLS_SORT=BINARY');
      FOR i IN 1 .. l_sorted_scopes.COUNT LOOP
         -- Expired claims have no effective holder. The global gate serializes reclamation.
         DELETE FROM core_operation_scope WHERE scope_key = l_sorted_scopes(i);
         INSERT INTO core_operation_scope(scope_key, operation_id, is_primary)
         VALUES (l_sorted_scopes(i), ip_operation_id,
                 CASE WHEN l_sorted_scopes(i) = ip_primary_scope THEN 'Y' ELSE 'N' END);
      END LOOP;
   END;

   PROCEDURE start_operation_p
   (ip_primary_scope IN VARCHAR2, ip_participant_scopes IN VARCHAR_TAB DEFAULT NULL,
    ip_request_digest IN VARCHAR2 DEFAULT NULL, ip_actor IN VARCHAR2 DEFAULT NULL,
    ip_lease_seconds IN NUMBER DEFAULT 300, op_operation_id OUT VARCHAR2,
    op_attempt_number OUT NUMBER, op_fencing_token OUT VARCHAR2,
    op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE, op_busy OUT VARCHAR2,
    op_conflict_type OUT VARCHAR2, op_conflicting_operation_id OUT VARCHAR2,
    op_busy_until OUT TIMESTAMP WITH TIME ZONE) IS
      l_scopes VARCHAR_TAB;
   BEGIN
      l_scopes := normalized_scopes_f(ip_primary_scope, ip_participant_scopes);
      validate_lease_p(ip_lease_seconds);
      assert(ip_request_digest IS NULL OR LENGTH(ip_request_digest) <= 256, 'Request digest is too long');
      op_operation_id := NULL; op_attempt_number := NULL; op_fencing_token := NULL; op_lease_expires_at := NULL;
      lock_gate_p;
      find_conflict_p(l_scopes, NULL, op_busy, op_conflict_type, op_conflicting_operation_id, op_busy_until);
      IF op_busy = 'Y' THEN ROLLBACK; RETURN; END IF;
      op_operation_id := format_guid_f(SYS_GUID());
      op_attempt_number := 1;
      op_fencing_token := LOWER(RAWTOHEX(SYS_GUID()));
      op_lease_expires_at := SYSTIMESTAMP + NUMTODSINTERVAL(ip_lease_seconds, 'SECOND');
      INSERT INTO core_operation(operation_id, primary_scope, lifecycle_status, request_digest,
         attempt_number, fencing_token, lease_expires_at, actor)
      VALUES(op_operation_id, ip_primary_scope, 'RECOVERABLE', ip_request_digest,
         1, op_fencing_token, op_lease_expires_at, ip_actor);
      FOR i IN 1 .. l_scopes.COUNT LOOP
         INSERT INTO core_operation_requested_scope(operation_id, scope_key, is_primary)
         VALUES(op_operation_id, l_scopes(i), CASE WHEN l_scopes(i) = ip_primary_scope THEN 'Y' ELSE 'N' END);
      END LOOP;
      claim_scopes_p(op_operation_id, ip_primary_scope, l_scopes);
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;

   PROCEDURE resume_operation_p
   (ip_operation_id IN VARCHAR2, ip_expected_request_digest IN VARCHAR2 DEFAULT NULL,
    ip_actor IN VARCHAR2 DEFAULT NULL, ip_lease_seconds IN NUMBER DEFAULT 300,
    op_attempt_number OUT NUMBER, op_fencing_token OUT VARCHAR2,
    op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE, op_busy OUT VARCHAR2,
    op_conflict_type OUT VARCHAR2, op_conflicting_operation_id OUT VARCHAR2,
    op_busy_until OUT TIMESTAMP WITH TIME ZONE) IS
      l_status core_operation.lifecycle_status%TYPE;
      l_digest core_operation.request_digest%TYPE;
      l_primary core_operation.primary_scope%TYPE;
      l_token core_operation.fencing_token%TYPE;
      l_scopes VARCHAR_TAB := VARCHAR_TAB();
   BEGIN
      validate_lease_p(ip_lease_seconds);
      op_attempt_number := NULL; op_fencing_token := NULL; op_lease_expires_at := NULL;
      clear_conflict_p(op_busy, op_conflict_type, op_conflicting_operation_id, op_busy_until);
      lock_gate_p;
      BEGIN
         SELECT lifecycle_status, request_digest, primary_scope, attempt_number,
                fencing_token, lease_expires_at
           INTO l_status, l_digest, l_primary, op_attempt_number,
                l_token, op_lease_expires_at
           FROM core_operation WHERE operation_id = ip_operation_id FOR UPDATE;
      EXCEPTION WHEN NO_DATA_FOUND THEN assert(FALSE, 'Unknown operation_id'); END;
      assert(l_status = 'RECOVERABLE', 'Operation is terminal');
      assert((l_digest IS NULL AND ip_expected_request_digest IS NULL)
             OR (l_digest IS NOT NULL AND ip_expected_request_digest = l_digest),
             'Request digest mismatch');
      IF l_token IS NOT NULL AND op_lease_expires_at > SYSTIMESTAMP THEN
         op_busy := 'Y'; op_conflict_type := 'LIVE_LEASE';
         op_conflicting_operation_id := ip_operation_id; op_busy_until := op_lease_expires_at;
         op_attempt_number := NULL; op_lease_expires_at := NULL;
         ROLLBACK; RETURN;
      END IF;
      SELECT scope_key BULK COLLECT INTO l_scopes
        FROM core_operation_requested_scope WHERE operation_id = ip_operation_id ORDER BY scope_key;
      find_conflict_p(l_scopes, ip_operation_id, op_busy, op_conflict_type,
                      op_conflicting_operation_id, op_busy_until);
      IF op_busy = 'Y' THEN
         op_attempt_number := NULL; op_lease_expires_at := NULL;
         ROLLBACK; RETURN;
      END IF;
      op_attempt_number := op_attempt_number + 1;
      op_fencing_token := LOWER(RAWTOHEX(SYS_GUID()));
      op_lease_expires_at := SYSTIMESTAMP + NUMTODSINTERVAL(ip_lease_seconds, 'SECOND');
      UPDATE core_operation SET attempt_number = op_attempt_number,
         fencing_token = op_fencing_token, lease_expires_at = op_lease_expires_at,
         actor = ip_actor, updated_at = SYSTIMESTAMP, released_at = NULL
       WHERE operation_id = ip_operation_id;
      claim_scopes_p(ip_operation_id, l_primary, l_scopes);
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;

   PROCEDURE get_current_operation_p
   (ip_primary_scope IN VARCHAR2, op_operation_id OUT VARCHAR2,
    op_attempt_number OUT NUMBER, op_lifecycle_status OUT VARCHAR2,
    op_request_digest OUT VARCHAR2, op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE,
    op_last_step_name OUT VARCHAR2, op_last_step_status OUT VARCHAR2) IS
   BEGIN
      SELECT operation_id, attempt_number, lifecycle_status, request_digest,
             CASE WHEN fencing_token IS NOT NULL AND lease_expires_at > SYSTIMESTAMP
                  THEN lease_expires_at END, last_step_name, last_step_status
        INTO op_operation_id, op_attempt_number, op_lifecycle_status, op_request_digest,
             op_lease_expires_at, op_last_step_name, op_last_step_status
        FROM core_operation WHERE primary_scope = ip_primary_scope AND lifecycle_status = 'RECOVERABLE';
   EXCEPTION WHEN NO_DATA_FOUND THEN
      op_operation_id := NULL; op_attempt_number := NULL; op_lifecycle_status := NULL;
      op_request_digest := NULL; op_lease_expires_at := NULL;
      op_last_step_name := NULL; op_last_step_status := NULL;
   END;

   PROCEDURE get_operation_p
   (ip_operation_id IN VARCHAR2, op_primary_scope OUT VARCHAR2,
    op_attempt_number OUT NUMBER, op_lifecycle_status OUT VARCHAR2,
    op_request_digest OUT VARCHAR2, op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE,
    op_last_step_name OUT VARCHAR2, op_last_step_status OUT VARCHAR2) IS
   BEGIN
      SELECT primary_scope, attempt_number, lifecycle_status, request_digest,
             CASE WHEN fencing_token IS NOT NULL AND lease_expires_at > SYSTIMESTAMP
                  THEN lease_expires_at END, last_step_name, last_step_status
        INTO op_primary_scope, op_attempt_number, op_lifecycle_status, op_request_digest,
             op_lease_expires_at, op_last_step_name, op_last_step_status
        FROM core_operation WHERE operation_id = ip_operation_id;
   EXCEPTION WHEN NO_DATA_FOUND THEN assert(FALSE, 'Unknown operation_id');
   END;

   PROCEDURE check_id_p(ip_operation_id IN VARCHAR2) IS l_count NUMBER;
   BEGIN
      SELECT COUNT(*) INTO l_count FROM core_operation WHERE operation_id = ip_operation_id;
      assert(l_count = 1, 'Unknown operation_id');
   END;
   PROCEDURE get_operation_scopes_p(ip_operation_id IN VARCHAR2, op_scopes OUT SYS_REFCURSOR) IS
   BEGIN
      check_id_p(ip_operation_id);
      OPEN op_scopes FOR SELECT scope_key, is_primary FROM core_operation_requested_scope
         WHERE operation_id = ip_operation_id ORDER BY scope_key;
   END;
   PROCEDURE get_operation_steps_p(ip_operation_id IN VARCHAR2, op_steps OUT SYS_REFCURSOR) IS
   BEGIN
      check_id_p(ip_operation_id);
      OPEN op_steps FOR SELECT attempt_number, step_name, step_status, detail, recorded_at
         FROM core_operation_step WHERE operation_id = ip_operation_id
         ORDER BY attempt_number, recorded_at, step_name;
   END;

   PROCEDURE check_fence_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2, ip_lock IN BOOLEAN) IS
      l_status core_operation.lifecycle_status%TYPE;
      l_attempt core_operation.attempt_number%TYPE;
      l_token core_operation.fencing_token%TYPE;
      l_expires core_operation.lease_expires_at%TYPE;
   BEGIN
      BEGIN
         IF ip_lock THEN
            SELECT lifecycle_status, attempt_number, fencing_token, lease_expires_at
              INTO l_status, l_attempt, l_token, l_expires FROM core_operation
             WHERE operation_id = ip_operation_id FOR UPDATE;
         ELSE
            SELECT lifecycle_status, attempt_number, fencing_token, lease_expires_at
              INTO l_status, l_attempt, l_token, l_expires FROM core_operation
             WHERE operation_id = ip_operation_id;
         END IF;
      EXCEPTION WHEN NO_DATA_FOUND THEN assert(FALSE, 'Unknown operation_id'); END;
      assert(l_status = 'RECOVERABLE', 'Operation is terminal');
      assert(l_attempt = ip_attempt_number, 'Operation attempt has been superseded');
      assert(l_token IS NOT NULL AND l_token = ip_fencing_token, 'Operation fencing token is stale');
      assert(l_expires > SYSTIMESTAMP, 'Operation lease has expired');
   END;
   PROCEDURE verify_fence_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2) IS
   BEGIN check_fence_p(ip_operation_id, ip_attempt_number, ip_fencing_token, FALSE); END;

   PROCEDURE renew_operation_lease_p
   (ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2,
    ip_lease_seconds IN NUMBER DEFAULT 300, op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE) IS
   BEGIN
      validate_lease_p(ip_lease_seconds);
      check_fence_p(ip_operation_id, ip_attempt_number, ip_fencing_token, TRUE);
      UPDATE core_operation SET lease_expires_at = SYSTIMESTAMP + NUMTODSINTERVAL(ip_lease_seconds, 'SECOND'),
         updated_at = SYSTIMESTAMP WHERE operation_id = ip_operation_id
         RETURNING lease_expires_at INTO op_lease_expires_at;
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;

   PROCEDURE record_operation_step_p
   (ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2,
    ip_step_name IN VARCHAR2, ip_step_status IN VARCHAR2, ip_detail IN VARCHAR2 DEFAULT NULL) IS
   BEGIN
      assert(ip_step_name IS NOT NULL, 'ip_step_name is required');
      assert(ip_step_status IS NOT NULL, 'ip_step_status is required');
      check_fence_p(ip_operation_id, ip_attempt_number, ip_fencing_token, TRUE);
      UPDATE core_operation SET last_step_name = ip_step_name,
         last_step_status = ip_step_status, updated_at = SYSTIMESTAMP
       WHERE operation_id = ip_operation_id;
      MERGE INTO core_operation_step t
      USING (SELECT ip_operation_id operation_id, ip_attempt_number attempt_number, ip_step_name step_name FROM dual) s
         ON (t.operation_id = s.operation_id AND t.attempt_number = s.attempt_number AND t.step_name = s.step_name)
      WHEN MATCHED THEN UPDATE SET step_status = ip_step_status, detail = ip_detail, recorded_at = SYSTIMESTAMP
      WHEN NOT MATCHED THEN INSERT (operation_id, attempt_number, step_name, step_status, detail, recorded_at)
         VALUES (ip_operation_id, ip_attempt_number, ip_step_name, ip_step_status, ip_detail, SYSTIMESTAMP);
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;

   PROCEDURE release_operation_lease_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2) IS
   BEGIN
      check_fence_p(ip_operation_id, ip_attempt_number, ip_fencing_token, TRUE);
      DELETE FROM core_operation_scope WHERE operation_id = ip_operation_id;
      UPDATE core_operation SET fencing_token = NULL, lease_expires_at = NULL,
         released_at = SYSTIMESTAMP, updated_at = SYSTIMESTAMP WHERE operation_id = ip_operation_id;
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;

   PROCEDURE terminal_operation_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2, ip_status IN VARCHAR2, ip_actor IN VARCHAR2,
      ip_reason IN VARCHAR2) IS
   BEGIN
      IF ip_status = 'ABANDONED' THEN
         assert(ip_actor IS NOT NULL, 'Abandonment actor is required');
         assert(ip_reason IS NOT NULL, 'Abandonment reason is required');
      END IF;
      lock_gate_p;
      check_fence_p(ip_operation_id, ip_attempt_number, ip_fencing_token, TRUE);
      DELETE FROM core_operation_scope WHERE operation_id = ip_operation_id;
      UPDATE core_operation SET lifecycle_status = ip_status, fencing_token = NULL,
         lease_expires_at = NULL, actor = COALESCE(ip_actor, actor),
         abandon_reason = ip_reason, terminal_at = SYSTIMESTAMP, updated_at = SYSTIMESTAMP
       WHERE operation_id = ip_operation_id;
      COMMIT;
   EXCEPTION WHEN OTHERS THEN ROLLBACK; RAISE;
   END;
   PROCEDURE complete_operation_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2) IS
   BEGIN terminal_operation_p(ip_operation_id, ip_attempt_number, ip_fencing_token, 'COMPLETE', NULL, NULL); END;
   PROCEDURE abandon_operation_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER,
      ip_fencing_token IN VARCHAR2, ip_actor IN VARCHAR2, ip_reason IN VARCHAR2) IS
   BEGIN terminal_operation_p(ip_operation_id, ip_attempt_number, ip_fencing_token, 'ABANDONED', ip_actor, ip_reason); END;
END PKG_CORE_OPERATION;
/
