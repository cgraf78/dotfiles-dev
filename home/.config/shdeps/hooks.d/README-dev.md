# Development dependency hooks

These hooks install development-only tools that cannot be expressed as a
portable package or ordinary repository dependency. Each hook is selected by
the dev-owned Shdeps declarations and must remain safe to run repeatedly.
`cgraf78/agentguard.sh` installs nothing: it publishes the copy that AgentGuard's
guards run from after each update.
