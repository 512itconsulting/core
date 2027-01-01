# Core Lifecycle Integration Follow-up

## Status

Deferred Core follow-up. Complete the dbpm-side development-lifecycle phases
described in [`development-lifecycle-design.md`](https://github.com/512itconsulting/dbpm/blob/main/docs/development-lifecycle-design.md)
(dbpm repo) before starting this work.

This document originated in the dbpm repo; it moved here because it
primarily specifies Core's implementation. A stub remains at
`dbpm/docs/core-operation-api-followup.md` pointing back to this copy.

## Decision

The Phase 2 implementation currently persists composite-operation state by
generating SQL that directly reads and writes namespaced `CORE` entries in
`APP_DICTIONARY`. This is an intentional temporary implementation boundary,
not the desired long-term interface.

After the current lifecycle work is complete, move operation persistence,
leases, fencing, attempts, and evidence behind a supported Core package API.
dbpm should orchestrate the lifecycle but should not own Core's transactional
state-management rules or depend on the physical layout of Core tables.

This follow-up also owns the generic Core-side administration primitive that
makes the lifecycle capability model convenient to configure, without Core
itself knowing dbpm's specific key names or profile meanings. dbpm already
reads and fails closed on explicit `DBPM_ALLOW_*` keys; it does not currently
expand `DBPM_LIFECYCLE=DEVELOPER` or `DISPOSABLE`, and no package manifest
field should be introduced for target policy.

A schema-wide runtime registry and acknowledgement model built on top of this
operation API was prototyped on a development branch (`core-schema-runtime-architecture.md`)
but held back pending a broader rethink of how much dbpm-specific runtime
state belongs in Core; it is not part of this document and not merged here.

## Lifecycle capability profiles and provisioning

Core's role here is narrower than it first looks: Core owns a generic,
audited, lock-gated Y/N dictionary-flag primitive
(`pkg_app_dict.set_governed_flag_p`/`apply_flag_profile_p`); it is dbpm, not
Core, that owns the specific `DBPM_ALLOW_*` vocabulary and what
`DBPM_LIFECYCLE=DEVELOPER`/`DISPOSABLE` expand to. Core never hardcodes these
key names or profile meanings — a dbpm administration wrapper (or any other
caller) supplies them at call time via `ip_allowed_keys` and
`ip_keys`/`ip_values`. This keeps `pkg_app_dict` a domain-agnostic utility
package rather than one that bakes in one consumer's policy vocabulary, and
matches the boundary elsewhere in this document: dbpm owns deployment mode
and target-policy semantics; Core owns the mechanism that enforces and
audits a lock-gated change no matter whose policy it is.

dbpm's own administration surface (a script or wrapper, not a Core package)
is expected to:

```text
DBPM_ALLOW_MUTABLE_SOURCE
DBPM_ALLOW_SAME_VERSION_REPLACE
DBPM_ALLOW_RUNTIME_REPLACE
DBPM_ALLOW_GRAPH_RESET
DBPM_ALLOW_ENVIRONMENT_RESET
```

call `set_governed_flag_p` with these five keys as its `ip_allowed_keys`, and
expand `DBPM_LIFECYCLE=DEVELOPER`/`DISPOSABLE` into the corresponding
`ip_keys`/`ip_values` pairs passed to `apply_flag_profile_p`, rather than
Core knowing what a profile is. dbpm must continue enforcing only the
resulting explicit capabilities (as read back through `pkg_app_dict.get_val_f`)
so profile use and individually managed keys cannot diverge into parallel
policy paths.

Before implementation, reconcile the final profile mapping with the design's
larger-blast-radius rule: graph reset and environment reset must retain the
explicit grants required by
[`development-lifecycle-design.md`](https://github.com/512itconsulting/dbpm/blob/main/docs/development-lifecycle-design.md#option-3-add-a-policy-gated-development-reset-workflow)
(dbpm repo),
and environment reset must never be implied by either convenience profile —
dbpm's wrapper enforces this by simply never including
`DBPM_ALLOW_ENVIRONMENT_RESET` in a profile's `ip_keys`, not by asking Core to
know the rule.

Core's generic mechanism must:

- restrict flag mutation through Core's existing administrative model;
- validate every key against the caller-supplied allowed list and reject a
  non-`Y`/`N` value;
- record actor, time, previous value, and new value for every change; and
- ensure `DEPLOY_LOCKED=Y` remains authoritative over setting any flag to its
  caller-designated gated value, whatever that flag is.

## Why this should move into Core

- Core is authoritative for installed application and deployment state.
- Lease acquisition, fencing, and attempt sequencing require database-local
  atomicity.
- Direct `APP_DICTIONARY` access couples dbpm to Core's storage schema.
- Repeating concurrency rules in generated SQL makes those rules harder to
  evolve and independently validate.
- Core procedures provide one supported authorization and auditing boundary.

The current split between beginning an operation and acquiring its first lease
also leaves a narrow first-operation race. Competing callers can create or
replace an unleased operation before either caller completes lease acquisition.
The current implementation fails loudly rather than silently corrupting state,
but the final Core API should remove the race entirely.

## Intended Core API

The exact package and type names may be selected with the Core maintainers, but
the supported surface should provide equivalents of:

```text
begin_and_acquire_operation
get_current_operation
renew_operation_lease
record_operation_step
release_operation_lease
```

`begin_and_acquire_operation` must atomically:

1. claim or validate the application's current-operation slot;
2. reject an existing unexpired lease;
3. create the durable operation record;
4. increment the attempt number;
5. assign the fencing token and lease expiry; and
6. commit the complete state transition.

Core should validate operation states, evidence names, lease tokens, lease
expiry, and legal state transitions. Callers must not be able to update an
operation using an expired or superseded fencing token.

## dbpm integration shape

dbpm should invoke the Core API through thin SQL*Plus/SQLcl-compatible calls.
Prefer direct procedure calls such as `EXEC package.procedure(...)` with
machine-readable results emitted by the Core API. Avoid embedding Core's DML,
locking, or transition logic in anonymous PL/SQL blocks generated by dbpm.

The migration should remove the following implementation knowledge from
`src/dbpm/db.py`:

- `DBPM_OP_*` and `DBPM_CURRENT_OP_*` key construction;
- direct `APP_DICTIONARY` DML;
- `SELECT ... FOR UPDATE` lease implementation;
- timestamp and fencing validation SQL;
- evidence-row storage details; and
- operation cleanup rules.

The Python-facing `OperationRecord` and `OperationLease` abstractions may remain
if they continue to match the supported Core API.

## Compatibility and migration

No dbpm release has ever shipped the transitional `APP_DICTIONARY`-based
`DBPM_OP_*`/`DBPM_CURRENT_OP_*` implementation; it exists only on the current
unreleased development branch. There is no production data to migrate and no
compatibility contract to preserve, so this follow-up needs no migration
layer:

- Introduce the Core API and switch dbpm to it as one coherent change; do not
  build dual-read compatibility for the transitional record format.
- Before upgrading a development database to the new Core API, any developer
  with an in-progress composite operation must let it complete or explicitly
  clear it (e.g. via `resume` or a direct cleanup of the transitional
  `CORE`-namespaced `APP_DICTIONARY` entries) under the old implementation
  first. This is a one-time development-environment step, not a supported
  upgrade path — it does not need to be automated or documented for end users.
- Once the Core API lands, delete the transitional `APP_DICTIONARY` read/write
  code from `db.py` outright rather than keeping it as a fallback.

## Acceptance criteria

This follow-up is complete when:

- Core provides a supported, audited administration path for all five
  lifecycle capability keys;
- `DBPM_LIFECYCLE=DEVELOPER` and `DISPOSABLE` expand deterministically to the
  documented explicit keys without bypassing separate high-blast-radius
  grants;
- dbpm reads effective lifecycle policy through a supported Core API rather
  than depending on profile strings or direct dictionary storage;
- dbpm performs no direct DML against Core operation storage;
- beginning an operation and acquiring its initial lease are atomic;
- concurrent acquisition tests run against the supported Core package API;
- expired and superseded fencing tokens are rejected inside Core;
- the transitional `APP_DICTIONARY`-based operation code is removed from
  `db.py` rather than kept as a fallback;
- Core owns validation of legal operation state transitions; and
- dbpm's generated SQL contains only supported Core API calls for composite
  operation management.
