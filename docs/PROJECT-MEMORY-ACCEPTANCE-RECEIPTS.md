# Exact decision acceptance receipts

The Hub can check a private, explicitly reviewed evidence bundle without contacting a provider, repository remote, production system, or partner. This is opt-in through `decisionAcceptance` in a local `project-profile/1`. With no bundle, a decision stays unconfirmed. No new approval is created by installing this feature.

An operator binds a bundle to one exact `projectID` and `decisionKey`. Each binding has a `contract` pin, the timestamp `knownAt`, and a list of `receipts`. A pin is an absolute local `path` plus the lower-case `sha256` of its raw bytes. A receipt approval has a `readback` pin, a separate `authorityRecord` pin, the reviewed `role`, and its own `knownAt`. A matching hash establishes only which bytes were reviewed. The operator, not the Hub or a string inside the receipt, is responsible for verifying the authority record and its linkage to the issuer, scope, and observation.

- A `project-decision-contract/1` file contains `schema`, `projectID`, `decisionKey`, and `contract` (see `ProjectMemoryDecision.Contract`). Its artifact is the SHA-256 of the exact target; it names the owner, deadline when applicable, environment, all required criteria, project-local Gregorian effective date and conditions that would reopen the decision.
- A `project-decision-receipt/1` file has the same project and decision fields plus `contractSHA256`, `authorityRecordSHA256`, ISO-8601 `observedAt`, and `receipt` (see `ProjectMemoryDecision.Receipt`). The criterion, artifact, environment, and manifest, if any, must match. Its provenance date and effective period must equal the contract day. A future approval is not read at an earlier cutoff. An observed timestamp must not follow its approval timestamp.
- Local Search, production promotion, production partner import, and independent Practice verification are distinct. Their reviewed roles are respectively `builder`, `releaseOwner`, `partnerImporter`, and `independentVerifier`. A historical Practice run cannot satisfy independent verification.
- A promotion binding also requires `manifests.branch` and `manifests.production` pins and a `deployedArtifactSHA256`. Each `project-migration-manifest/1` has `artifactSHA256`, the proper `environment` (`branch` or `production`), `complete: true`, and `entries` mapping migration IDs to full SHA-256 checksums. The branch manifest pin must be the contract's `manifestID`; both full checksum maps must match. The Hub does not discover which artifact is deployed or modify either database.
- A partner import target must be derived from the separately pinned feed bound to the same decision, not declared as a verified target in the contract. Its five criteria are sorted `syncID:revision:fingerprint` tuples. The contract artifact is SHA-256 over the UTF-8, NUL-separated fields `partner-target/1`, consumer, `production`, feed digest, and those sorted tuples (no terminal NUL). Each criterion needs a separately approved `importerAcknowledgement` observed no earlier than the feed. A feed GET or five unverified candidate acknowledgements never qualifies.

Only the exact scoped result appears in Deliverables or What needs rechecking. Missing checks are unknown, recorded failure is distinct, and opposing receipts are unresolved. A result expires at the end of its local day, is cleared when the snapshot changes, and receipt links are rechecked before Finder reveals them. “Ready” means the approved records support all specified checks; it is not authorization, live system state, or a new claim of production delivery.

Candidate-event work remains separate: see the **Editorial** section for pinned intake, local audit and feed aggregates. An in-flight session is not an accepted outcome. New evidence should be folded in by approving a completed, scoped receipt; do not repin a changing file just to keep a badge current.

The partner recheck can show **Feed receipt reports 5 target revisions**
when the approved feed is pinned, readable, and not newer than the evidence
cutoff. That count is independent of any import acknowledgement or candidate
ACK count. **View feed receipt** opens an allowlisted local summary of the
production readback, with its original observation time and import limit.
It does not show record IDs, fingerprints, or raw payloads. An explicit
Finder action rechecks the same project, decision, feed and file pin before
revealing the approved source. A changed file, stale project, or missing
receipt cannot supply a new reading. No endpoint is queried.
