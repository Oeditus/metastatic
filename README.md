<img src="https://raw.githubusercontent.com/Oeditus/metastatic/main/stuff/img/logo-128x128.png" alt="Metastatic" width="128" align="right">

# Metastatic

**Cross-language code meta-model library using unified MetaAST representation**

Metastatic provides a unified MetaAST (Meta-level Abstract Syntax Tree) intermediate representation for parsing, transforming, and translating code across multiple programming languages using a three-layer meta-model architecture.

## Vision

Parse once, use everywhere. A universal meta-model for program syntax that enables cross-language code transformation and tooling.

**Metastatic provides the foundation** - the MetaAST meta-model and its language adapters. Cross-language analysis and linting tools are provided by the companion Elixir library [MetaCredo](https://github.com/Oeditus/metacredo), which can handle and lint whatever sources `metastatic` understands.

## Key Features

- **Layered Architecture**: Three-layer MetaAST design (M2.1 Core, M2.2 Extended, M2.3 Native)
- **Language Adapters**: Bidirectional M1 ↔ M2 transformations for multiple languages
- **Round-Trip Fidelity**: Transform source → MetaAST → source with >90% accuracy
- **Meta-Model Foundation**: MOF-based meta-modeling (M2 level) for universal AST representation
- **Cross-Language Equivalence**: Semantically equivalent code produces identical MetaAST across languages
- **Semantic Enrichment**: OpKind metadata system for accurate operation detection (DB, HTTP, file, cache, auth, queue, external API)

## Scope

**What Metastatic Provides:**
- MetaAST meta-model (M2 level) with three layers
- Natural Language MetaAST (NL-MetaAST) for prose and documentation analysis (see [METAST_NL_SPEC.md](METAST_NL_SPEC.md))
- Language adapters (Agda, C++, Cure, Dart, Elixir, Erlang, Go, Haskell, Java, JavaScript, LFE, March, Markdown, Python, Ruby, Rust, SQL, TypeScript; English and Spanish for prose)
- Parsing, transformation, and unparsing infrastructure
- Cross-language semantic equivalence validation
- Semantic enrichment (OpKind metadata for code; voice, hedging, and readability for prose)
- Prose linting CLI (`mix metastatic.lint.prose`)

**What Metastatic Does NOT Provide:**
- Static analysis (see [MetaCredo](https://github.com/Oeditus/metacredo), an Elixir library that performs cross-language static analysis and linting on whatever sources `metastatic` understands)

Metastatic is a **foundation library** that other tools build upon.

## Quick Start

Metastatic requires Erlang/OTP 27 or newer for its built-in `:json` module.
`Metastatic.JSON` handles JSON without an external runtime dependency, preserving
Elixir `nil` as JSON `null`.

### CLI Tools

Metastatic provides command-line tools for cross-language translation, AST inspection, and equivalence validation:

```bash
# Cross-language translation
mix metastatic.translate --from python --to elixir hello.py
mix metastatic.translate --from elixir --to python lib/module.ex --output py_output/

# AST inspection (tree format)
mix metastatic.inspect hello.py

# AST inspection (JSON format) — the output is pure JSON, so it pipes
mix metastatic.inspect --format json hello.py | jq '.type'

# Filter by layer
mix metastatic.inspect --layer core hello.py

# Extract variables only
mix metastatic.inspect --variables hello.py

# Check semantic equivalence
mix metastatic.validate_equivalence hello.py hello.ex

# Show detailed differences
mix metastatic.validate_equivalence --verbose file1.py file2.ex

# Every task documents its own options
mix metastatic.translate --help
```

#### Exit codes

Every `mix metastatic.*` task distinguishes a **usage error** from a
**failed operation**, so a script can react differently:

| Code | Meaning |
|------|---------|
| `0`  | success |
| `1`  | the task ran, but the operation failed (not equivalent, issues found, …) |
| `2`  | usage error: bad flag, missing argument, unknown language, nothing to lint |


### Using Language Adapters

Source and document adapters are discovered automatically from the installed modules. Go is registered as `:go` and handles `.go` files.

#### Go

The Go adapter uses `go/parser` and `go/format` from the Go standard library;
it has no third-party Go module dependencies. Install **Go 1.21 or newer**,
or provide a prebuilt `metastatic-go-parser` executable on PATH. On first use,
the adapter builds the bundled sources into the user's cache directory
(`metastatic/go` under the platform user-cache root); subsequent calls reuse
the executable until the sources change. The installed package can be read-only,
but the cache directory must be writable when building from source.

Complete Go files and bare expressions are accepted. Common constructs map to
portable MetaAST nodes, while Go-specific details are retained for reification.
Output is formatted by `go/format`, not byte-identical to the input. Ordinary
inline comments may move to safe syntax boundaries; build constraints, compiler
directives and cgo preambles retain their required attachment. Parsing
checks syntax, not package resolution or type correctness; use `go test` or
`go build` to validate the generated program in its project.

```elixir
{:ok, doc} = Metastatic.Builder.from_source("a + 2", :go)
{:ok, "a + 2"} = Metastatic.Builder.to_source(doc)

# File extensions select the adapter automatically.
{:ok, doc} = Metastatic.Builder.from_file("main.go")
{:ok, source} = Metastatic.Builder.to_source(doc)
```

For a deployment without a Go toolchain, prebuild the bridge before deploying:

```bash
go -C priv/parsers/go build -o /your/bin/metastatic-go-parser .
```

`Metastatic.Adapters.Go.Subprocess.format/1` formats source directly, and
`selftest/0` checks the parser/printer protocol on the selected executable.

#### Dart

The Dart adapter uses `package:analyzer`'s `parseString/1` to parse and
`package:dart_style` to normalise reified output, both from a subprocess
bridge. Install the **Dart SDK** (`dart` on PATH, 3.6 or newer), or provide a
prebuilt `metastatic-dart-bridge` executable. The bridge's dependencies
(`analyzer`, `dart_style`) are resolved from the Dart pub cache.

On first use the adapter compiles the bundled bridge to a kernel snapshot in
the user's cache directory (`metastatic/dart` under the platform user-cache
root); subsequent calls reuse the snapshot until the sources change. The
snapshot is a data file the `dart` VM reads, not an executable, so the cache
checks for a regular file rather than an execute bit. The installed package
can be read-only, but the cache directory must be writable when compiling
from source.

Compiling once matters here: `dart run` recompiles `package:analyzer` on every
invocation (about seven seconds per parse), while the snapshot runs in about
0.2 seconds.

Complete Dart files and bare expressions are accepted. Flutter source is Dart
source, so widget trees parse and round-trip unchanged;
`Metastatic.Adapters.Dart.Flutter` additionally classifies
`StatelessWidget`/`StatefulWidget`/`State` class shapes.

```elixir
{:ok, doc} = Metastatic.Builder.from_source("var x = 1 + 2;", :dart)
{:ok, source} = Metastatic.Builder.to_source(doc)

# File extensions select the adapter automatically.
{:ok, doc} = Metastatic.Builder.from_file("main.dart")
```

For a deployment without a Dart toolchain, prebuild the snapshot before
deploying:

```bash
cd priv/parsers/dart
dart compile kernel bin/bridge.dart -o /your/bin/metastatic-dart-bridge.dill
```

`Metastatic.Adapters.Dart.Subprocess.selftest/0` checks the parser/printer
protocol on the selected bridge.

#### C++
The C++ adapter uses [libclang](https://clang.llvm.org/doxygen/group__CINDEX.html)
via a compiled C++ bridge; it needs LLVM/Clang development headers at build
time. On first use the adapter builds the bundled sources with Make; subsequent
calls reuse the binary. The bridge auto-detects C++ standards (C++26 down to
C++17) and discovers system include paths from the host compiler.

Header files (`.hpp`, `.h`, etc.) are supported: the parser automatically
resolves implicit dependencies by scanning sibling `.cpp` files for the
correct include order. Multiple files are processed in parallel (up to
`nproc` threads via `-j`).

Complete files and bare expressions are accepted. Undeclared identifiers in
expression snippets are resolved automatically so that `a + 2` parses without
a full translation unit.

```elixir
# Parse expressions via Builder (auto-wrapping for standalone snippets)
{:ok, doc} = Metastatic.Builder.from_source("a + 2", :cpp)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+],
         #      [{:variable, [], "a"}, {:literal, [subtype: :integer], 2}]}

{:ok, doc} = Metastatic.Builder.from_source("foo(x, 42)", :cpp)
doc.ast  # => {:function_call, [name: "foo", ...], [...]}

# File extensions select the adapter automatically
{:ok, doc} = Metastatic.Builder.from_file("matrix.hpp")
{:ok, source} = Metastatic.Builder.to_source(doc)

# Full-file parse → MetaAST → round-trip
alias Metastatic.Adapters.Cpp
{:ok, ast} = Cpp.parse("int add(int a, int b) { return a + b; }")
{:ok, meta_ast, metadata} = Cpp.to_meta(ast)
{:ok, ast2} = Cpp.from_meta(meta_ast, metadata)
{:ok, source} = Cpp.unparse(ast2)
```

For deployments without LLVM headers, prebuild the bridge:

```bash
make -C priv/parsers/cpp -j
# or place the binary on PATH:
cp priv/parsers/cpp/bin/metastatic-cpp-parser /your/bin/
```

Extra include paths for projects with non-standard layouts:

```elixir
# In config/config.exs
config :metastatic, cpp_include_paths: ["/path/to/project/include"]
```

#### Agda & Haskell

```elixir
alias Metastatic.Adapters.{Agda, Haskell}
alias Metastatic.Adapter

# Parse Agda source code (Haskell parser bridge)
{:ok, doc} = Adapter.abstract(Agda, "1 + 2", :agda)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], ...}

# Parse Haskell source code
{:ok, doc} = Adapter.abstract(Haskell, "1 + 2", :haskell)
```

#### Cure & March

```elixir
alias Metastatic.Adapters.{Cure, March}
alias Metastatic.Adapter

# Parse Cure source code (native MetaAST alignment)
{:ok, doc} = Adapter.abstract(Cure, "fn add(a, b) = a + b", :cure)
doc.ast  # => {:function_def, [name: "add", params: [...]], [...]}

# Parse March source code (OCaml parser bridge)
{:ok, doc} = Adapter.abstract(March, "mod Math \n fn sum(x, y) = x + y", :march)
```

#### Elixir & Erlang

```elixir
alias Metastatic.Adapters.{Elixir, Erlang}
alias Metastatic.{Adapter, Document}

# Parse Elixir source code
{:ok, doc} = Adapter.abstract(Elixir, "x + 5", :elixir)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], 
         #      [{:variable, [], "x"}, {:literal, [subtype: :integer], 5}]}

# Parse Erlang source code
{:ok, doc} = Adapter.abstract(Erlang, "X + 5.", :erlang)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], 
         #      [{:variable, [], "X"}, {:literal, [subtype: :integer], 5}]}

# Round-trip transformation
source = "x + y * 2"
{:ok, result} = Adapter.round_trip(Elixir, source)
result == source  # => true

# Convert back to source
{:ok, source} = Adapter.reify(Elixir, doc)

# Cross-language equivalence
elixir_source = "x + 5"
erlang_source = "X + 5."

{:ok, elixir_doc} = Adapter.abstract(Elixir, elixir_source, :elixir)
{:ok, erlang_doc} = Adapter.abstract(Erlang, erlang_source, :erlang)

# Both produce semantically equivalent MetaAST!
# (only variable naming differs: "x" vs "X")
```

#### Python

```elixir
alias Metastatic.Adapters.Python

# Parse Python arithmetic
{:ok, doc} = Adapter.abstract(Python, "x + 5", :python)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], 
         #      [{:variable, [], "x"}, {:literal, [subtype: :integer], 5}]}

# Parse Python class
source = """
class Calculator:
    def __init__(self, value=0):
        self.value = value
    
    def add(self, x):
        self.value += x
        return self
"""
{:ok, doc} = Adapter.abstract(Python, source, :python)
# doc.ast contains {:language_specific, :python, ...} for class definition
```

#### Ruby

```elixir
alias Metastatic.Adapters.Ruby

# Parse Ruby code
{:ok, doc} = Adapter.abstract(Ruby, "x + 5", :ruby)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], 
         #      [{:variable, [], "x"}, {:literal, [subtype: :integer], 5}]}

# Parse Ruby class with method chaining
source = """
class Calculator
  attr_reader :value
  
  def initialize(initial = 0)
    @value = initial
  end
  
  def add(x)
    @value += x
    self
  end
end
"""
{:ok, doc} = Adapter.abstract(Ruby, source, :ruby)
# doc.ast contains {:language_specific, :ruby, ...} for class definition
```

#### Haskell

```elixir
alias Metastatic.Adapters.Haskell

# Parse Haskell arithmetic
{:ok, doc} = Adapter.abstract(Haskell, "x + 5", :haskell)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], 
         #      [{:variable, [], "x"}, {:literal, [subtype: :integer], 5}]}

# Parse Haskell function with type signature
source = """
factorial :: Int -> Int
factorial 0 = 1
factorial n = n * factorial (n - 1)
"""
{:ok, doc} = Adapter.abstract(Haskell, source, :haskell)
# doc.ast contains {:language_specific, :haskell, ...} for type signature and function

# Parse data type definition
source = "data Maybe a = Nothing | Just a"
{:ok, doc} = Adapter.abstract(Haskell, source, :haskell)
# doc.ast contains {:language_specific, :haskell, ...} for algebraic data type
```

#### JavaScript & TypeScript

```elixir
alias Metastatic.Adapters.{JavaScript, TypeScript}

# Parse JavaScript code
{:ok, doc} = Adapter.abstract(JavaScript, "const sum = (x, y) => x + y;", :javascript)

# Parse TypeScript with interface and type annotations
source = """
interface User {
  id: number;
  name: string;
}

function getUser(id: number): User {
  return { id, name: "Alice" };
}
"""
{:ok, doc} = Adapter.abstract(TypeScript, source, :typescript)
```

#### SQL
SQL parsing uses the native `sqlparser-rs` CLI. Hex packages include its portable
Rust sources, manifest, and lockfile under `priv/parsers/sql`; they do not ship a
machine-specific executable. Install Rust/Cargo for automatic compilation on the
first SQL parse, or install `metastatic-sql-parser` on `PATH`.

To prebuild the parser in a consuming project's dependency checkout:

```bash
cargo build --release --locked --manifest-path deps/metastatic/priv/parsers/sql/Cargo.toml
```

Metastatic discovers the resulting `target/release/metastatic-sql-parser`
automatically. For read-only releases, build before assembling the release, or
install that executable on the deployment host's `PATH`. Rust/Cargo and writable
build storage are needed only when compiling from source; a prebuilt parser does
not need the Rust toolchain at runtime.

If SQL works in a source checkout but reports missing parser assets when used as
a dependency, check the installed package: `priv/parsers/sql/Cargo.toml`,
`Cargo.lock`, and `src/main.rs` must all exist. Rebuilding unrelated indexes or
changing SQL dialects cannot repair a package that omitted those files.

```elixir
alias Metastatic.Adapters.SQL
alias Metastatic.Adapter

# Parse SQL queries (multi-dialect powered by sqlparser-rs)
{:ok, doc} = Adapter.abstract(SQL, "SELECT id, name FROM users WHERE age > 18", :sql)
doc.ast  # => {:function_call, [name: "SELECT", op_kind: [domain: :db, operation: :query, target: "users", ...]], ...}

# Parse expressions for cross-language equivalence
{:ok, doc} = Adapter.abstract(SQL, "x + 5", :sql)
doc.ast  # => {:binary_op, [category: :arithmetic, operator: :+], ...}
```

#### Markdown

Markdown is a first-class citizen: it has its own adapter, its own M1 CST, and a
full M1 ↔ M2 pipeline into NL-MetaAST. Prose linting, readability metrics and
validation therefore work on Markdown documents unchanged, while code blocks
and inline code stay opaque (source code is never linted as prose).

~~~~elixir
alias Metastatic.Adapters.Markdown
alias Metastatic.NL.{AST, Lint}

source = """
# Release Notes

The migration was executed by the operator. See the [docs](https://hexdocs.pm).

- [x] shipped
- [ ] pending

```elixir
def hello, do: :world
```
"""

{:ok, cst} = Markdown.parse(source)
{:ok, ast, metadata} = Markdown.to_meta(cst)

AST.headings(ast) |> Enum.map(&AST.get_meta(&1, :level))   # => [1]
AST.code_blocks(ast) |> Enum.map(&AST.children/1)          # => ["def hello, do: :world"]
AST.links(ast) |> Enum.map(&AST.get_meta(&1, :destination)) # => ["https://hexdocs.pm"]

# Prose rules run on prose only — the code fence is not linted
issues = Lint.Runner.lint(ast)
Enum.map(issues, & &1.rule)  # => [:avoid_passive_voice]

# Reify back to Markdown
{:ok, cst2} = Markdown.from_meta(ast, metadata)
{:ok, markdown} = Markdown.unparse(cst2)
~~~~

The same pipeline is available through the generic API:

```elixir
{:ok, ast} = Metastatic.quote("# Hello\n\nWorld **bold**.", :markdown)
{:ok, md}  = Metastatic.unquote(ast, :markdown)
# => {:ok, "# Hello\n\nWorld **bold**."}

# Lint a Markdown file from the CLI
#   mix metastatic.lint.prose README.md
```

### Supported Languages Assessment Matrix

| Language | Adapter Module | File Extensions | Parser Engine & Subprocess Bridge | Round-Trip Fidelity | Semantic Domain Support | Quality Rating |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **C++** | `Metastatic.Adapters.Cpp` | `.cpp`, `.cxx`, `.cc`, `.hpp`, `.hxx`, `.ipp`, `.hh`, `.h` | `libclang` via compiled C++ Subprocess bridge (`priv/parsers/cpp/main.cpp`). Auto-builds with Make + LLVM headers. Parallel multi-file processing (`-j`). Automatic header dependency resolution for standalone `.hpp` files. | **>95%** | Classes, structs, unions, namespaces, templates (partial specialisation), C++17/20/23 (concepts, `requires`, constexpr if, structured bindings, ranges), lambdas, exceptions, operator overloading | **Superb (9.5/10)** |
| **Cure** | `Metastatic.Adapters.Cure` | `.cure` | In-process BEAM (`Cure.Compiler.Lexer`/`Parser`) with CLI Subprocess fallback. Zero IPC overhead when linked. | **>99%** | Native MetaAST architecture, OTP actors, FSMs, binary segments, proof containers | **Superb (10/10)** |
| **Dart** | `Metastatic.Adapters.Dart` | `.dart` | Dart `package:analyzer` (`parseString`) via Subprocess bridge (`priv/parsers/dart/bin/bridge.dart`); reified trees printed back and normalised with `package:dart_style`. Flutter source is Dart source, so widgets parse and round-trip unchanged; `Metastatic.Adapters.Dart.Flutter` classifies `StatelessWidget`/`StatefulWidget`/`State` class shapes. | **>95%** | Classes, mixins, enums, extensions, functions, closures, collections, `try`/`catch`/`finally`, `switch`/`case`, Flutter widget trees | **Superb (9.5/10)** |
| **Elixir** | `Metastatic.Adapters.Elixir` | `.ex`, `.exs` | Native BEAM (`Code.string_to_quoted/2` & `Macro.to_string/1`). Zero IPC overhead. | **>98%** | `Ecto.Repo`, `Req`, `HTTPoison`, `Finch`, `Tesla`, `Cachex`, `Guardian`, `Oban` | **Superb (10/10)** |
| **Erlang** | `Metastatic.Adapters.Erlang` | `.erl`, `.hrl` | Native BEAM (`:erl_scan`, `:erl_parse`, `:erl_prettypr`). Zero IPC overhead. | **>98%** | OTP `gen_server`, `supervisor`, `Mnesia`, `:httpc`, `:file`, `:filename` | **Superb (10/10)** |
| **March** | `Metastatic.Adapters.March` | `.march`, `.mch` | Native OCaml parser/unparser via Dune Subprocess JSON bridge (`priv/parsers/march`). | **>96%** | March modules, actors, handlers, state management | **Superb (9.5/10)** |
| **Python** | `Metastatic.Adapters.Python` | `.py`, `.pyw` | Python 3 `ast` module via standard Subprocess JSON bridge (`priv/parsers/python/parser.py`). | **>95%** | `builtins`, `os`, `pathlib`, `requests`, `httpx`, `aiohttp`, `sqlalchemy`, `redis`, `celery` | **Superb (9.5/10)** |
| **Ruby** | `Metastatic.Adapters.Ruby` | `.rb` | Ruby `parser` / `unparse` gems via Subprocess JSON bridge (`priv/parsers/ruby/parser.rb`). | **>95%** | `File`, `FileUtils`, `IO`, `Net::HTTP`, `HTTParty`, `Faraday`, `ActiveRecord`, `Redis`, `Sidekiq` | **Superb (9.5/10)** |
| **JavaScript** | `Metastatic.Adapters.JavaScript` | `.js`, `.mjs`, `.cjs`, `.jsx` | `@babel/parser` & `@babel/generator` via Node.js Subprocess bridge (`priv/parsers/javascript/parser.js`). Dialect selected per adapter (`--dialect=javascript`), so TypeScript-only syntax is rejected. Auto dependency installation on demand. | **>96%** | Node `fs`, `path`, `fetch`, `axios`, `got`, `superagent`, `express`, `pg`, `ioredis`, `jsonwebtoken` | **Superb (9.5/10)** |
| **TypeScript** | `Metastatic.Adapters.TypeScript` | `.ts`, `.tsx` | Same bridge with `--dialect=typescript` (`typescript` + `jsx` plugins). Type annotations, interfaces, type aliases and enums are preserved. | **>96%** | Inherits all JS domain patterns + loss-free type annotation metadata preservation | **Superb (9.5/10)** |
| **Haskell** | `Metastatic.Adapters.Haskell` | `.hs`, `.lhs` | `ghc-exactprint` / `haskell-src-exts` via Subprocess bridge (`priv/parsers/haskell/`). | **>92%** | `System.IO`, `Data.ByteString`, `Network.HTTP.Simple`, `Network.Wreq` | **Superb (9.0/10)** |
| **SQL** | `Metastatic.Adapters.SQL` | `.sql` | `sqlparser-rs` multi-dialect parser via native CLI bridge (`priv/parsers/sql`). | **>98%** | ANSI, PostgreSQL, MySQL, SQLite queries, CRUD statements, semantic `:db` OpKind enrichment | **Superb (9.5/10)** |
| **Markdown** | `Metastatic.Adapters.Markdown` | `.md`, `.markdown` | Pure-Elixir block + inline parser (no external toolchain). Produces NL-MetaAST, so prose linting, readability and validation apply unchanged. | **>95%** | Headings, lists, task lists, code fences, block quotes, GFM tables, links/images, emphasis; code stays opaque to prose rules | **Superb (9.5/10)** |

### Adding a New Language

Languages are **plug-ins**: you do not edit any core file to add one. Drop a
module in `lib/metastatic/adapters/` that implements `@behaviour
Metastatic.Adapter` and `Metastatic.Languages` discovers it at compile time,
deriving the language atom from the module name
(`Metastatic.Adapters.Rust` → `:rust`) and the extension map from
`file_extensions/0`. The extension map, supported-language list and error
messages all update automatically.

```elixir
defmodule Metastatic.Adapters.Rust do
  @behaviour Metastatic.Adapter

  @impl true
  def parse(source), do: Metastatic.Adapters.Rust.Subprocess.parse(source)

  @impl true
  def to_meta(ast) do
    # M1 → M2; returns {:ok, meta_ast, metadata}
  end

  @impl true
  def from_meta(meta_ast, metadata) do
    # M2 → M1
  end

  @impl true
  def unparse(ast), do: Metastatic.Adapters.Rust.Subprocess.unparse(ast)

  @impl true
  def file_extensions, do: [".rs"]
end
```

Discovery can be tuned without touching core code via config
(`config :metastatic, :languages, include: [...], exclude: [...],
experimental: [...], documentation: [...]`).

For the full walkthrough — parsing strategies (native BEAM vs. subprocess
bridge), the M1 ⇄ M2 mapping, semantic OpKind enrichment, the conformance test
suite, round-trip fidelity targets, and Ragex integration — see the
**[Adapter Authoring Guide](ADAPTER_GUIDE.md)**.

### Working with MetaAST Directly

```elixir
alias Metastatic.{AST, Document, Validator}

# Create a MetaAST document (uniform 3-tuple format)
ast = {:binary_op, [category: :arithmetic, operator: :+], 
       [{:variable, [], "x"}, {:literal, [subtype: :integer], 5}]}
doc = Document.new(ast, :elixir)

# Validate conformance
{:ok, meta} = Validator.validate(doc)
meta.level  # => :core
meta.variables  # => MapSet.new(["x"])

# Extract variables
AST.variables(ast)  # => MapSet.new(["x"])

# Check conformance
AST.conforms?(ast)  # => true
```

### AST Traversal & Manipulation

MetaAST trees need to be walked, searched, and transformed -- for refactoring,
linting, or building new cross-language tools. Metastatic provides a
full set of traversal and manipulation functions that mirror Elixir's `Macro` module,
adapted for the MetaAST 3-tuple format. All are available both on `Metastatic.AST`
(canonical) and as convenience wrappers on the `Metastatic` module itself.

#### Why traversal matters

Unlike Elixir's native AST, MetaAST nodes come from many languages. A single
traversal API means you write a variable renamer or a refactoring tool *once*
and it works on Python, Ruby, Erlang, Haskell, and Elixir code.

#### Walking the tree

```elixir
alias Metastatic.AST

{:ok, ast} = Metastatic.quote("x + y * 2", :python)

# Transform-only walk (no accumulator) -- like Macro.postwalk/2
new_ast = Metastatic.postwalk(ast, fn
  {:variable, meta, name} -> {:variable, meta, String.upcase(name)}
  node -> node
end)

# Walk with accumulator -- like Macro.prewalk/3
{_ast, var_names} = Metastatic.prewalk(ast, [], fn
  {:variable, _, name} = node, acc -> {node, [name | acc]}
  node, acc -> {node, acc}
end)
# var_names => ["y", "x"]

# Full pre+post traverse -- like Macro.traverse/4
{_ast, count} = Metastatic.traverse(ast, 0,
  fn node, acc -> {node, acc + 1} end,   # pre
  fn node, acc -> {node, acc} end         # post
)
```

#### Lazy enumeration

```elixir
# Stream all nodes depth-first -- like Macro.prewalker/1
ast |> Metastatic.prewalker() |> Enum.filter(&AST.operator?/1)

# Post-order stream -- like Macro.postwalker/1
ast |> Metastatic.postwalker() |> Enum.count()
```

#### Finding nodes

```elixir
# Path from a matching node up to the root -- like Macro.path/2
path = Metastatic.path(ast, fn
  {:literal, _, 42} -> true
  _ -> false
end)
# => [{:literal, ...42}, {:binary_op, ...}, ...root]
```

#### Pipe utilities

```elixir
# Decompose pipe chains -- like Macro.unpipe/1
steps = Metastatic.unpipe(pipe_ast)
# => [{initial_expr, 0}, {call1, 0}, {call2, 0}]

# Inject an expression into a function call -- like Macro.pipe/3
Metastatic.pipe_into(expr, call_node, 0)
```

#### Predicates and inspection

```elixir
# Is the whole subtree purely literal? -- like Macro.quoted_literal?/1
Metastatic.literal?({:list, [], [{:literal, [subtype: :integer], 1}]})  # => true

# Is it an operator node?
Metastatic.operator?(ast)  # => true for :binary_op / :unary_op

# Human-readable representation -- like Macro.to_string/1
Metastatic.to_string(ast)  # => "x + y * 2"

# Decompose a function call -- like Macro.decompose_call/1
Metastatic.decompose_call(call_node)  # => {"add", [arg1, arg2]}

# Validate structure with diagnostics -- like Macro.validate/1
Metastatic.validate(ast)  # => :ok | {:error, {:invalid_node, ...}}

# Generate a fresh variable for transformations -- like Macro.unique_var/2
Metastatic.unique_var("tmp")  # => {:variable, [], "tmp_42"}
```

### Supplemental Modules

Supplemental modules extend MetaAST with library-specific integrations, enabling cross-language transformations:

```elixir
alias Metastatic.Supplemental.Transformer

# Transform actor patterns to Python Pykka library calls
ast = {:actor_call, {:variable, "worker"}, "process", [data]}
{:ok, python_ast} = Transformer.transform(ast, :python)
# Result: {:function_call, "worker.ask", [{:literal, :string, "process"}, data]}

# Check what supplementals are available for a language
Transformer.supported_constructs(:python)
# => [:actor_call, :actor_cast, :spawn_actor, :async_await, :async_context, :gather]

# Validate what supplementals a document needs
alias Metastatic.Supplemental.Validator
{:ok, analysis} = Validator.validate(doc)
analysis.required_supplementals  # => [:pykka, :asyncio]
```

**Available supplementals:**
- **Python.Pykka** - Actor model support (`:actor_call`, `:actor_cast`, `:spawn_actor`)
- **Python.Asyncio** - Async/await patterns (`:async_await`, `:async_context`, `:gather`)

See **[Supplemental Modules](SUPPLEMENTAL_MODULES.md)** for comprehensive guide on using and creating supplementals.

## Documentation

- **[Theoretical Foundations](THEORETICAL_FOUNDATIONS.md)** - Formal meta-modeling theory and proofs
- **[Adapter Authoring Guide](ADAPTER_GUIDE.md)** - Step-by-step guide to adding a new language adapter
- **[Supplemental Modules](SUPPLEMENTAL_MODULES.md)** - Guide to using and creating supplemental modules
- **API Documentation** - Generate with `mix docs`

## Architecture

### Three-Layer MetaAST

**Layer 1: Core (M2.1)** - Universal concepts (ALL languages)  
Common constructs: literals, variables, operators, conditionals, function calls, assignments

**Layer 2: Extended (M2.2)** - Common patterns (MOST languages)  
Control flow: loops, lambdas, collection operations, pattern matching, exception handling

**Layer 2s: Structural/Organizational (M2.2s)** - Top-level constructs (MOST languages)  
Organizational: containers (modules/classes/namespaces), function definitions, properties, attribute access, augmented assignments

**Layer 3: Native (M2.3)** - Language-specific escape hatches  
Language-specific: lifetimes, async models, advanced type systems, metaprogramming

## Examples

### Shopping Cart Example

A comprehensive real-world example demonstrating metastatic's capabilities using an e-commerce shopping cart:

```bash
# From project root
mix compile

# Run interactive demo
elixir examples/shopping_cart/demo.exs

# Visualize MetaAST tree structures
elixir examples/shopping_cart/visualize_ast.exs
```

**What you'll learn:**
- How MetaAST represents real business logic (pricing, discounts, validation)
- Cross-language semantic equivalence (same logic in Python, JavaScript, Elixir, etc.)
- Three-layer architecture in practice (Core/Extended/Native)

**Files:**
- `examples/shopping_cart/README.md` - Comprehensive 500-line guide
- `examples/shopping_cart/lib/` - Product and Cart modules with rich business logic
- `examples/shopping_cart/demo.exs` - Interactive MetaAST operations demo
- `examples/shopping_cart/visualize_ast.exs` - Tree visualization with annotations

See [examples/README.md](examples/README.md) for more details.

## Use Cases

### Foundation for Cross-Language Tools
Metastatic provides the MetaAST foundation that other tools build upon:

```elixir
# Mutation testing (in muex library, NYI)
Muex.mutate_file("src/calculator.py", :python)
Muex.mutate_file("src/calculator.js", :javascript)
# Both use Metastatic's MetaAST under the hood!
```

### Cross-Language Code Transformation
Transform code between languages (for supported constructs):

```elixir
# Parse Python
{:ok, doc} = Metastatic.Builder.from_source(python_source, :python)

# Transform to Elixir (with supplemental modules for unsupported constructs)
{:ok, elixir_source} = Metastatic.Builder.to_source(doc, :elixir)
```

### Semantic Equivalence Validation
Verify that code across languages has identical semantics:

```elixir
{:ok, py_doc}  = Metastatic.Builder.from_source("x + 5", :python)
{:ok, ex_doc}  = Metastatic.Builder.from_source("x + 5", :elixir)
{:ok, cpp_doc} = Metastatic.Builder.from_source("x + 5", :cpp)

Metastatic.Document.equivalent?(py_doc, ex_doc)   # => true
Metastatic.Document.equivalent?(py_doc, cpp_doc)  # => true
```

> **Note on equality.** The raw `ast` structs are *not* `==` across languages:
> adapters attach source-location metadata (`line`, `col`, …) that differs per
> parser. Use `Metastatic.Document.equivalent?/2` (or `Metastatic.AST.canonicalize/1`)
> to compare semantics rather than raw terms. This also applies within a single
> language when formatting differs.

### AST Infrastructure
Build language-agnostic tools on top of MetaAST:

```elixir
# Extract all variables from any supported language
{:ok, doc} = Metastatic.Builder.from_source(source, language)
variables = Metastatic.AST.variables(doc.ast)
```

For static analysis, see [MetaCredo](https://github.com/Oeditus/metacredo) which provides 72 checks built on MetaAST.

## Contributing

This project is currently in the research/foundation phase. Contributions welcome!

## Research Background

Metastatic is inspired by research from:
- **muex** - Multi-language mutation testing analysis
- **propwise** - Property-based testing candidate identification

## Credits

Created as part of the Oeditus code quality tooling ecosystem.

Research synthesis from muex and propwise multi-language projects.

## Installation

```elixir
def deps do
  [
    {:metastatic, "~> 0.32"}
  ]
end
```

[Documentation](https://hexdocs.pm/metastatic).

