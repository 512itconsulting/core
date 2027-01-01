DECLARE
   l_count NUMBER;
BEGIN
   SELECT COUNT(*) INTO l_count FROM user_sequences
    WHERE sequence_name = 'CORE_DICT_FLAG_AUDIT_SEQ';
   IF l_count = 0 THEN
      EXECUTE IMMEDIATE 'CREATE SEQUENCE CORE_DICT_FLAG_AUDIT_SEQ START WITH 1 INCREMENT BY 1 NOCACHE';
   END IF;

   SELECT COUNT(*) INTO l_count FROM user_tables
    WHERE table_name = 'CORE_DICT_FLAG_AUDIT';
   IF l_count = 0 THEN
      EXECUTE IMMEDIATE q'[
CREATE TABLE CORE_DICT_FLAG_AUDIT
(
  AUDIT_ID         INTEGER       NOT NULL
, APPLICATION_NAME VARCHAR2(30)  NOT NULL
, FLAG_KEY         VARCHAR2(100) NOT NULL
, OLD_VALUE        VARCHAR2(100)
, NEW_VALUE        VARCHAR2(100)
, ACTOR            VARCHAR2(128)
, CHANGED_AT       TIMESTAMP WITH TIME ZONE DEFAULT SYSTIMESTAMP NOT NULL
, CONSTRAINT CORE_DICT_FLAG_AUDIT_PK PRIMARY KEY (AUDIT_ID)
)]';
   END IF;
END;
/

COMMENT ON TABLE  CORE_DICT_FLAG_AUDIT                   IS 'Append-only audit trail for APP_DICTIONARY flag and profile changes made through PKG_APP_DICT.set_governed_flag_p/apply_flag_profile_p. Generic: Core does not interpret FLAG_KEY; the caller defines its own key vocabulary. Never updated or deleted.';
--
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.AUDIT_ID          IS 'PK. Surrogate, from CORE_DICT_FLAG_AUDIT_SEQ.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.APPLICATION_NAME  IS 'The APP_DICTIONARY application_name the flag was changed under.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.FLAG_KEY          IS 'The APP_DICTIONARY key changed; meaning is caller-defined.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.OLD_VALUE         IS 'Value before the change; NULL if the key was previously unset.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.NEW_VALUE         IS 'Value after the change.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.ACTOR             IS 'Caller-supplied actor identity for this change.';
COMMENT ON COLUMN CORE_DICT_FLAG_AUDIT.CHANGED_AT        IS 'Timestamp of the change.';
