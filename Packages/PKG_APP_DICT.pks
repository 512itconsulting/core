CREATE OR REPLACE PACKAGE PKG_APP_DICT
AS
--Usage:
-- Generic APP_DICTIONARY access, plus a generic governed-flag primitive:
-- validate a key against a caller-supplied allowed list, gate setting it to
-- a caller-supplied "risky" value behind DEPLOY_LOCKED=N, and audit every
-- change in CORE_DICT_FLAG_AUDIT. PKG_APP_DICT never hardcodes a specific
-- key name or profile meaning (e.g. dbpm's DBPM_ALLOW_* keys or its
-- DEVELOPER/DISPOSABLE lifecycle profiles) -- callers supply their own
-- vocabulary via ip_allowed_keys and ip_keys/ip_values. See
-- docs/core-operation-api-followup.md's "Lifecycle capability profiles and
-- provisioning" section for dbpm's specific use of this primitive.
--------------------------------------------------------------------------------
   FUNCTION exists_f( ip_application IN app_dictionary.application_name%TYPE
                    , ip_key IN app_dictionary.key%TYPE )
      RETURN BOOLEAN;

   FUNCTION get_val_f( ip_application IN app_dictionary.application_name%TYPE
                     , ip_key IN app_dictionary.key%TYPE )
      RETURN VARCHAR2;

   PROCEDURE add_val_p( ip_application IN app_dictionary.application_name%TYPE
                      , ip_key IN app_dictionary.key%TYPE
                      , ip_value IN app_dictionary.value%TYPE
                      , ip_note IN app_dictionary.note%TYPE DEFAULT NULL
                      );

   PROCEDURE merge_val_p( ip_application IN app_dictionary.application_name%TYPE
                        , ip_key IN app_dictionary.key%TYPE
                        , ip_value IN app_dictionary.value%TYPE
                        , ip_note IN app_dictionary.note%TYPE DEFAULT NULL
                        );

   PROCEDURE delete_val_p( ip_application IN app_dictionary.application_name%TYPE
                         , ip_key IN app_dictionary.key%TYPE
                         );

   PROCEDURE set_deployment_metadata_p
      ( ip_deploy_locked      IN app_dictionary.value%TYPE
      , ip_deploy_environment IN app_dictionary.value%TYPE DEFAULT NULL
      );

/**
 * @description Sets one Y/N governed flag in an application's dictionary.
 * ip_key is validated against the caller-supplied ip_allowed_keys, so an
 * unrecognized key fails loudly instead of silently doing nothing; Core
 * itself does not know what any key means. Setting the flag to ip_gate_value
 * (default 'Y') requires DEPLOY_LOCKED=N for the CORE application; setting
 * it to any other value is always allowed. Every call is recorded in
 * CORE_DICT_FLAG_AUDIT with the application, actor, previous value, and new
 * value. The flag and audit row commit together; a failure rolls both back.
 * @param ip_allowed_keys The complete set of valid keys for this call; an
 * ip_key outside this list is rejected.
 * @param ip_gate_value The value that requires DEPLOY_LOCKED=N to set, e.g.
 * 'Y' for an allow-flag guarding a destructive capability. Any other value
 * is always permitted, matching the usual "revoke is always allowed" shape.
 */
   PROCEDURE set_governed_flag_p
      ( ip_application  IN app_dictionary.application_name%TYPE
      , ip_key          IN app_dictionary.key%TYPE
      , ip_value        IN app_dictionary.value%TYPE
      , ip_allowed_keys IN VARCHAR_TAB
      , ip_gate_value   IN app_dictionary.value%TYPE DEFAULT 'Y'
      , ip_actor        IN app_dictionary.value%TYPE DEFAULT NULL
      , ip_note         IN app_dictionary.note%TYPE DEFAULT NULL
      );

/**
 * @description Applies a caller-named, caller-defined set of governed-flag
 * grants as one profile: every ip_keys(i)/ip_values(i) pair is validated
 * against ip_allowed_keys and set via set_governed_flag_p (so each is
 * individually audited), after first requiring DEPLOY_LOCKED=N for the CORE
 * application. All flag changes, audit rows, and the optional label commit
 * together or roll back together. When ip_profile_label_key is supplied,
 * ip_profile_name is also recorded under that key as an informational value
 * (audited the same way) for display only; it is never itself validated or
 * expanded by Core. PKG_APP_DICT does not know what ip_profile_name means or
 * what keys it should expand to -- the caller supplies the complete
 * key/value list. Commits.
 * @param ip_keys Keys to set, paired positionally with ip_values.
 * @param ip_values Values to set, paired positionally with ip_keys.
 */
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
      );

END PKG_APP_DICT;
/
