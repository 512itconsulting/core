# Core Operation Start and Recovery Contract

## Status and scope

Proposed contract for the next `PKG_CORE_OPERATION` change and its dbpm
integration. The package currently combines creation and reacquisition by
`primary_scope`, keeps one `CORE_OPERATION` row per primary scope, and treats
lease status as the only operation status. That cannot distinguish a new run
from recovery of an interrupted run or retain separate histories for successive
runs on the same scope.

The current Core lease and fencing API has not been released. Its package
signatures, tables, and deployment scripts may be changed together to implement
this contract; there is no released Core operation API to preserve.

Core's contract covers operation identity, lifecycle, scope claims, fencing,
caller-supplied evidence, and recovery reads. The dbpm section below is one
consumer mapping, not a rule Core interprets. This design does not add the
deferred schema-runtime registry or lifecycle capability profiles.

## Responsibility boundary

| Core guarantees | Caller responsibility |
| --- | --- |
| New runs have distinct IDs; exact-ID resumes retain history. | Decide when a new run or resume is appropriate. |
| Scopes, leases, attempts, fencing, and terminal transitions are enforced atomically. | Choose the scopes needed for the work. |
| Immutable optional request metadata and timestamped step evidence are stored and returned. | Define metadata, step names, statuses, and their meanings. |
| Terminal status prevents further mutation or resume. | Verify external work before declaring completion; decide when abandonment is justified. |

Core never interprets an install mode, plan digest, database milestone, runtime
receipt, or filesystem observation. Those meanings belong to dbpm or another
caller.

## Invariants

1. Every new run receives a new Core-generated `operation_id`. Its history is
   retained after completion or abandonment.
2. A recoverable operation cannot be displaced by a new operation with a
   conflicting scope. An explicit resume or abandonment resolves it.
3. A resume names the exact `operation_id`. Core never selects a run to resume
   solely because its primary scope matches.
4. The complete normalized scope set and any caller-supplied request digest
   are immutable for an operation. Core treats the digest as opaque; a caller
   decides whether changed work requires a new operation.
5. Lease state and operation lifecycle state are independent. Releasing or
   expiring a lease does not complete or abandon the operation.
6. Each acquisition increments the attempt number and issues a fresh fencing
   token. Only the current unexpired attempt can mutate operation evidence or
   lifecycle state.
7. Core owns operation rows, scope conflicts, transactions, and legal state
   transitions. Callers use supported package procedures, not table DML.

## Data model

Use `CORE_OPERATION.OPERATION_ID` as the immutable primary key. Add
`LIFECYCLE_STATUS`, an optional opaque `REQUEST_DIGEST`, a terminal timestamp,
and an optional abandonment reason. Core stores no dedicated install mode or
root application field. `ATTEMPT_NUMBER`, `FENCING_TOKEN`, and
`LEASE_EXPIRES_AT` are lease facts. There is no separate lease-status column:
the lease is held only while its token is present and its expiry is in the
future. Release clears the token and expiry; an expired token cannot pass a
fence check even before another attempt acquires the scopes.

Remove the unique constraint on `CORE_OPERATION.PRIMARY_SCOPE` so completed
runs retain distinct rows and histories. A conditional unique index permits at
most one `RECOVERABLE` operation per primary scope; Core queries that row for the
current-operation read. Store the complete normalized scope set in a separate
immutable operation-scope definition table. `CORE_OPERATION_SCOPE` holds only
*live lease claims*. Core checks requested scopes across all recoverable
operations when starting or resuming work; no current-operation pointer is
needed. The index protects the same-primary-scope invariant even if a caller
bypasses the package, while the package enforces broader scope conflicts.

There is no production migration contract for the unreleased operation tables.
Development databases with unfinished operations should be resolved or reset
explicitly before installing the revised schema. Do not silently classify a
released lease as completed work.

## Lifecycle and lease states

| Lifecycle status | Meaning | Permitted next state |
| --- | --- | --- |
| `RECOVERABLE` | Work may be in progress, interrupted, or awaiting reconciliation. | `COMPLETE`, `ABANDONED` |
| `COMPLETE` | Caller verified all required phases and marked the run successful. | None |
| `ABANDONED` | Authorized caller explicitly ended recovery with a reason. | None |

An active lease can exist only on a `RECOVERABLE` operation. Its attempt may be
released or expire while the lifecycle remains recoverable. Completion and
abandonment require a valid fence and atomically clear live claims. A failed
database or runtime step remains recoverable until
an explicit terminal action. Core must reject terminal-state changes from an
expired or superseded attempt.

## Supported package API

Names are illustrative; parameter and output semantics are the contract.

### `start_operation_p`

Inputs: primary scope, complete participant scope set, optional opaque request
digest, actor, and lease duration. Outputs: new operation ID,
attempt 1, fencing token, lease expiry, and a busy/conflict result.

Core validates inputs and scopes before taking its serialization lock. In one
transaction it checks live claims and *recoverable* operations whose stored
scope sets conflict, creates the operation, and acquires
all scopes. A conflicting recoverable run is reported distinctly from a live
lease, with its operation ID so the caller can choose its next action.
No operation row is created on a conflict.

### `resume_operation_p`

Inputs: exact operation ID, expected request digest, actor, and lease duration.
Core requires `RECOVERABLE`. When the operation has a stored digest, the caller
must supply the same value; an omitted or different value fails closed. When
the operation has no stored digest, the caller must omit the expected digest.
Core first reports busy if this operation still has a live lease. It then
checks conflicts with other recoverable operations and live leases, reclaims
this operation's stored scope set, increments the attempt, and returns a new
token and expiry atomically. A terminal or unknown operation fails closed. An
expired attempt cannot later record evidence, even if it still holds an old
token.

### Reads and mutations

- `get_current_operation_p(primary_scope)` returns the current recoverable
  operation identity, optional request digest, lifecycle status, and
  lease summary. A separate lookup by operation ID exposes historical runs.
- `get_operation_scopes_p(operation_id)` returns the immutable normalized scope
  set so callers can verify the target graph during recovery without querying
  Core tables directly.
- `get_operation_steps_p(operation_id)` returns evidence across attempts with
  a documented cursor column order and the attempt number.
- `record_operation_step_p`, `renew_operation_lease_p`, and
  `release_operation_lease_p` require a current fence. Release frees
  live claims but leaves the lifecycle recoverable.
- `complete_operation_p` requires the current fence, records `COMPLETE`,
  releases claims, and clears the token and expiry atomically. Core does not
  require a particular step name or infer whether external work succeeded.
- `abandon_operation_p` requires current fence, an actor and a reason, records
  `ABANDONED`, releases claims, and clears the token and expiry atomically. An expired
  run must first be resumed and fenced; abandonment is never a direct update
  by an unfenced caller.

Supported read APIs must be usable through SQL*Plus/SQLcl-compatible thin
wrappers. Core should return structured OUT values or stable result rows;
callers must not generate anonymous blocks containing Core DML or lock rules.

## Example consumer: dbpm recovery policy

This section defines dbpm's intended use of the generic API. It does not add
Core validation rules. Core lifecycle status controls whether any caller can
resume; dbpm interprets its own step evidence and fresh observations to decide
which work to repeat. A single latest-step field is insufficient because a
later runtime failure must not erase prior database completion evidence.

| Durable evidence across attempts | dbpm recovery action |
| --- | --- |
| Core `COMPLETE` | Report the run completed; ordinary resume stops. |
| `DATABASE_COMPLETE` | Reverify installed database state, then skip database scripts and resume runtime work. |
| `RUNTIME_UNREACHABLE` after database completion | Keep recoverable; reconcile when the host is reachable. |
| `RUNTIME_ACTIVE` without `VALIDATED` | Verify the receipt and live runtime, then validate and complete. |
| `VALIDATED` without Core `COMPLETE` | Recheck required evidence, then call `complete_operation_p`. |
| No reliable database-complete evidence, including a `FAILED` database step | Inspect installed state and the operation plan before deciding whether a script may run again. Never infer failure means no database changes occurred. |

For a runtime-backed operation, dbpm's start sequence is:

1. Compute a canonical plan digest that excludes the Core operation ID and
   other fields added during the handoff. Write a verified, uniquely named
   **pending-operation receipt** with the target, primary and participant
   scopes, digest, and initiating script mode, but without an operation ID.
   Do not replace the receipt describing the currently active runtime.
2. Call `start_operation_p` with the same digest. Core commits and returns the
   new operation ID and fence.
3. Atomically update that pending receipt with the returned ID before executing
   database or runtime work. Reverify the receipt and digest after the update.
4. After runtime activation and validation, promote the verified pending
   receipt to the active-receipt location, then record completion in Core.
   Keep enough prior receipt evidence for rollback and reconciliation. A crash
   between promotion and Core completion is recovered from the pending
   operation's Core evidence and the verified active receipt.

Database-only operations use the same Core start, evidence, and completion
calls, without a runtime receipt handoff. Their recovery plan must remain
available through dbpm's own verified inputs and Core's operation ID and digest.

If the process stops after step 2, the recoverable Core operation exists while
the pending receipt lacks its ID. dbpm reads `get_current_operation_p` for the
receipt's primary scope, compares Core's stored digest with the verified
pending receipt, and checks the expected target and scope set. Only when those
agree may it attach the Core ID to that receipt and resume the exact operation
after its lease is available. If multiple pending receipts could match the same
Core operation, dbpm fails closed rather than guessing. A missing receipt,
digest mismatch, different recorded ID, or contradictory target evidence also
fails closed. The handoff must not start a second operation merely because the
local receipt lacks an ID. Until promotion, the previous active receipt remains
intact; reconciliation must consider the pending receipt if filesystem
activation already occurred.

On ordinary resume, dbpm verifies the receipt for the operation against Core:
the pending receipt before promotion, or the active receipt after promotion.
It checks the ID and digest, then uses the recorded mode for script selection.
An explicit
`resume --as` override must be recorded as a dbpm recovery decision. If it
changes the normalized plan, dbpm must resolve or abandon the old operation
and start a new one; Core enforces exact digest equality on resume.

dbpm needs one documented mapping of its step names and statuses. At minimum preserve
`DATABASE_COMPLETE`, `RUNTIME_UNREACHABLE`, `RUNTIME_ACTIVE`, and `VALIDATED`
as evidence semantics; `FAILED` records a failed attempt, not a terminal Core
lifecycle state. dbpm should record `COMPOSITE_COMPLETE` before calling the
fenced `complete_operation_p`, allowing recovery from a crash between the two.
Core does not require or interpret that step.

## Scope rules

Core checks the complete stored scope set for live and recoverable conflicts
on both start and resume. On resume, it excludes the operation being resumed
from the *recoverable reservation* scan because those are its own reserved
scopes. Its own unexpired lease still returns busy; live claims and recoverable
reservations held by other operations still conflict. Core applies its
documented scope hierarchy and a deterministic claim order. Releasing a lease
permits operations on nonconflicting scopes while reserving the interrupted
run's scopes against an incompatible new start.

dbpm chooses `SCHEMA_LIFECYCLE` for environment reset, every affected
application scope for graph work, and `SCHEMA_RUNTIME` for runtime-changing
work when the shared runtime model is in use. Core does not derive these scopes
from dbpm's plan.

## Transaction and failure behavior

Every mutating procedure documents its commit boundary. Start, resume,
record-step, renew, release, complete, and abandon must be atomic at their
respective boundaries. Busy and validation failures must leave no partial
changes. Callers invoke these procedures outside unrelated open transactions.
Filesystem activation is external to Oracle. dbpm uses durable evidence and
idempotent recovery; Core never claims filesystem success on its own.

## Implementation and verification

1. Revise the unreleased Core operation schema and deployment scripts together:
   add lifecycle and immutable identity fields and stored
   requested scopes. No compatibility wrapper for the old package API is needed.
2. Implement start, resume, complete, abandon, reads, fencing, renewal, step
   evidence, and release under the new contract.
3. Test successive completed runs on one primary scope have distinct IDs and
   intact histories; an unfinished run blocks a new start even after release.
4. Test exact-ID resume after release and expiry, incremented attempts, stale
   token rejection, omitted or mismatched required digest, a digest supplied
   for an operation that has none, terminal-state rejection, and
   participant-scope conflicts across two sessions.
5. In dbpm integration tests, simulate crashes after Core start but before the
   pending receipt gains its ID, after runtime activation but before receipt
   promotion, and after promotion but before Core completion. Verify the
   previous active receipt survives until promotion, recovery finds the same
   operation ID, and completed work is not repeated.
6. Test that an operation resumes against its own reserved scopes after its
   lease is released or expires, that a concurrent resume while its lease is
   live returns busy, and that a conflicting second operation remains blocked.
7. Integrate dbpm through supported Core procedures and remove transitional
   `DBPM_OP_*` / `DBPM_CURRENT_OP_*` table manipulation. Require the new Core
   version for composite lifecycle operations.

No released dbpm version uses the transitional dictionary operation format.
Development-only incomplete operations should be resolved under the old code
before switching, as described in [core-operation-api-followup.md](core-operation-api-followup.md).
