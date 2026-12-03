"""Pure validation of a frozen trial rubric's selected scoring policy."""

import re


def _identifier(value):
    return isinstance(value, str) and bool(re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._-]{0,63}", value))


def scoring_policy(rubric, checkpoints, participant, checkpoint_id, arm, tasks, source_tasks):
    """Return criterion-specific evidence allowlists after validating the selection.

    Standard text is bounded and must contain visible text; its meaning is left
    to the human facilitator. The helper does not read or mutate trial inputs.
    """
    def require(condition, message):
        if not condition:
            raise ValueError(message)

    require(isinstance(rubric, dict) and set(rubric) == {"schema", "assignments", "criteria"}
            and rubric["schema"] == "project-memory-trial-rubric/1", "Invalid rubric shape or schema.")
    assignments, criteria = rubric["assignments"], rubric["criteria"]
    require(isinstance(assignments, dict) and assignments and isinstance(criteria, dict) and criteria,
            "Missing rubric assignments or criteria.")
    for code, assignment in assignments.items():
        require(_identifier(code) and isinstance(assignment, dict) and assignment
                and all(_identifier(exercise) and value in ("overview", "briefs")
                        for exercise, value in assignment.items()), "Malformed assignment.")
    require(all(_identifier(key) and isinstance(value, dict) and value for key, value in criteria.items()),
            "Malformed checkpoint criteria.")
    require(isinstance(checkpoints, dict) and _identifier(checkpoint_id) and checkpoint_id in checkpoints
            and isinstance(checkpoints[checkpoint_id], dict), "Unknown checkpoint.")
    checkpoint = checkpoints[checkpoint_id]
    exercise, arms, evidence = checkpoint.get("exercise"), checkpoint.get("arms"), checkpoint.get("evidence")
    require(_identifier(exercise) and isinstance(arms, dict) and isinstance(arm, str) and arm in arms
            and arm in ("overview", "briefs"), "Invalid checkpoint arm.")
    require(_identifier(participant) and participant in assignments
            and assignments[participant].get(exercise) == arm, "Participant assignment does not match arm.")
    require(isinstance(evidence, list) and all(_identifier(item) for item in evidence)
            and len(evidence) == len(set(evidence)), "Malformed checkpoint evidence.")
    require(isinstance(tasks, dict) and tasks and all(_identifier(key) for key in tasks)
            and isinstance(source_tasks, (set, frozenset)) and all(_identifier(key) for key in source_tasks),
            "Malformed task policy.")
    require(checkpoint_id in criteria and set(criteria[checkpoint_id]) == set(tasks),
            "Rubric must specify every selected checkpoint criterion exactly once.")
    policy = {}
    for key, entry in criteria[checkpoint_id].items():
        require(isinstance(entry, dict) and set(entry) == {"standard", "sources"}, "Malformed criterion.")
        standard, sources = entry["standard"], entry["sources"]
        require(isinstance(standard, str) and 1 <= len(standard) <= 2000 and bool(standard.strip())
                and all(ord(char) >= 32 or char in "\n\t" for char in standard), "Invalid criterion standard.")
        require(isinstance(sources, list) and all(_identifier(source) for source in sources)
                and len(sources) == len(set(sources)) and set(sources) <= set(evidence)
                and (key not in source_tasks or bool(sources)), "Invalid criterion sources.")
        policy[key] = set(sources)
    return policy
