# Repository instructions

Every agent reads [`CLAUDE.md`](CLAUDE.md) first. Its safety rules, workflow and quality
gates apply to any tool, not only Claude Code. Then read the files in `.claude/rules/`
that match the change.

For the .NET code of HomeLab Pulse (`apps/homelab-pulse/backend`), start with
[the C# rules](.claude/rules/dotnet-csharp.md) and
[the async rules](.claude/rules/dotnet-async-concurrency.md). Report the checks you
actually ran.
