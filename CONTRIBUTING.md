# Contributing

Thanks for helping improve Mr. Roboto. Keep changes small, reviewable, and honest in the docs.

## Pull request guidelines

Keep pull requests focused on one thing:

- Fix one bug
- Add one small feature
- Improve one area of documentation
- Add or update tests

Avoid mixing unrelated changes in the same PR.

## Documentation rules

Documentation should describe real behavior in the current codebase. Avoid:

- Large generated documentation dumps
- Unfinished features described as done
- Unsupported platform claims
- Marketing wording or hype
- Repeating the same sections across multiple files

Keep [README.md](README.md) as the main overview and [HELP.md](HELP.md) for troubleshooting and bug reports.

## Runtime behavior

Do not change runtime behavior unless the PR states so clearly. Note any changes to CLI flags, file paths, cookie handling, locking, or resume behavior in the PR description.

## Platform support

- Windows (`roboto.ps1` / `roboto.bat`): stable
- Linux (`roboto.sh`): beta

## Testing

- For Linux changes, run `./tests/test_roboto.sh` and check the relevant items in [TESTING.md](TESTING.md).
- For Windows or runtime changes, include manual test notes: OS, shell/PowerShell version, command run, expected result, actual result, and any relevant log output.

Maintainers may ask for changes if a PR mixes unrelated work, disagrees with actual behavior, changes Windows behavior without explanation, or skips testing.

For bug reports, see [HELP.md](HELP.md#reporting-issues).
