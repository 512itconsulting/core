SET DEFINE ON
DEFINE APPLICATION_NAME = 'CORE'
DEFINE DEPLOY_VERSION_MAJOR = '3'
DEFINE DEPLOY_VERSION_MINOR = '7'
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
3.7.0
* Add PKG_APP_DICT.set_governed_flag_p and apply_flag_profile_p: a generic
  Y/N dictionary-flag administration primitive, validated against a
  caller-supplied allowed-key list, gated on DEPLOY_LOCKED=N when setting a
  caller-supplied "risky" value, and audited in the new
  CORE_DICT_FLAG_AUDIT table. Core does not hardcode dbpm's DBPM_ALLOW_*
  key names or DEVELOPER/DISPOSABLE profile meanings; dbpm (or any other
  caller) supplies its own key vocabulary and profile expansion when
  calling this, per docs/core-operation-api-followup.md's "Lifecycle
  capability profiles and provisioning" section
}'
      );
END;
/

PROMPT Creating Tables
@@../../../Tables/CORE_DICT_FLAG_AUDIT.sql

PROMPT Creating Package Specifications
@@../../../Packages/PKG_APP_DICT.pks

PROMPT Creating Package Bodies
@@../../../Packages/PKG_APP_DICT.pkb

EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_DICT_FLAG_AUDIT'     , ip_object_type => pkg_application.c_object_type_table);
EXEC pkg_application.add_object_p(ip_application_name => '&&APPLICATION_NAME', ip_object_name => 'CORE_DICT_FLAG_AUDIT_SEQ' , ip_object_type => pkg_application.c_object_type_sequence);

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
