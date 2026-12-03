# Editorial readback

**Editorial flow** retains the counts, dates and source locators in the
project profile, and compares them against recognized retained evidence
where possible. It does not update the profile, make an editorial
decision, or estimate a funnel or acceptance rate.

These three kinds of readback stay separate:

| Cohort | What is checked | What does not follow |
|---|---|---|
| Later production intake | The receipt reconciles the input rows. Inserted rows must agree with new occurrences and candidate/task pairs. An omitted approval count is unknown. | Earlier arrivals and the weekly total belong to another window. Candidate/task pairs are not approvals. |
| Local field audit | A structured receipt reconciles already-published, elapsed and remaining rows, then separates Practice field checks from hosted proof. | A Practice pass is not a hosted or editorial pass. |
| Production feeds | The approved feed receipt must match the same source, scope, day and exact reported revision set. | A feed GET does not establish an import. |

Intake and local field audit use JSON with `schema` set to
`project-editorial-readback/1`, an `observedOn` date matching the
cohort, a `scope`, and integer `counts`. For `production-intake` use
`inputs`, `inserted`, `existing`, `held`, `inactive`, `repeated`,
`newOccurrences` and `candidatePairs`, with optional `approvals`.
For `local-field-audit` use `total`, `published`, `elapsed`,
`remaining`, `practicePassed` and `practiceHeld`, with optional
`hostedPassed`. Prose reports aren't interpreted as these receipts.
Optional `sourceDigest` on a cohort pins the whole approved file. A
changed pin is distinct from a receipt whose counts differ. Without a
pin, the UI describes the result as a comparison with a retained report,
not authenticated proof. An unavailable or unsupported readback leaves
the saved profile context visible and does not turn missing evidence
into zero.

When a checked count differs, the card shows what the retained source
reports for that scope and labels the different saved profile value
underneath; it does not overwrite the profile. If the feed readback is
unavailable, saved feed and import counts do not get a verified headline.
