SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE

PROMPT Running generic governed-flag / flag-profile checks

DECLARE
   l_deploy_locked_saved app_dictionary.value%TYPE;

   -- Sample caller vocabulary: this is exactly the shape a dbpm administration
   -- wrapper would pass in. PKG_APP_DICT itself knows none of these key names
   -- or what DEVELOPER/DISPOSABLE mean -- that vocabulary lives here in the
   -- caller, not in Core.
   c_allowed_keys CONSTANT VARCHAR_TAB := VARCHAR_TAB(
      'DBPM_ALLOW_MUTABLE_SOURCE',
      'DBPM_ALLOW_SAME_VERSION_REPLACE',
      'DBPM_ALLOW_RUNTIME_REPLACE',
      'DBPM_ALLOW_GRAPH_RESET',
      'DBPM_ALLOW_ENVIRONMENT_RESET'
   );

   l_mut  VARCHAR2(1);
   l_svr  VARCHAR2(1);
   l_rr   VARCHAR2(1);
   l_gr   VARCHAR2(1);
   l_er   VARCHAR2(1);
   l_prof VARCHAR2(30);

   l_cnt NUMBER;

   PROCEDURE cleanup
   IS
   BEGIN
      pkg_app_dict.merge_val_p('CORE', 'DEPLOY_LOCKED', l_deploy_locked_saved, NULL);
      pkg_app_dict.delete_val_p('CORE', 'DBPM_ALLOW_MUTABLE_SOURCE');
      pkg_app_dict.delete_val_p('CORE', 'DBPM_ALLOW_SAME_VERSION_REPLACE');
      pkg_app_dict.delete_val_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE');
      pkg_app_dict.delete_val_p('CORE', 'DBPM_ALLOW_GRAPH_RESET');
      pkg_app_dict.delete_val_p('CORE', 'DBPM_ALLOW_ENVIRONMENT_RESET');
      pkg_app_dict.delete_val_p('CORE', 'DBPM_LIFECYCLE');
      DELETE FROM core_dict_flag_audit WHERE actor = 'check_governed_flags.sql';
      COMMIT;
   END cleanup;
BEGIN
   SELECT value INTO l_deploy_locked_saved FROM app_dictionary WHERE application_name = 'CORE' AND key = 'DEPLOY_LOCKED';
   cleanup;
   pkg_app_dict.merge_val_p('CORE', 'DEPLOY_LOCKED', 'N', NULL);

   -- A key outside the caller-supplied allowed list is rejected; Core never
   -- hardcodes a notion of which keys are "known".
   BEGIN
      pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_BOGUS', 'Y', c_allowed_keys);
      raise_application_error(-20000, 'expected a key outside ip_allowed_keys to be rejected');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%not in the caller-supplied allowed list%' THEN NULL; ELSE RAISE; END IF;
   END;

   BEGIN
      pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'MAYBE', c_allowed_keys);
      raise_application_error(-20000, 'expected non Y/N value to be rejected');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%must be Y or N%' THEN NULL; ELSE RAISE; END IF;
   END;

   -- A grant persists and is audited with application, actor, old value, and new value.
   pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'Y', c_allowed_keys, ip_actor => 'check_governed_flags.sql', ip_note => 'test grant');
   assert(pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE') = 'Y', 'expected grant to persist');

   SELECT COUNT(*)
     INTO l_cnt
     FROM core_dict_flag_audit
    WHERE application_name = 'CORE'
      AND flag_key = 'DBPM_ALLOW_RUNTIME_REPLACE'
      AND old_value IS NULL
      AND new_value = 'Y'
      AND actor = 'check_governed_flags.sql';
   assert(l_cnt = 1, 'expected one audit row for the grant with old_value NULL');

   pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'N', c_allowed_keys, ip_actor => 'check_governed_flags.sql');

   SELECT COUNT(*)
     INTO l_cnt
     FROM core_dict_flag_audit
    WHERE flag_key = 'DBPM_ALLOW_RUNTIME_REPLACE'
      AND old_value = 'Y'
      AND new_value = 'N'
      AND actor = 'check_governed_flags.sql';
   assert(l_cnt = 1, 'expected one audit row for the revoke with old_value Y');

   -- A profile is nothing but caller-supplied keys/values; "DEVELOPER" here
   -- means whatever this test says it means, not anything Core knows.
   pkg_app_dict.apply_flag_profile_p(
      ip_application  => 'CORE',
      ip_profile_name => 'DEVELOPER',
      ip_keys         => VARCHAR_TAB('DBPM_ALLOW_MUTABLE_SOURCE', 'DBPM_ALLOW_SAME_VERSION_REPLACE', 'DBPM_ALLOW_RUNTIME_REPLACE'),
      ip_values       => VARCHAR_TAB('Y', 'Y', 'Y'),
      ip_allowed_keys => c_allowed_keys,
      ip_profile_label_key => 'DBPM_LIFECYCLE',
      ip_actor        => 'check_governed_flags.sql'
   );
   l_mut  := pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_MUTABLE_SOURCE');
   l_svr  := pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_SAME_VERSION_REPLACE');
   l_rr   := pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE');
   l_gr   := CASE WHEN pkg_app_dict.exists_f('CORE', 'DBPM_ALLOW_GRAPH_RESET') THEN pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_GRAPH_RESET') END;
   l_er   := CASE WHEN pkg_app_dict.exists_f('CORE', 'DBPM_ALLOW_ENVIRONMENT_RESET') THEN pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_ENVIRONMENT_RESET') END;
   l_prof := pkg_app_dict.get_val_f('CORE', 'DBPM_LIFECYCLE');
   assert(l_mut = 'Y' AND l_svr = 'Y' AND l_rr = 'Y', 'expected the three listed keys to be granted');
   assert(l_gr IS NULL, 'expected a key omitted from the profile call to be untouched');
   assert(l_er IS NULL, 'expected a key omitted from the profile call to be untouched');
   assert(l_prof = 'DEVELOPER', 'expected the informational label to be set to the caller-supplied profile name');

   -- DISPOSABLE here additionally grants GRAPH_RESET, per this test's own
   -- vocabulary -- again, nothing Core decided.
   pkg_app_dict.apply_flag_profile_p(
      ip_application  => 'CORE',
      ip_profile_name => 'DISPOSABLE',
      ip_keys         => VARCHAR_TAB('DBPM_ALLOW_MUTABLE_SOURCE', 'DBPM_ALLOW_SAME_VERSION_REPLACE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'DBPM_ALLOW_GRAPH_RESET'),
      ip_values       => VARCHAR_TAB('Y', 'Y', 'Y', 'Y'),
      ip_allowed_keys => c_allowed_keys,
      ip_profile_label_key => 'DBPM_LIFECYCLE',
      ip_actor        => 'check_governed_flags.sql'
   );
   l_gr   := pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_GRAPH_RESET');
   l_er   := CASE WHEN pkg_app_dict.exists_f('CORE', 'DBPM_ALLOW_ENVIRONMENT_RESET') THEN pkg_app_dict.get_val_f('CORE', 'DBPM_ALLOW_ENVIRONMENT_RESET') END;
   l_prof := pkg_app_dict.get_val_f('CORE', 'DBPM_LIFECYCLE');
   assert(l_gr = 'Y', 'expected GRAPH_RESET to be granted when the caller lists it');
   assert(l_er IS NULL, 'expected ENVIRONMENT_RESET to remain untouched since this profile call never listed it');
   assert(l_prof = 'DISPOSABLE', 'expected the informational label to be updated to the new profile name');

   -- A profile key outside the allowed list still fails closed.
   BEGIN
      pkg_app_dict.apply_flag_profile_p(
         ip_application  => 'CORE',
         ip_profile_name => 'BOGUS',
         ip_keys         => VARCHAR_TAB('DBPM_ALLOW_BOGUS'),
         ip_values       => VARCHAR_TAB('Y'),
         ip_allowed_keys => c_allowed_keys
      );
      raise_application_error(-20000, 'expected a profile key outside ip_allowed_keys to be rejected');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%not in the caller-supplied allowed list%' THEN NULL; ELSE RAISE; END IF;
   END;

   -- DEPLOY_LOCKED=Y blocks every grant and profile apply, but never blocks a revoke.
   pkg_app_dict.merge_val_p('CORE', 'DEPLOY_LOCKED', 'Y', NULL);

   BEGIN
      pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'Y', c_allowed_keys);
      raise_application_error(-20000, 'expected a grant to be rejected while DEPLOY_LOCKED=Y');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%requires DEPLOY_LOCKED=N%' THEN NULL; ELSE RAISE; END IF;
   END;

   pkg_app_dict.set_governed_flag_p('CORE', 'DBPM_ALLOW_RUNTIME_REPLACE', 'N', c_allowed_keys);

   BEGIN
      pkg_app_dict.apply_flag_profile_p(
         ip_application  => 'CORE',
         ip_profile_name => 'DISPOSABLE',
         ip_keys         => VARCHAR_TAB('DBPM_ALLOW_RUNTIME_REPLACE'),
         ip_values       => VARCHAR_TAB('Y'),
         ip_allowed_keys => c_allowed_keys
      );
      raise_application_error(-20000, 'expected a profile apply to be rejected while DEPLOY_LOCKED=Y');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%requires DEPLOY_LOCKED=N%' THEN NULL; ELSE RAISE; END IF;
   END;

   cleanup;

   DBMS_OUTPUT.PUT_LINE('generic governed-flag / flag-profile checks passed');
EXCEPTION
   WHEN OTHERS THEN
      cleanup;
      RAISE;
END;
/

EXIT SUCCESS
