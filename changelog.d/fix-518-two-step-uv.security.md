- `SKILL.md` starts `introspect.py` in the two-step uv form
  (`uv python find --system`, then `uv run --python "$PY"`), so a `.venv`
  in the session's directory can no longer supply the interpreter (CWE-427,
  lufox-digital/skill-repo-skill#518). `allowed-tools` no longer grants
  `Bash(uv:*)`, which let any plain `uv run` start without a prompt.
