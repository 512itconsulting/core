CREATE OR REPLACE PACKAGE PKG_CORE_OPERATION AS
   c_scope_schema_lifecycle   CONSTANT VARCHAR2(30) := 'SCHEMA_LIFECYCLE';
   c_scope_schema_runtime     CONSTANT VARCHAR2(30) := 'SCHEMA_RUNTIME';
   c_scope_application_prefix CONSTANT VARCHAR2(30) := 'APPLICATION:';
   c_lease_seconds_min CONSTANT NUMBER := 30;
   c_lease_seconds_max CONSTANT NUMBER := 3600;

   FUNCTION application_scope_f(ip_application_name IN VARCHAR2) RETURN VARCHAR2;

   -- Every successful start creates a distinct ID. A busy result creates nothing.
   -- Conflict type is LIVE_LEASE or RECOVERABLE; busy_until is NULL for RECOVERABLE.
   PROCEDURE start_operation_p
   (
      ip_primary_scope IN VARCHAR2
    , ip_participant_scopes IN VARCHAR_TAB DEFAULT NULL
    , ip_request_digest IN VARCHAR2 DEFAULT NULL
    , ip_actor IN VARCHAR2 DEFAULT NULL
    , ip_lease_seconds IN NUMBER DEFAULT 300
    , op_operation_id OUT VARCHAR2
    , op_attempt_number OUT NUMBER
    , op_fencing_token OUT VARCHAR2
    , op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE
    , op_busy OUT VARCHAR2
    , op_conflict_type OUT VARCHAR2
    , op_conflicting_operation_id OUT VARCHAR2
    , op_busy_until OUT TIMESTAMP WITH TIME ZONE
   );

   -- Exact-ID reacquisition of a recoverable operation and its stored scopes.
   PROCEDURE resume_operation_p
   (
      ip_operation_id IN VARCHAR2
    , ip_expected_request_digest IN VARCHAR2 DEFAULT NULL
    , ip_actor IN VARCHAR2 DEFAULT NULL
    , ip_lease_seconds IN NUMBER DEFAULT 300
    , op_attempt_number OUT NUMBER
    , op_fencing_token OUT VARCHAR2
    , op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE
    , op_busy OUT VARCHAR2
    , op_conflict_type OUT VARCHAR2
    , op_conflicting_operation_id OUT VARCHAR2
    , op_busy_until OUT TIMESTAMP WITH TIME ZONE
   );

   -- Returns NULL OUT values when no recoverable operation exists.
   PROCEDURE get_current_operation_p
   (
      ip_primary_scope IN VARCHAR2
    , op_operation_id OUT VARCHAR2
    , op_attempt_number OUT NUMBER
    , op_lifecycle_status OUT VARCHAR2
    , op_request_digest OUT VARCHAR2
    , op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE
    , op_last_step_name OUT VARCHAR2
    , op_last_step_status OUT VARCHAR2
   );

   -- Historical lookup by exact ID, including terminal runs.
   PROCEDURE get_operation_p
   (
      ip_operation_id IN VARCHAR2
    , op_primary_scope OUT VARCHAR2
    , op_attempt_number OUT NUMBER
    , op_lifecycle_status OUT VARCHAR2
    , op_request_digest OUT VARCHAR2
    , op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE
    , op_last_step_name OUT VARCHAR2
    , op_last_step_status OUT VARCHAR2
   );

   -- Cursor columns: scope_key, is_primary; caller closes cursor.
   PROCEDURE get_operation_scopes_p(ip_operation_id IN VARCHAR2, op_scopes OUT SYS_REFCURSOR);
   -- Cursor columns: attempt_number, step_name, step_status, detail, recorded_at.
   PROCEDURE get_operation_steps_p(ip_operation_id IN VARCHAR2, op_steps OUT SYS_REFCURSOR);

   PROCEDURE verify_fence_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2);
   PROCEDURE renew_operation_lease_p
   (ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2,
    ip_lease_seconds IN NUMBER DEFAULT 300, op_lease_expires_at OUT TIMESTAMP WITH TIME ZONE);
   PROCEDURE record_operation_step_p
   (ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2,
    ip_step_name IN VARCHAR2, ip_step_status IN VARCHAR2, ip_detail IN VARCHAR2 DEFAULT NULL);
   PROCEDURE release_operation_lease_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2);
   PROCEDURE complete_operation_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2);
   PROCEDURE abandon_operation_p(ip_operation_id IN VARCHAR2, ip_attempt_number IN NUMBER, ip_fencing_token IN VARCHAR2,
                                 ip_actor IN VARCHAR2, ip_reason IN VARCHAR2);
END PKG_CORE_OPERATION;
/
