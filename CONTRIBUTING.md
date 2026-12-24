# Contributing

Share ideas in [r/Keep_SandersTek](https://www.reddit.com/r/Keep_SandersTek/). If something isn’t working, [Troubleshooting](docs/troubleshooting.md) may already know it.

## Reporting a bug

Stuck building on Ubuntu? Ask for build help in [r/Keep_SandersTek](https://www.reddit.com/r/Keep_SandersTek/) with the source tag, Ubuntu and Flutter versions, the command that failed and its first error. Remove personal paths, credentials and private data before posting. We help with the [documented Wayland source build](docs/ubuntu-wayland.md). Distro packaging and Linux desktop support belong to whoever ships the package.

Use the [bug report form](https://github.com/sanderstekpublic-lgtm/STEK-Keep/issues/new?template=bug-report.yml). Include the following in your report.

- Your Keep version and build from **Settings → System**, and the platform (Windows, Android or Ubuntu).
- What you did, what you expected, and what actually happened.
- Relevant lines of source code, diagnostic output or a stack trace that supports your report.

Reports without supporting technical evidence may be closed.

Remove credentials, private prompts, device identifiers and personal content from anything you submit. Report suspected security vulnerabilities privately using [SECURITY.md](SECURITY.md).

## Contributing code

Changes are welcome under Keep's existing license. Submit work you have the right to license under the project's terms and identify any third-party material and its license.

- Start with the owning module and the [architecture map](DISPOSITION.md).
- Follow the [development guide](docs/development.md) to build an isolated debug app.
- Read [How Keep works](docs/how-keep-works.md) before changing what a model is told. Changing a [provider](docs/provider-files.md) or [Figure](docs/figure-files.md) file format means changing its page too.
- Keep changes focused. Preserve existing vault data, portable formats and platform identities.
- Run the relevant tests and analyzer checks. Exercise the affected real app workflow on the supported target. For model-facing work, use your own credential and a fictional Figure with the actual endpoint. For sync, use your own isolated project and paired lab devices.
- Describe the change, outcome and tested platform in your pull request.
