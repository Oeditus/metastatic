## v0.49.0

### Changed — MetaAST consolidation & adapter alignment

- **Merged redundant M2 node types** into canonical types with metadata in
  `Metastatic.AST` and language adapters, bringing the canonical MetaAST to 52
  node types (20 Core, 17 Extended, 14 Structural, 1 Native):
  - `:collection` → `:list` with `collection_kind: :init_list` (C++, JS).
  - `:return` → `:early_return` with `kind: :return` (JS).
  - `:try_catch` → `:exception_handling` (JS).
  - `:rescue_clause` → `:match_arm` with `clause_type: :catch` (C++, Dart, Java, JS).
  - JS `:literal` (`subtype: :template_string`) → `:string_interpolation` with
    `style: :template_string` and `quasis:`.
- **Promoted `:language_specific` constructs** into existing canonical M2 types:
  - Agda `infix_decl` → `:fixity`, and normalized Agda `:import` from `module:`
    to `source:`.
  - C++ `LabelStmt` → `:labeled`.
  - Python `Await` → `:async_operation` (`op_type: :await`).
  - Ruby `yield` → `:yield`; `splat` and `kwsplat` (standalone and in hashes) →
    `:spread`.
- **Typespec & validator alignment** in `Metastatic.AST`: added `:wildcard` to
  `core_type()`, `:impl` and `:union` to `container_type()`, generalized
  `:yield` for multi-argument yields, and generalized `:fixity` for both Cure
  and Agda forms.

## v0.48.2

### Fixed — Dart adapter

- **Dart parser bridge (`priv/parsers/dart/`)** — fix infinite recursion (stack
  overflow) in `ToJson` on cascaded index expressions (`..[i]`, `..[i] = v`)
  where `IndexExpression.target` is `null`, and update `FromJson` so single-child
  cascaded index expressions round-trip cleanly without printing a missing
  target.

## v0.48.1

### Fixed — Cure adapter

- **`Metastatic.Adapters.Cure.ToMeta.ensure_cure_compiler/0`** — serialise
  concurrent first-time Cure compiler discovery and escript beam loading with
  `:global.trans/2`, and gate the lock-free fast path on a `:persistent_term`
  readiness flag set only after all `Cure.*` beams finish loading. Prevents
  concurrent async callers from observing a half-loaded escript (such as
  `Cure.Compiler.Lexer` loaded before `Cure.Edition`).

## v0.48.0

### Added — Dart adapter

- **Dart language adapter** (`Metastatic.Adapters.Dart`) with a
  `package:analyzer` subprocess bridge (`priv/parsers/dart/`). Source parses to
  a flat tagged M1 JSON tree; reified trees are printed back by a genuine
  recursive printer and normalised with `package:dart_style`, so edits
  propagate rather than replaying the original file.
  - Covers classes, mixins, enums, extensions, functions, closures,
    collections, `try`/`catch`/`finally`, `switch`/`case` and Flutter widget
    trees. Constructs with no portable analogue keep their native M1 payload
    under `:language_specific`.
  - `Metastatic.Adapters.Dart.Flutter` classifies `StatelessWidget`,
    `StatefulWidget`, `State` and the inherited/render-object widget bases, so
    analysis can tell a widget class from a plain class.
  - Registered as experimental (`@default_experimental`) because the bridge
    needs the Dart SDK and the `analyzer`/`dart_style` packages; a missing
    toolchain degrades to `{:error, reason}` rather than raising or hanging.
  - The bridge is compiled once to a kernel snapshot in the user cache
    (`metastatic/dart`, keyed by the SDK path and source contents) and run
    from there. `dart run` recompiles `package:analyzer` on every invocation
    (about seven seconds per parse); the snapshot runs in about 0.2 seconds.
  - Added to the cross-language conformance matrix for arithmetic snippets.

### Added — `Bridge.Cache.fetch_or_build_file/4`

- **`Metastatic.Adapter.Bridge.Cache.fetch_or_build_file/4`** caches a build
  artefact that is *read* rather than executed. `fetch_or_build/4` requires an
  execute bit, which is right for a compiled binary but wrong for a data file
  such as a Dart kernel snapshot: the presence check failed every time and the
  artefact was rebuilt on each call.
### Changed — Cure adapter (v0.40.0 alignment)

- **`Metastatic.Adapters.Cure.ToMeta`** — updated to align with Cure v0.40.0:
  - Normalises `:doc_comment` nodes (both line `##` and fenced `### ... ###`),
    v0.37–v0.40 `:function_def` metadata (`:clauses`, `:where`,
    `:termination_by`, `:decreasing_by`, `:guards`, `:constraints`, `:effects`,
    stacked `:decorator` lists, `const: true`), `:function_call` `:callee` /
    `:function_type`, and `:macro_def` `:syntax_family` / `:computed_literal`
    rules.
  - Distills `:computed_use` and `:macro_def` `:syntax_segments` into a
    portable, span-free `:distilled_segments` representation (preserving
    recursive `:family` grammars, `:hole`, `:code_hole`, `:raw_hole`,
    `:declarations_hole`, `:repeat`, and `:optional` segments) while stripping
    opaque compiler bookkeeping.
- **`Metastatic.Adapters.Cure.FromMeta`** — expanded Cure source reification
  for Cure v0.37–v0.40 syntax and lossless round-tripping:
  - Renders `const` / `local const`, `termination_by` / `decreasing_by`,
    `obtain` proof destructuring, `conv lhs/rhs => rewrite ...`,
    `induction ... generalizing [...]`, fenced and line `:doc_comment` nodes,
    `precedencegroup`, `lift module`, `public use`, `opaque type`, `let ... in`,
    stacked decorators, graded/implicit parameters (`{@erased ...}`,
    `@linear ...`), `as_pattern`, `forced_pattern`, `named_implicit_pat`,
    `???` holes, `rewrite ... in ...`, `impossible` match arms, exact integer
    literals, `%` remainder, and properly escaped chars/strings/symbols.
  - Re-sugars Cure v0.40.0 operator placeholder lambdas (`_ + 1`, `_ * _`) and
    destructuring parameters (`Some(x): Option(Int)`, `%[a, b]: Tuple(Int, Int)`).
  - Adds a Cure operator precedence table and multiline block argument
    parenthesisation for indentation-safe round-trips, plus lossless
    `:computed_use` rendering from `:distilled_segments`.
- **Tests** — added unit tests for Cure v0.37–v0.40 rendering and live
  compiler round-trip coverage in `test/metastatic/adapters/cure_test.exs`.

## v0.47.0 – v0.47.1

### Added

- **C++ language adapter** (`Metastatic.Adapters.Cpp`) with a native libclang
  subprocess bridge (`priv/parsers/cpp/`), supporting C++17–C++26, header
  dependency resolution, clang resource directory discovery, and parallel
  multi-file parsing, along with 25 fixtures and conformance/round-trip tests.

### Fixed

- Packaged `priv/parsers/cpp/{Makefile,main.cpp}` in the Hex package and
  improved missing libclang header error reporting in `Cpp.Subprocess`.
- Updated `Metastatic.Priv` path resolution and Java adapter subprocess tests.

## v0.46.0

### Changed

- Relicensed the project from the GPL-3.0 / CC-BY-SA-4.0 dual license to the
  MIT License (`LICENSE`, `mix.exs`, `priv/parsers/rust/Cargo.toml`).

## v0.39.0 – v0.45.0

### Added — Go adapter

- `Metastatic.Adapters.Go` implements the full source → M1 → M2 → M1 → source
  pipeline for `.go` files and bare expressions, registered automatically as
  `:go`.
- A dependency-free standard-library bridge uses `go/parser` and `go/format`,
  with structured parse/reification errors and a native self-test.
- The subprocess layer supports prebuilt executables and builds bundled sources
  into a content-addressed user cache, without writing into the installed
  package. Requires Go 1.21 or newer when no prebuilt executable is supplied.
- Portable constructs are abstracted to MetaAST, with native syntax details
  retained for reification. Edited MetaAST children are reified recursively;
  round trips do not simply replay an original source file.
- Go bridge tests, adapter conformance tests, expression/mutation tests and
  realistic generic/collection/concurrency fixtures exercise the complete
  pipeline. CI installs Go and checks the bridge with `go test`, `go vet` and
  `gofmt`.

### Added — JavaScript / TypeScript first-class support

JavaScript and TypeScript were already registered adapters, but a large part of
ordinary JavaScript fell through to the `:language_specific` escape hatch and
the resulting MetaAST did not conform to the M2 meta-model. Both are now
first-class source languages.

**Two dialects, one adapter pair.** `JavaScript` and `TypeScript` remain two
separate language modules (`:javascript`, `:typescript`) sharing
`JavaScript.ToMeta` / `JavaScript.FromMeta`. They are *not* merged because they
do not share an AST: the Babel plugin sets are disjoint, and the TypeScript
plugin reserves identifiers and accepts type syntax that plain JavaScript must
reject. The bridge therefore takes a `--dialect` flag
(`Subprocess.parse/2`), so `let x: number = 1` is a syntax error in JavaScript
and valid TypeScript. Bare expressions (`1 + 2`) are accepted by both.

**Newly abstracted constructs** (previously `:language_specific`):

- `await` → `:async_operation` (`op_type: :await`), so the awaited expression
  stays reachable by the `:http` / `:db` domain patterns.
- `yield` / `yield*` → `:yield` with `:delegate` metadata.
- `...xs` → `:spread` (`context: :expression`); `...rest` in a pattern →
  `:spread` (`context: :pattern`).
- `switch` → `:pattern_match` (`style: :switch`) with one `:match_arm` per
  `case`, `:_` for `default`, and `:falls_through` recording whether the arm
  ends in `break`/`return`/`throw`/`continue`.
- `label: stmt` → `:labeled`, keeping the body as a traversable child.
- `a, b, c` → `:block` (`scope: :sequence`).
- `tag\`a ${b}\`` → `:function_call` with `:tagged_template`.
- Object/array destructuring → `:collection` with `pattern: true`;
  shorthand properties record `shorthand: true`.

**Function parameters are now `:param` nodes.** They were emitted as raw
expressions in the children list, with no `:params` metadata, which failed
conformance for every function. `:function_def` and `:lambda` now carry
`params` (and `arity`) in metadata and only the body as children, matching the
M2 specification. Defaults (`:default`), rest (`:rest`) and destructured
(`:pattern`) parameters are preserved.

**Parser correctness.** `errorRecovery` made Babel return a partial tree for
invalid input — `interface I { a: number }` parsed as three unrelated
statements — so recovered errors are now reported as parse failures.

**Meta-model additions.** The following were emitted by the JavaScript adapter
but absent from `Metastatic.AST`, so `conforms?/1` rejected them:

- node types `:collection`, `:return`, `:try_catch`, `:rescue_clause`,
  `:export`, `:spread`, `:labeled`
- literal subtype `:template_string`
- operator category `:update` (`i++` / `i--`)
- `:loop` with `loop_type: :for_in` / `:for_of`, and C-style `:for` with any
  of its three header slots absent

`AST.canonicalize/1` now also canonicalises MetaAST nodes held *inside*
metadata (`:pattern`, `:default`, `:params`), so two semantically identical
trees no longer differ because the generated source used different line
numbers.
### Added — Rust language adapter (Phases 0–1)

Rust is now a first-class source language: `.rs` files are discovered, parsed,
abstracted to MetaAST and printed back. The parser is
[`syn`](https://docs.rs/syn) (stable, pure Rust, complete grammar) and the
printer is [`prettyplease`](https://docs.rs/prettyplease), driven by a small
bridge CLI in `priv/parsers/rust/`.

- **`priv/parsers/rust/`** — a `cargo` crate (`metastatic-rust-parser`) that
  speaks the same JSON protocol as every other bridge, so
  `Metastatic.Adapter.Bridge` decodes it with no bespoke handling. Modes:
  `parse`, `unparse`, `fmt`, `selftest`.
- **`Metastatic.Adapters.Rust`** — `parse/1`, `to_meta/1`, `from_meta/2`,
  `unparse/1`, `file_extensions/0` (`[".rs"]`), plus `format/1`, `selftest/0`
  and `available?/0`. Discovered automatically by `Languages.Builtin`.
- **`Metastatic.Adapters.Rust.Subprocess`** — toolchain resolution mirroring the
  SQL adapter: prebuilt binary, local release build, `PATH`, then a `cargo run`
  source fallback. A missing toolchain is a clear `{:error, reason}` — never a
  raise, never a hang.
- **`Metastatic.Adapters.Rust.ToMeta` / `.FromMeta`** — the M1 ⇄ M2 mapping:
  literals, operators, calls, `fn`/`struct`/`enum`/`trait`/`impl`/`mod`,
  `use`, `match`, loops, closures, `?`, `.await`, and patterns. Constructs with
  no cross-language analogue are preserved as `:language_specific` carrying the
  original M1 node, so they round-trip exactly.

### Notes

- **Semantic round-trip, not byte-identical.** `prettyplease` normalises
  formatting to rustfmt style, so the target is a re-parsed AST equal to the
  original — which the bridge's `selftest` mode verifies over a corpus covering
  every mapped construct.
- **Bare expressions are accepted.** `syn::parse_file` only accepts items, so the
  bridge retries a failed file parse as an expression; `1 + 2` works, as it does
  for every other adapter.
- **Stdin is never read.** The Elixir side always passes a temp-file path, and a
  missing path is a usage error, so a misconfigured caller fails fast instead of
  blocking on a pipe that will never close.
- Rust-tagged tests (`@tag :rust`) skip cleanly when no toolchain is present.

## v0.38.0

### Added — third-party language plugins (complete)

A host application can now add a language to Metastatic without editing a
single file in Metastatic's source. `examples/third_party_plugin/` is the
worked example and the acceptance test: a separate Mix application that adds
the `:lisp` language, registered at boot, used through the ordinary public API,
and translated to Elixir and Python.

- **Hybrid language registry.** `Metastatic.Languages` is now a façade over
  `Metastatic.Languages.Store` (ETS) instead of a set of compile-time module
  attributes. Built-ins are seeded from `Metastatic.Languages.Builtin` (the
existing source scan, moved and renamed); plug-ins are registered at runtime.
  Every query — `supported_languages/0`, `detect_language/1`, `get_adapter/1`,
  `supported_extensions/0` — sees a runtime registration immediately.
  `detect_language/1` remains a single `:ets.lookup/2` on a
  `read_concurrency: true` table, so the per-file hot path is unchanged.
- **`Metastatic.Languages.register/3` / `unregister/1`.** Registers an adapter
  at runtime with optional `:extensions`, `:experimental?` and
  `:documentation?`. Refuses to shadow an occupied language; `unregister/1`
  refuses the built-ins.
- **`Metastatic.Adapter.Registry.install/1`** and the `:plugins` child-spec
  option. `install/1` is the entry point for a host application, because
  Metastatic's supervisor starts the registry *before* the host's `start/2`
  runs, so the child-spec option is not reachable from there. Failures are
  reported as a list rather than crashing on the first bad entry.
- **`Metastatic.Adapter.Registry.replace/3`.** Unconditionally installs an
  adapter, including over a built-in. Explicit and greppable, for tests that
  need a deterministic adapter without the real toolchain.
- **`Metastatic.Adapter.Plugin`** — a `use` macro that injects
  `@behaviour Metastatic.Adapter`, `file_extensions/0`, and the descriptor
  callbacks the registry reads. It validates `:language` and `:extensions` at
  compile time of the plug-in, where the mistake is.
- **`Metastatic.Adapter.enrich/3`** — the shared "transform then enrich" step.
  All eleven built-in adapters now delegate to it instead of repeating the same
  `case ToMeta.transform(...)` block, so a third-party adapter cannot silently
  omit enrichment.

### Changed

- **`Builder.supported_languages/0` reports `:loaded` honestly**
  (`Code.ensure_loaded?/1`) instead of hard-coding `true`, and includes
  runtime-registered plug-ins.
- **`Languages.parse_language/1` resolves by name** rather than
  `String.to_existing_atom/1`, so a language whose atom was created after
  `Languages` loaded still parses.
- **`Languages.unregister/1` returns `{:error, :builtin}`** for a built-in
  language instead of silently desynchronising the store.

### Fixed

- **`Metastatic.Semantic.ensure_registered_if_empty/0`** — the lazy path called
  by `Adapter.abstract/3`. Calling the unconditional `ensure_registered/0`
  there re-ran every built-in provider, so a test that had deliberately
  narrowed the callback registry had its state overwritten mid-test. The lazy
  path now recovers an empty table and re-applies host-configured providers
  (idempotently) without clobbering a populated one.
- **`Registry.init/1` deadlock.** Plug-ins were installed through
  `register/3`, a `GenServer.call/3` to the process still inside `init/1`.
  They are now written to the store directly.
- **`Registry.normalise_plugin/1` ignored the plug-in's declared language**
  and derived the atom from the module name instead, so
  `MyApp.Adapters.Lisp` registered as `:lisp` only by coincidence and
  `SampleAdapter` registered as `:sample_adapter`.
- **`Registry.register/3` now applies a plug-in's declared descriptor**
  (extensions and flags) by default, so `register(:lang, Mod)` is enough.

### Added — third-party language plugins, phase 0 & 1
Groundwork for shipping language adapters from a host application rather than
compiling them into Metastatic. Two of the four couplings identified in the
architecture review are removed here; registration itself is unchanged.

- **`Metastatic.Adapter.Bridge` — one protocol for every subprocess parser.**
  Nine adapters had grown nine slightly different `decode/1` implementations,
  each accepting a different subset of the response shapes. A bridge emitting
  `{"status": "ok"}` to a decoder expecting `{"ok": true}` failed with
  `"Unexpected parser output"` instead of anything actionable. `decode/1` now
  accepts every shape in use (canonical `ok`/`ast`/`source`/`error`, the legacy
  `status` envelope used by Haskell and Agda, and envelope-less payloads), and
  `run/4`, `encode/1`, `require_executable/2` and `format_error/1` are shared.
  The behaviour (`parse/1`, `unparse/1`, both optional) documents the contract
  for new bridges.
- **`Metastatic.Semantic.ensure_registered/0` — deterministic semantic tables.**
  The OpKind pattern tables and callback registry were populated by a
  module-load side effect, which does not re-run across a VM restart and is
  wiped by `Patterns.clear_all/0`. The failure was silent: `Enricher` simply
  found no patterns and returned the tree unannotated. The new entry point is
  idempotent, runs at boot and lazily before the first abstraction, and calls
  host-configured providers:

      config :metastatic, :semantic,
        pattern_providers: [MyApp.Semantic.RustPatterns],
        callback_providers: [MyApp.Semantic.RustCallbacks]

  A provider that is missing or raises is logged and skipped, so it cannot
  break boot or a parse.
- **`Metastatic.Priv.parser_path/1` searches the host application's `priv/`.**
  A third-party adapter keeps its bridge in its own `priv/`; it is now found
  without configuration (the host is derived from `:metastatic`'s application
  spec). `config :metastatic, :priv_dirs` still overrides.

### Changed

- **`Metastatic.Semantic.Patterns.register/3` is idempotent.** It deduplicated
  nothing before: calling `register_all/0` twice duplicated every pattern and
  changed match precedence. Registration now merges by match key, keeping the
  first spec for a key so a more specific provider registered earlier still
  wins, and preserves registration order.
- All subprocess adapters (Python, JavaScript, Ruby, Java, SQL, March, Cure,
  Haskell, Agda) delegate response decoding to `Metastatic.Adapter.Bridge`.
  Adapter-specific shapes are preserved where the protocol genuinely differs:
  Ruby translates `{"status": "ok", "ast": null}` to
  `"Parse error: syntax error"`, and SQL keeps its `{:ok, ast, %{unsupported: …}}`
  three-tuple for partially-parseable scripts.

### Fixed

- **`Application.get_env/2` returning `nil`.** `Metastatic.Semantic` and
  `Metastatic.Priv` assumed a list for `:semantic` and `:priv_dirs`, so a config
  file (or a test restoring a previous `nil`) crashed them with a
  `FunctionClauseError` in `Keyword.get/3` and `++/2`.
- **`Bridge.run/4` double-prefixed its error message** (`"Bridge failed: Failed
  to run bridge: …"`) because `Subprocess.run/4` already prefixes its own
  failures.

### Fixed — audit remediation, phase 1 (defects)
Eighteen defects found in the 2026-11-18 end-to-end audit. The first six were
**silent semantic changes**: the code compiled, but meant something different.

- **`case` arms: `nil` and `_` no longer collapse into each other.** The
  Elixir reifier used `if pattern, do: ..., else: :_`, so a `nil` pattern
  reified to `:_` — an atom pattern that matches only the atom `:_`. `_`
  likewise became `:_` because it fell through to the symbol-literal clause.
  `_` now has its own `:wildcard` node type, and `nil` is preserved as a real
  pattern. (`lib/metastatic/adapters/elixir/{to,from}_meta.ex`)
- **Empty clause bodies reify to `nil`, not `{:__block__, [], []}`.** A
  `_ -> nil` arm used to unparse as `_ ->` with nothing on the right-hand
  side, which re-parses with a compiler warning and a different meaning.
- **`%{map | key: value}` keeps its update semantics.** The abstraction pass
  rewrote the update into `Map.merge(map, Map.new(...))`, which silently adds
  keys the update form forbids, and nothing restored it. The map is now
  preserved as a `:language_specific` node with `hint: :map_update` and
  reified back to the surface syntax.
- **`nil` is a legal MetaAST child.** `AST.conforms?/1` rejected it, so
  `Validator.validate/2` rejected documents the library itself produces (an
  `if` without `else`, an empty `case` arm).
- **`Metastatic.Adapter.round_trip/2`** now merges the adapter's parse
  metadata into the metadata handed to `from_meta/2` instead of discarding it,
  and its `@spec`/`@doc` match the body (the doctest previously referenced a
  non-existent `MyAdapter`).
- **Elixir adapter: malformed `:fn` fallback.** The "unexpected structure"
  branch returned `{{{:fn, ...}}, ctx}` — a 1-tuple wrapping the AST.
- **Elixir adapter: map-update logging.** A `|` pair logged via
  `Logger.warning/1` and used its `:ok` return value as the pair, producing a
  bogus `{:literal, :symbol, :ok}` child.

Tooling and scaffolding defects:

- **`mix metastatic.gen.supplemental`** emitted `target_language:` and
  `dependencies:`, which are not fields of `Metastatic.Supplemental.Info`, so
  every generated module failed to compile. It now emits `name:`, `language:`,
  `constructs:`, `requires:` and `description:`.
- **Generated tests no longer pass silently.** Scaffolded tests had comment-only
  bodies; they now `flunk/1` until implemented.
- **`mix metastatic.validate-equivalence`** delegates to `AST.canonicalize/1`
  instead of a hand-maintained location-key strip, so adapter bookkeeping
  (`:original_meta`, `:origin`, `:desugar`) no longer makes two semantically
  identical files compare as different.
- **`Metastatic.Supplemental.Validator`** only reports a construct as
  "required" when a registered supplemental claims it. Previously *every*
  unknown node type was reported, so `mix metastatic.supplemental_check` cried
  wolf on ordinary code.
- **`Metastatic.CLI.Inspector`** delegates layer classification to
  `AST.layer/1` (its local copy omitted the whole `:structural` layer) and
  understands canonical `{:pair, meta, [k, v]}` nodes, so maps are no longer
  under-counted.
- **`Metastatic.CLI.Formatter`** no longer raises `CaseClauseError` on a
  conditional with anything other than 2–3 children.
- **`Metastatic.Builder.supported_languages/0`** derives from
  `Metastatic.Languages.all/0` rather than reading a runtime GenServer copy.
- **CI**: `mix credo --strict` and `mix deps.unlock --check-unused` no longer
  run behind `|| true` / `continue-on-error`, and the `quality` alias now
  includes `dialyzer` so local and CI agree.
- **Tests**: `test/support/adapter_helper_test.exs` (300+ lines, previously
  never collected) moved to `test/metastatic/test/`; the Ruby Rails test uses a
  checked-in fixture instead of a path on one developer's disk; `:haskell` and
  `:agda` are excluded only when their toolchain is actually missing.

### Fixed — audit remediation, phase 2 (Elixir adapter fidelity)

A new fixture-corpus round-trip test (`test/metastatic/adapters/elixir/fixture_round_trip_test.exs`)
reifies every file under `test/fixtures/elixir/` and asserts the output
re-parses to a structurally identical AST. It immediately found three more
silent reification bugs:

- **Non-variable function-head patterns were flattened to `_`.**
  `def factorial(0)` round-tripped to `def factorial(_)` — a different
  function with different dispatch. The original pattern is now kept in the
  `:param` metadata under `:pattern` and reified verbatim, so
  `def f(0)`, `def f([])` and `def f({a, b})` all survive.
- **Multi-clause functions emitted only their first clause.**
  `ToMeta.group_function_clauses/1` collapses same-name/same-arity clauses
  into one node carrying `:clauses`, but `FromMeta` ignored that key and
  emitted only the first body — `def factorial(n) when n > 0` vanished
  entirely. Each clause is now reified as its own `def`.
- **Pipes and `with`/`else` lost their surface form.** `x |> f(a)` came back
  as `f(x, a)` and `with ... else ...` came back as a `with` whose body
  contained a synthetic `case _with_result`. Both are now restored from the
  metadata the abstraction pass already recorded (`pipe: true`,
  `original_form: :with_else`).

### Changed — audit remediation, phase 2 (structure)

- **`Metastatic.Subprocess`** — new module owning the "write temp file, shell
  out, always delete the temp file" logic that nine adapter bridges had each
  copied (and drifted apart). All nine bridges now delegate to it, so cleanup
  is guaranteed on every path (including exceptions) and error formatting is
  identical across languages.
- **`Metastatic.Adapter.Registry`** no longer keeps a second extension →
  language map. Detection delegates to `Metastatic.Languages`, whose map is
  derived at compile time; the registry stores adapter overrides only.
- **`Metastatic.Validator`** classifies node types through `AST.layer/1`
  instead of a local copy of the type lists, which had already drifted
  (`:container` was `:extended` there and `:structural` in `AST`).
- **`Metastatic.CLI.Translator`** returns `{:error, reason}` for a language
  with no known extension instead of raising.
- **`mix metastatic.gen.supplemental`** validates construct names instead of
  calling `String.to_atom/1` on arbitrary CLI input.

### Added

- `:wildcard` MetaAST node type (core layer) for the `_` pattern.
- `Metastatic.NL.AST.text/2` with an `include_code:` option. `text/1` keeps its
  existing behaviour (code omitted) so prose linting never sees source code.
- `Metastatic.Subprocess` with `run/4`, `with_temp_file/3`, `write_temp_file/2`
  and `format_error/1`.

