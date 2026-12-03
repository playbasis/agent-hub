# Project Memory: JEV evidence boundary

Project Memory may use a decision model to propose a semantic label for a
permitted, sanitized excerpt. A label is not a verified observation, an
owner authorization, a provider receipt, an accepted outcome, or a reason to
change an assumption. Source approval, identity, dates, scope, digests,
revision matching, and permission to act remain deterministic responsibilities
of the owning application. If any of those inputs is missing or uncertain,
the decision remains unconfirmed.

## Synthetic preflight, 2026-11-28

A frozen, synthetic-only 72-prompt preflight tested six separate predicates:
nonbinding suggestion, owner decision, operational execution, target feed
presence, matching acknowledgement, and missing required proof. It produced
413 matching judgments, 10 false positives and nine deferrals across 432
predicate judgments; no transport or schema failures occurred. Seven false
positives inferred feed presence from an acknowledgement or importer run;
three inferred an owner decision from an explicitly unendorsed quotation.
Each of those inferences must remain blocked by ordinary source and identity
checks. No scored false negatives appeared in this small set.

The cases are related variants of 24 previously exposed synthetic origins,
not independent real-world examples. Labels were authored and separately
reviewed by assistant agents, not adjudicated by a human. Counts therefore do
not establish population error rates, calibrated confidence, or suitability
for automated acceptance. Larger repeated runs can measure stability on these
specific examples, but do not make them independent evidence.

## Repeated shadow study

An independently reviewed shadow protocol then completed 8,856 paid calls on
the same frozen synthetic origins and their paired variants. Across 53,136
predicate judgments it recorded 39,812 true negatives, 11,016 true positives,
1,209 false positives, two false negatives, and 1,097 deferrals. There were no
transport or response-schema failures. This is a stability and perturbation
study on a small, previously exposed set, not 53,136 independent validation
examples. It reinforces the exact-source and authority boundaries above; it
does not justify allowing a model to certify a decision.

The provider-reported input usage implies approximately $0.2813 for this
long phase at the then-published input rate. That is a catalog-rate estimate,
not an invoice or a subscription charge. A separate 72-call shadow preflight
and earlier synthetic studies are not included in that phase's cost figure.

## Safety rules

- Default to local metadata-only handling. Approval to read a source is not
  consent to transmit it to a provider.
- Keep prompts, tool results, paths, credentials, and raw transcript text out
  of external evaluation unless an explicit policy and suitable redaction
  independently permit them. Regex secret detection is not a DLP guarantee.
- Preserve quote attribution and distinguish an owner decision, an unselected
  suggestion, an executed operation, feed presence, and an exact importer
  acknowledgement. These predicates can coexist.
- A feed GET is not proof of import; a quote is not proof of a decision; a
  similar session ID is not an exact link; missing evidence is not a failure.
- Freeze test inputs and expected labels before model evaluation, retain
  disagreement and abstention, and re-evaluate on genuinely unseen cases
  before using labels to guide anything beyond review.

The local experiment receipts and exact synthetic inputs remain in the
operator's private output directory; no API credential belongs in this repo.
