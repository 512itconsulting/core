CREATE OR REPLACE PACKAGE BODY PKG_APP_DICT
AS

  -- =========================================================================
  -- Private Procedures and Functions
  -- =========================================================================

FUNCTION deploy_locked_f
   RETURN VARCHAR2
IS
BEGIN
   IF exists_f('CORE', 'DEPLOY_LOCKED') THEN
      RETURN get_val_f('CORE', 'DEPLOY_LOCKED');
   END IF;

   RETURN 'Y';
END deploy_locked_f;



FUNCTION key_allowed_f(ip_key IN VARCHAR2, ip_allowed_keys IN VARCHAR_TAB)
   RETURN BOOLEAN
IS
   l_count NUMBER;
BEGIN
   SELECT COUNT(*)
     INTO l_count
     FROM TABLE(ip_allowed_keys)
    WHERE UPPER(column_value) = UPPER(ip_key);

   RETURN l_count > 0;
END key_allowed_f;


PROCEDURE write_flag_and_audit_p
   ( ip_application IN app_dictionary.application_name%TYPE
   , ip_key         IN app_dictionary.key%TYPE
   , ip_value       IN app_dictionary.value%TYPE
   , ip_actor       IN app_dictionary.value%TYPE
   , ip_note        IN app_dictionary.note%TYPE
   )
IS
   l_old_value app_dictionary.value%TYPE;
   l_exists    BOOLEAN := TRUE;
BEGIN
   BEGIN
      SELECT value
        INTO l_old_value
        FROM app_dictionary
       WHERE application_name = ip_application
         AND key = ip_key
       FOR UPDATE;
   EXCEPTION
      WHEN NO_DATA_FOUND THEN
         l_exists := FALSE;
   END;

   IF l_exists THEN
      UPDATE app_dictionary
         SET value = ip_value
           , note = ip_note
       WHERE application_name = ip_application
         AND key = ip_key;
   ELSE
      INSERT INTO app_dictionary (application_name, key, value, note)
      VALUES (ip_application, ip_key, ip_value, ip_note);
   END IF;

   INSERT INTO core_dict_flag_audit
      ( audit_id, application_name, flag_key, old_value, new_value, actor, changed_at )
   VALUES
      ( core_dict_flag_audit_seq.NEXTVAL, ip_application, ip_key, l_old_value, ip_value, ip_actor, SYSTIMESTAMP );
END write_flag_and_audit_p;


PROCEDURE set_governed_flag_tx_p
   ( ip_application  IN app_dictionary.application_name%TYPE
   , ip_key          IN app_dictionary.key%TYPE
   , ip_value        IN app_dictionary.value%TYPE
   , ip_allowed_keys IN VARCHAR_TAB
   , ip_gate_value   IN app_dictionary.value%TYPE
   , ip_actor        IN app_dictionary.value%TYPE
   , ip_note         IN app_dictionary.note%TYPE
   )
IS
   l_key   app_dictionary.key%TYPE := UPPER(TRIM(ip_key));
   l_value app_dictionary.value%TYPE := UPPER(TRIM(ip_value));
   l_gate  app_dictionary.value%TYPE := UPPER(TRIM(ip_gate_value));
BEGIN
   assert(ip_allowed_keys IS NOT NULL AND ip_allowed_keys.COUNT > 0,
          'ip_allowed_keys must list at least one valid key.');
   assert(key_allowed_f(l_key, ip_allowed_keys), 'Key not in the caller-supplied allowed list: '||ip_key);
   assert(l_value IN ('Y', 'N'), 'Governed flag value must be Y or N.');

   IF l_value = l_gate THEN
      assert(deploy_locked_f = 'N', 'Setting '||l_key||' to '||l_value||' requires DEPLOY_LOCKED=N');
   END IF;

   write_flag_and_audit_p(ip_application, l_key, l_value, ip_actor, ip_note);
END set_governed_flag_tx_p;

  -- =========================================================================
  -- Public Procedures
  -- =========================================================================

FUNCTION exists_f( ip_application IN app_dictionary.application_name%TYPE
                 , ip_key IN app_dictionary.key%TYPE )
   RETURN BOOLEAN
IS
   l_value app_dictionary.value%TYPE;
BEGIN
   SELECT MAX(value)
     INTO l_value
     FROM app_dictionary
    WHERE application_name = ip_application
      AND key = UPPER(ip_key);

   RETURN CASE WHEN l_value IS NULL THEN FALSE ELSE TRUE END;
END exists_f;



FUNCTION get_val_f( ip_application IN app_dictionary.application_name%TYPE
                  , ip_key IN app_dictionary.key%TYPE )
   RETURN VARCHAR2
IS
   l_value app_dictionary.value%TYPE;
BEGIN
   SELECT value
     INTO l_value
     FROM app_dictionary
    WHERE application_name = ip_application
      AND key = UPPER(ip_key);

   RETURN l_value;
END get_val_f;



PROCEDURE add_val_p( ip_application IN app_dictionary.application_name%TYPE
                   , ip_key IN app_dictionary.key%TYPE
                   , ip_value IN app_dictionary.value%TYPE
                   , ip_note IN app_dictionary.note%TYPE DEFAULT NULL
                   )
IS
BEGIN
   INSERT
     INTO app_dictionary
        ( application_name
        , key
        , value
        , note )
   VALUES
        ( ip_application
        , UPPER(ip_key)
        , ip_value
        , ip_note );

   COMMIT;
END add_val_p;



PROCEDURE merge_val_p( ip_application IN app_dictionary.application_name%TYPE
                     , ip_key IN app_dictionary.key%TYPE
                     , ip_value IN app_dictionary.value%TYPE
                     , ip_note IN app_dictionary.note%TYPE DEFAULT NULL
                     )
IS
BEGIN
   DELETE
     FROM app_dictionary
    WHERE application_name = ip_application
      AND key = UPPER(ip_key);

   add_val_p( ip_application, ip_key, ip_value, ip_note );
END merge_val_p;



PROCEDURE delete_val_p( ip_application IN app_dictionary.application_name%TYPE
                      , ip_key IN app_dictionary.key%TYPE
                      )
IS
BEGIN
   DELETE
     FROM app_dictionary
    WHERE application_name = ip_application
      AND key = UPPER(ip_key);

   COMMIT;
END delete_val_p;



PROCEDURE set_deployment_metadata_p
   ( ip_deploy_locked      IN app_dictionary.value%TYPE
   , ip_deploy_environment IN app_dictionary.value%TYPE DEFAULT NULL
   )
IS
   l_deploy_locked app_dictionary.value%TYPE := UPPER(TRIM(ip_deploy_locked));
BEGIN
   assert(l_deploy_locked IS NOT NULL,
          'DEPLOY_LOCKED is required. Supply Y for protected databases or N for development databases.');

   assert(l_deploy_locked IN ('Y', 'N'),
          'DEPLOY_LOCKED must be Y or N.');

   assert(NOT pkg_app_dict.exists_f('CORE', 'DEPLOY_LOCKED'),
          'DEPLOY_LOCKED is already configured and cannot be changed by set_deployment_metadata_p.');

   merge_val_p(
      'CORE',
      'DEPLOY_LOCKED',
      l_deploy_locked,
      'Y blocks dangerous deployment behavior; N allows development deployment workflows.'
   );

   IF ip_deploy_environment IS NOT NULL THEN
      merge_val_p(
         'CORE',
         'DEPLOY_ENVIRONMENT',
         ip_deploy_environment,
         'Human-readable deployment environment label (i.e. DEV, QLAB01, PLAB, PROD).'
      );
   END IF;
END set_deployment_metadata_p;



PROCEDURE set_governed_flag_p
   ( ip_application  IN app_dictionary.application_name%TYPE
   , ip_key          IN app_dictionary.key%TYPE
   , ip_value        IN app_dictionary.value%TYPE
   , ip_allowed_keys IN VARCHAR_TAB
   , ip_gate_value   IN app_dictionary.value%TYPE DEFAULT 'Y'
   , ip_actor        IN app_dictionary.value%TYPE DEFAULT NULL
   , ip_note         IN app_dictionary.note%TYPE DEFAULT NULL
   )
IS
BEGIN
   SAVEPOINT core_dict_flag_set;
   BEGIN
      set_governed_flag_tx_p(ip_application, ip_key, ip_value, ip_allowed_keys,
                             ip_gate_value, ip_actor, ip_note);
   EXCEPTION
      WHEN OTHERS THEN
         ROLLBACK TO core_dict_flag_set;
         RAISE;
   END;

   COMMIT;
END set_governed_flag_p;



PROCEDURE apply_flag_profile_p
   ( ip_application       IN app_dictionary.application_name%TYPE
   , ip_profile_name      IN app_dictionary.value%TYPE
   , ip_keys              IN VARCHAR_TAB
   , ip_values            IN VARCHAR_TAB
   , ip_allowed_keys      IN VARCHAR_TAB
   , ip_profile_label_key IN app_dictionary.key%TYPE DEFAULT NULL
   , ip_gate_value        IN app_dictionary.value%TYPE DEFAULT 'Y'
   , ip_actor             IN app_dictionary.value%TYPE DEFAULT NULL
   , ip_note              IN app_dictionary.note%TYPE DEFAULT NULL
   )
IS
   l_profile   app_dictionary.value%TYPE := UPPER(TRIM(ip_profile_name));
BEGIN
   SAVEPOINT core_dict_flag_profile;
   BEGIN
      assert(ip_profile_name IS NOT NULL, 'ip_profile_name is required.');
      assert(ip_keys IS NOT NULL AND ip_values IS NOT NULL AND ip_keys.COUNT = ip_values.COUNT,
             'ip_keys and ip_values must be supplied and the same length.');
      assert(deploy_locked_f = 'N', 'Applying a flag profile requires DEPLOY_LOCKED=N');

      FOR i IN 1 .. ip_keys.COUNT LOOP
         set_governed_flag_tx_p(
            ip_application  => ip_application,
            ip_key          => ip_keys(i),
            ip_value        => ip_values(i),
            ip_allowed_keys => ip_allowed_keys,
            ip_gate_value   => ip_gate_value,
            ip_actor        => ip_actor,
            ip_note         => COALESCE(ip_note, 'Set by '||l_profile||' profile')
         );
      END LOOP;

      IF ip_profile_label_key IS NOT NULL THEN
         write_flag_and_audit_p(ip_application, UPPER(TRIM(ip_profile_label_key)), l_profile,
                                ip_actor, 'Informational profile label; the caller-supplied keys/values above are authoritative.');
      END IF;
   EXCEPTION
      WHEN OTHERS THEN
         ROLLBACK TO core_dict_flag_profile;
         RAISE;
   END;

   COMMIT;
END apply_flag_profile_p;


END PKG_APP_DICT;
/
