# gofmt-action

> **Work in progress** — not yet published to the GitHub Marketplace.

A GitHub Action that checks Go code formatting and reports issues with **inline PR annotations**, **PR comments**, and **colorized log diffs**.

## Usage

```yaml
- uses: actions/checkout@v7
- uses: actions/setup-go@v7
  with:
    go-version: stable
- uses: pivovarit/gofmt-action@main
```

## Features

- **Inline annotations** — formatting issues appear directly on the affected lines in the PR diff
- **Colorized logs** — the full diff is displayed with syntax highlighting in the action logs
- **PR comments** — the diff is posted as a single PR comment, updated on subsequent runs
- **Autofix** — optionally commits and pushes the formatting fixes to the PR branch

## Inputs

| Input | Description | Default |
|---|---|---|
| `formatter` | Formatter to use: `gofmt` or `goimports` | `gofmt` |
| `working-directory` | Directory to check | `.` |
| `post-comment` | Post a PR comment with the diff (requires `pull-requests: write`) | `true` |
| `autofix` | Commit and push formatting fixes to the PR branch (requires `contents: write`) | `false` |

## Examples

### Basic

```yaml
name: Format

on: pull_request

jobs:
  gofmt:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      pull-requests: write
    steps:
      - uses: actions/checkout@v7
      - uses: actions/setup-go@v7
        with:
          go-version: stable
      - uses: pivovarit/gofmt-action@main
```

### With goimports

`goimports` is not part of the Go distribution, so it has to be installed first:

```yaml
- run: go install golang.org/x/tools/cmd/goimports@latest
- uses: pivovarit/gofmt-action@main
  with:
    formatter: goimports
```

### With autofix

```yaml
name: Format

on: pull_request

jobs:
  gofmt:
    runs-on: ubuntu-latest
    permissions:
      contents: write
      pull-requests: write
    steps:
      - uses: actions/checkout@v7
      - uses: actions/setup-go@v7
        with:
          go-version: stable
      - uses: pivovarit/gofmt-action@main
        with:
          autofix: true
```

Commits pushed with the default `GITHUB_TOKEN` don't trigger new workflow runs.

