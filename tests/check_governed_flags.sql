SET SERVEROUTPUT ON
WHENEVER SQLERROR EXIT FAILURE

PROMPT Running shared-schema-safe governed-flag checks

DECLARE
   l_suffix      VARCHAR2(32) := RAWTOHEX(SYS_GUID());
   l_actor       VARCHAR2(80) := 'check_governed_flags:' || l_suffix;
   l_first_key   VARCHAR2(100) := 'CORE_FLAG_TEST_FIRST_' || l_suffix;
   l_second_key  VARCHAR2(100) := 'CORE_FLAG_TEST_SECOND_' || l_suffix;
   l_third_key   VARCHAR2(100) := 'CORE_FLAG_TEST_THIRD_' || l_suffix;
   l_fourth_key  VARCHAR2(100) := 'CORE_FLAG_TEST_FOURTH_' || l_suffix;
   l_label_key   VARCHAR2(100) := 'CORE_FLAG_TEST_LABEL_' || l_suffix;
   l_bad_key     VARCHAR2(100) := 'CORE_FLAG_TEST_BAD_' || l_suffix;
   l_allowed     VARCHAR_TAB;
   l_locked      app_dictionary.value%TYPE;
   l_count       NUMBER;

   PROCEDURE cleanup
   IS
   BEGIN
      pkg_app_dict.delete_val_p('CORE', l_first_key);
      pkg_app_dict.delete_val_p('CORE', l_second_key);
      pkg_app_dict.delete_val_p('CORE', l_third_key);
      pkg_app_dict.delete_val_p('CORE', l_fourth_key);
      pkg_app_dict.delete_val_p('CORE', l_label_key);
      pkg_app_dict.delete_val_p('CORE', l_bad_key);
      DELETE FROM core_dict_flag_audit WHERE actor = l_actor;
      COMMIT;
   END cleanup;
BEGIN
   l_allowed := VARCHAR_TAB(l_first_key, l_second_key, l_third_key, l_fourth_key);
   l_locked := pkg_app_dict.get_val_f('CORE', 'DEPLOY_LOCKED');
   assert(l_locked IN ('Y', 'N'), 'DEPLOY_LOCKED must be Y or N');

   -- Use only unique keys. Never change the shared schema's deployment lock or
   -- its actual DBPM_ALLOW_* policy settings.
   BEGIN
      pkg_app_dict.set_governed_flag_p('CORE', l_bad_key, 'Y', l_allowed);
      raise_application_error(-20000, 'expected a key outside ip_allowed_keys to be rejected');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%not in the caller-supplied allowed list%' THEN NULL; ELSE RAISE; END IF;
   END;

   BEGIN
      pkg_app_dict.set_governed_flag_p('CORE', l_first_key, 'MAYBE', l_allowed);
      raise_application_error(-20000, 'expected non Y/N value to be rejected');
   EXCEPTION
      WHEN OTHERS THEN
         IF SQLCODE = -20000 AND SQLERRM LIKE '%must be Y or N%' THEN NULL; ELSE RAISE; END IF;
   END;

   IF l_locked = 'N' THEN
      pkg_app_dict.set_governed_flag_p('CORE', l_first_key, 'Y', l_allowed, ip_actor => l_actor);
      SELECT COUNT(*) INTO l_count FROM core_dict_flag_audit
       WHERE actor = l_actor AND flag_key = l_first_key
         AND old_value IS NULL AND new_value = 'Y';
      assert(l_count = 1, 'grant and audit row must be committed together');

      pkg_app_dict.set_governed_flag_p('CORE', l_first_key, 'N', l_allowed, ip_actor => l_actor);
      SELECT COUNT(*) INTO l_count FROM core_dict_flag_audit
       WHERE actor = l_actor AND flag_key = l_first_key
         AND old_value = 'Y' AND new_value = 'N';
      assert(l_count = 1, 'revoke must record the previous value');

      pkg_app_dict.apply_flag_profile_p(
         ip_application       => 'CORE',
         ip_profile_name      => 'TEST_PROFILE',
         ip_keys              => VARCHAR_TAB(l_second_key, l_third_key),
         ip_values            => VARCHAR_TAB('Y', 'Y'),
         ip_allowed_keys      => l_allowed,
         ip_profile_label_key => l_label_key,
         ip_actor             => l_actor
      );
      assert(pkg_app_dict.get_val_f('CORE', l_second_key) = 'Y', 'first profile flag was not set');
      assert(pkg_app_dict.get_val_f('CORE', l_third_key) = 'Y', 'second profile flag was not set');
      assert(pkg_app_dict.get_val_f('CORE', l_label_key) = 'TEST_PROFILE', 'profile label was not set');
      SELECT COUNT(*) INTO l_count FROM core_dict_flag_audit
       WHERE actor = l_actor AND flag_key IN (l_second_key, l_third_key, l_label_key);
      assert(l_count = 3, 'profile changes were not each audited');

      -- A bad later key must undo the earlier flag and its audit row.
      BEGIN
         pkg_app_dict.apply_flag_profile_p(
            ip_application  => 'CORE',
            ip_profile_name => 'INVALID_PROFILE',
            ip_keys         => VARCHAR_TAB(l_fourth_key, l_bad_key),
            ip_values       => VARCHAR_TAB('Y', 'Y'),
            ip_allowed_keys => l_allowed,
            ip_actor        => l_actor
         );
         raise_application_error(-20000, 'expected a bad later profile key to be rejected');
      EXCEPTION
         WHEN OTHERS THEN
            IF SQLCODE = -20000 AND SQLERRM LIKE '%not in the caller-supplied allowed list%' THEN NULL; ELSE RAISE; END IF;
      END;
      assert(NOT pkg_app_dict.exists_f('CORE', l_fourth_key), 'failed profile partially applied');
      SELECT COUNT(*) INTO l_count FROM core_dict_flag_audit
       WHERE actor = l_actor AND flag_key = l_fourth_key;
      assert(l_count = 0, 'failed profile left an audit row');
   ELSE
      BEGIN
         pkg_app_dict.set_governed_flag_p('CORE', l_first_key, 'Y', l_allowed);
         raise_application_error(-20000, 'expected DEPLOY_LOCKED=Y to block a grant');
      EXCEPTION
         WHEN OTHERS THEN
            IF SQLCODE = -20000 AND SQLERRM LIKE '%requires DEPLOY_LOCKED=N%' THEN NULL; ELSE RAISE; END IF;
      END;

      -- Revocation is permitted even when the shared lock is enabled.
      pkg_app_dict.set_governed_flag_p('CORE', l_first_key, 'N', l_allowed, ip_actor => l_actor);
      assert(pkg_app_dict.get_val_f('CORE', l_first_key) = 'N', 'locked revoke failed');

      BEGIN
         pkg_app_dict.apply_flag_profile_p(
            ip_application  => 'CORE',
            ip_profile_name => 'TEST_PROFILE',
            ip_keys         => VARCHAR_TAB(l_second_key),
            ip_values       => VARCHAR_TAB('Y'),
            ip_allowed_keys => l_allowed,
            ip_actor        => l_actor
         );
         raise_application_error(-20000, 'expected DEPLOY_LOCKED=Y to block a profile');
      EXCEPTION
         WHEN OTHERS THEN
            IF SQLCODE = -20000 AND SQLERRM LIKE '%requires DEPLOY_LOCKED=N%' THEN NULL; ELSE RAISE; END IF;
      END;
   END IF;

   cleanup;
   DBMS_OUTPUT.PUT_LINE('shared-schema-safe governed-flag checks passed');
EXCEPTION
   WHEN OTHERS THEN
      cleanup;
      RAISE;
END;
/

EXIT SUCCESS
