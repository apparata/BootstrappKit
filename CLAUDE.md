# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Build Commands

```bash
swift build          # Build the package
swift test           # Run all tests
swift package clean  # Clean build artifacts
.build/debug/bootstrapp-cli <template> --validate          # Check a template
.build/debug/bootstrapp-cli <template> --param K=V --dry-run   # List what would be written
.build/debug/bootstrapp-cli <template> --build-check         # Generate with sample values and build it
```

## Project Overview

BootstrappKit is a Swift framework (macOS 13+, Swift 5.9+) for project template instantiation. It takes template bundles containing a specification, content files, and optional documentation, then generates fully rendered projects with parameter substitution, conditional file/directory inclusion, and optional Xcode project generation via XcodeGen or the Xcode 27.2 JSON project format.

## Architecture

### Template Processing Pipeline

The core flow in `Bootstrapp.instantiateTemplate()`:

1. **Build context** — Merges date/time variables, specification substitutions, user-provided parameters, and Swift package dependencies into a `[String: Any?]` dictionary
2. **Prepare output** — Creates output directory at `$TMPDIR/Results/YYYY-MM-DD/{rendered name}/` (replacing a previous result), or at `{outputDirectory}/{rendered name}/` when `outputDirectory` is given (failing if it already exists, never deleting)
3. **Build blacklists** — Evaluates conditional expressions (via TemplateKit's condition lexer/parser) to determine which directories and files to exclude
4. **Instantiate directories** — Renders directory names through TemplateKit, creates them in output
5. **Instantiate files** — Renders filenames; for files matching `parametrizableFiles` regex patterns, also renders content through TemplateKit; others are copied verbatim
6. **Project generation** — For `.xcodeProject` type, depends on `specification.projectFormat`: `.xcodeGen` (default) delegates to `XcodeProjectGenerator`, which uses XcodeGen to produce an `.xcodeproj` from a YAML spec; `.json` means the template shipped `<Name>.xcodeproj/project.xcproj` (Xcode 27.2 JSON project format) as content, and `JSONXcodeProjectFinalizer` only checks that it exists and parses (JSON5, trailing commas allowed)

### Key Types

- **`Bootstrapp`** (`Bootstrapp.swift`) — Orchestrator class that drives the entire instantiation pipeline
- **`BootstrappTemplate`** (`Model/BootstrappTemplate.swift`) — Loaded template bundle: specification, content path, documentation (Markin), preview images, presets
- **`BootstrappSpecification`** (`Model/BootstrappSpecification.swift`) — JSON-decoded template config defining project type (`.general`, `.swiftPackage`, `.xcodeProject`, meta-templates), parameters, substitutions, file inclusion rules, and parametrizable file patterns
- **`BootstrappParameter`** (`Model/BootstrappParameter.swift`) — Template parameter with types: `.string` (with optional regex validation and `suggestions`: known values, each a string or `{ "value", "name" }` (`ParameterSuggestion`), offered as choices while any value can still be typed), `.bool`, `.option`; supports conditional dependencies via `dependsOn`
- **`BootstrappPackage`** (`Model/BootstrappPackage.swift`) — Swift package dependency (name, URL, version) to include in generated projects
- **`XcodeProjectGenerator`** (`XcodeProjectGenerator.swift`) — Wraps XcodeGen to generate Xcode projects from YAML specifications. It hands XcodeGen standardized paths: XcodeGen matches a synced folder to its target by comparing a standardized path with one that isn't, so for an output directory spelled with a leading `/private` (e.g. `/private/tmp/...`) a synced folder's `excludes` and `INFOPLIST_FILE`s were silently left out of its membership exceptions
- **`JSONXcodeProjectFinalizer`** (`JSONXcodeProjectFinalizer.swift`) — Validates a template-provided JSON-format project (`project.xcproj`) after rendering
- **`PackageVersionChecker`** (`PackageUpdates/PackageVersionChecker.swift`) — Finds the latest stable version tag of package repositories over git smart HTTP (`/info/refs?service=git-upload-pack`, no `git` or GitHub API needed) and classifies updates as minor/patch or major
- **`PackageAdvisoryChecker`** (`PackageUpdates/PackageAdvisoryChecker.swift`) — Looks up known security advisories (`PackageAdvisory`: GHSA id, severity, affected range, first patched version) for package versions in the GitHub Advisory Database (`api.github.com/advisories?ecosystem=swift&affects=<host/owner/repo>@<version>`). No account needed but limited to 60 requests an hour without a token; a rate limit comes back as a readable failure per package
- **`SpecificationPackageVersionWriter`** (`PackageUpdates/SpecificationPackageVersionWriter.swift`) — Updates package versions in a `Bootstrapp.json` by editing only the `"version"` values as text (preserving formatting), verifying the result decodes
- **`BootstrappPreview`** (`BootstrappPreview.swift`) — Dry run: `Bootstrapp.preview()` lists every content entry with its rendered path, whether it is excluded (and by which include condition) and whether it is parametrized; `previewContent(ofSourcePath:)` renders one file. Nothing is written. Shares `makeContext()` and `InclusionRules` (`InclusionRules.swift`) with `instantiateTemplate()`
- **`BootstrappTemplateValidator`** (`Validation/`) — Checks a template and returns `BootstrappTemplateIssue`s (error/warning, file, line): tags that don't parse, unbalanced `if`/`for`, unknown names and transformers, `dependsOn`/option default mistakes, include rules naming paths that don't exist, unused parameters, unrendered files with tags (not for meta templates), and finally a trial render with default values. `TemplateTagScanner` finds tags with line numbers, since TemplateKit's errors carry none
- **`TemplateBuildChecker`** (`BuildCheck/TemplateBuildChecker.swift`) — Generates a project from a template and builds it (`swift build` for Swift packages; for Xcode projects, the project's Debug scheme with `xcodebuild` for every platform in `SUPPORTED_PLATFORMS`, generic destinations, `CODE_SIGNING_ALLOWED=NO`), returning a `TemplateBuildCheck` (per-platform success, first distinct error lines, log paths). Text parameters without a valid value get samples from their id (`APP_NAME` → `CheckApp`) via `sampleParameters(for:)` / `fillingSampleValues(in:)`. Runs tools through `/usr/bin/xcrun` with `NO_COLOR`; cancelling the task terminates the build. General and meta templates are skipped. Don't run two checks at once: XcodeGen generation changes the current directory
- **`XcodeProjectHeaderTemplate`** (`XcodeProjectHeaderTemplate.swift`) — Writes `xcshareddata/IDETemplateMacros.plist` (file header) for both formats

### Utilities

- **`Path`** — Custom file path abstraction over Foundation; supports path manipulation, file system queries, directory operations, and special directory accessors (home, temp, etc.)
- **`Regex`** — Convenience wrapper around `NSRegularExpression` with string-literal initialization and pattern matching
- **`VersionNumber`** — Semantic version parsing and comparison

### TemplateKit Syntax (../TemplateKit/)

BootstrappKit renders all template content through TemplateKit. The default tag delimiters are `<{` and `}>` (not Mustache `{{ }}`). Note: the doc comment examples in `BootstrappSpecification.swift` use `{{ }}` but this is outdated — actual templates use `<{ }>`.

**Variable substitution:**
```
<{ VARIABLE_NAME }>
<{ parent.child.property }>          (dot notation for nested access)
<{ #lowercased VARIABLE_NAME }>      (transformer)
<{ #uppercased #trimmed NAME }>      (chained transformers)
```

**Built-in transformers:** `#lowercased`, `#uppercased`, `#uppercasingFirstLetter`, `#lowercasingFirstLetter`, `#trimmed`, `#removingWhitespace`, `#collapsingWhitespace`

**Conditionals:**
```
<{ if BOOL_VAR }>...<{ end }>
<{ if not BOOL_VAR }>...<{ end }>
<{ if LICENSE_TYPE == 'MIT' }>...<{ else }>...<{ end }>
<{ if A and B }>    <{ if A or B }>    <{ if not (A and B) }>
```
Operators: `and`, `or`, `not`, `==`, `!=`, parentheses. Boolean evaluation: truthy if value exists and is non-nil (booleans evaluated directly).

**Loops:**
```
<{ for item in items }>
  <{ item.name }>
<{ end }>
```

**Imports:**
```
<{ import "path/to/file.txt" }>
```
Resolved relative to the `root` URL passed to `Template.render(context:root:)`.

**Condition expressions in specification JSON** (for `includeDirectories`/`includeFiles`) use the same expression grammar but are evaluated via `ConditionLexer`/`ConditionParser`/`ConditionalExpression` — the string is the condition itself, not wrapped in tags.

### Dependencies

- **XcodeGen** (2.45.3) — Xcode project generation for `projectFormat: "XcodeGen"` templates
- **TemplateKit** (0.6.0) — Template rendering with condition evaluation
- **Markin** (0.7.1) — Markdown parsing for template documentation

### Conventions

- Models are immutable structs with `withValue()` copy methods for modification
- Files named `.ignored-placeholder` are automatically excluded (allows keeping empty directories in templates)
- Internal `Context` typealias is `[String: Any?]`
