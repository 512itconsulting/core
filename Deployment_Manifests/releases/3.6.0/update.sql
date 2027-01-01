SET DEFINE ON
DEFINE APPLICATION_NAME = 'CORE'
DEFINE DEPLOY_VERSION_MAJOR = '3'
DEFINE DEPLOY_VERSION_MINOR = '6'
DEFINE DEPLOY_VERSION_PATCH = '0'
DEFINE DEPLOY_COMMIT_HASH = '&&1'

COLUMN CURRENT_SCHEMA new_value CURRENT_SCHEMA
SELECT sys_context('USERENV','CURRENT_SCHEMA') AS CURRENT_SCHEMA FROM DUAL;

SPOOL update.&&APPLICATION_NAME..&&CURRENT_SCHEMA..&&DEPLOY_VERSION_MAJOR..&&DEPLOY_VERSION_MINOR..&&DEPLOY_VERSION_PATCH..log

SET AUTOPRINT ON
SET SERVEROUTPUT ON
SET SQLBLANKLINES ON

WHENEVER SQLERROR EXIT FAILURE
WHENEVER OSERROR EXIT FAILURE

EXEC EXECUTE IMMEDIATE 'ALTER SESSION DISABLE PARALLEL DML';

PROMPT Beginning update of &&APPLICATION_NAME to &&DEPLOY_VERSION_MAJOR..&&DEPLOY_VERSION_MINOR..&&DEPLOY_VERSION_PATCH

BEGIN
   pkg_application.begin_deployment_p
      ( ip_deploy_commit_hash => '&&DEPLOY_COMMIT_HASH'
      , ip_application_name   => '&&APPLICATION_NAME'
      , ip_major_version      => &&DEPLOY_VERSION_MAJOR
      , ip_minor_version      => &&DEPLOY_VERSION_MINOR
      , ip_patch_version      => &&DEPLOY_VERSION_PATCH
      , ip_deployment_type    => pkg_application.c_deploy_type_minor
      , ip_notes =>
Q'{
3.6.0
* Add PKG_CORE_OPERATION: Core-owned fenced operation leases, replacing the
  transitional APP_DICTIONARY-based DBPM_OP_* scheme with a supported API
  (start_operation_p, resume_operation_p, complete_operation_p,
   abandon_operation_p, verify_fence_p, renew_operation_lease_p,
  record_operation_step_p, release_operation_lease_p) and a scope hierarchy
  (SCHEMA_LIFECYCLE, SCHEMA_RUNTIME, APPLICATION:<name>)
* New Core-owned tables and packages use a CORE_ prefix to sort together and
  avoid colliding with installed-application object names in the shared schema
}'
      );
END;
/

PROMPT Creating Tables
@@../../../Tables/CORE_OPERATION.sql
@@../../../Tables/CORE_OPERATION_REQUESTED_SCOPE.sql
@@../../../Tables/CORE_OPERATION_SCOPE.sql
@@../../../Tables/CORE_OPERATION_STEP.sql
@@../../../Tables/CORE_OPERATION_LOCK.sql

INSERT INTO core_operation_lock (lock_id) VALUES ('X');

PROMPT Creating Package Specifications
@@../../../Packages/PKG_CORE_OPERATION.pks

PROMPT Creating Package Bodies
@@../../../Packages/PKG_CORE_OPERATION.pkb

EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_OPERATION'       , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_OPERATION_REQUESTED_SCOPE' , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_OPERATION_SCOPE' , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_OPERATION_STEP'  , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_OPERATION_LOCK'  , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'PKG_CORE_OPERATION'   , ip_object_type => pkg_application.c_object_type_package);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'PKG_CORE_OPERATION'   , ip_object_type => pkg_application.c_object_type_package_body);

PROMPT Recompiling invalid objects
BEGIN
   DBMS_UTILITY.COMPILE_SCHEMA
      ( schema         => SYS_CONTEXT('USERENV','CURRENT_SCHEMA')
      , compile_all    => FALSE
      , reuse_settings => TRUE
      );
END;
/

EXEC pkg_application.validate_objects_p(ip_application_name => '&&APPLICATION_NAME');
EXEC pkg_application.validate_sys_privs_p(ip_application_name => '&&APPLICATION_NAME');
EXEC pkg_application.set_deployment_complete_p(ip_application_name => '&&APPLICATION_NAME');

PROMPT &&APPLICATION_NAME update complete

SPOOL OFF
EXIT SUCCESS
