defmodule Metastatic.Adapters.Cpp do
  ## Copyright (c) 2026, Serge Aleynikov

  @moduledoc """
  C++ language adapter for MetaAST transformations.

  Bridges between C++ AST (M1, produced by `libclang` via a compiled C++
  subprocess bridge) and MetaAST (M2), enabling cross-language code analysis,
  transformation and round-trip code generation for C++ source code.

  ## C++ AST Structure (M1)

  C++ has no parser on the BEAM, so this adapter shells out to
  `metastatic-cpp-parser`, a compiled C++ CLI built from `priv/parsers/cpp/`.
  It parses with [libclang](https://clang.llvm.org/doxygen/group__CINDEX.html)
  and reconstructs source from JSON AST via a built-in unparser.

  The bridge serialises a JSON AST where every node is an object with a
  `"kind"` discriminator, a `"span"` for source positions, and kind-specific
  fields:

      %{"kind" => "BinaryExpr", "op" => "+",
        "span" => %{"line" => 3, "col" => 8, "end_line" => 3, "end_col" => 13},
        "children" => [left, right]}

  ### Examples

      # Integer literal
      %{"kind" => "IntLiteral", "value" => 42}

      # Variable reference
      %{"kind" => "DeclRefExpr", "name" => "x"}

      # Addition
      %{"kind" => "BinaryExpr", "op" => "+",
        "children" => [%{"kind" => "DeclRefExpr", "name" => "x"},
                       %{"kind" => "IntLiteral", "value" => 5}]}

      # Function definition
      %{"kind" => "FunctionDef", "name" => "add", "return_type" => "int",
        "children" => [params..., body...]}

  ## M1 <-> M2 Transformations

  See `Metastatic.Adapters.Cpp.ToMeta` for the full mapping. In summary:

  - Literals → `{:literal, [subtype: ...], value}`
  - `DeclRefExpr` → `{:variable, ...}`
  - Operators → `{:binary_op, ...}`, `{:unary_op, ...}`
  - Calls and method calls → `{:function_call, ...}`
  - `FunctionDef` → `{:function_def, ...}`; `ClassDef`/`StructDef`/`EnumDecl`/
    `NamespaceDef`/`UnionDef` → `{:container, ...}`
  - `IncludeDirective` → `{:import, ...}`; `UsingDecl` → `{:import, ...}`
  - Templates, `static_assert`, `asm`, concepts → `{:language_specific, ...}`

  ## Communication Strategy

  1. **Parse**: write the source to a temp file, run the bridge, receive JSON
  2. **Unparse**: send the M1 JSON, receive source produced by the bridge

  The bridge needs LLVM/Clang development headers at build time. When they
  are missing, every callback returns a clear `{:error, reason}` instead of
  raising. The build auto-detects the highest C++ standard (C++26 down to
  C++17) and locates LLVM headers via `llvm-config` or `pkg-config`.

  ### Header file support

  When parsing a standalone header file (`.h`, `.hpp`, `.hxx`, `.hh`), the
  bridge automatically resolves implicit dependencies by scanning `.cpp`
  files in the same directory for one that includes the target header
  (directly or transitively). It builds a synthetic compilation unit with
  the correct include order, so symbols from sibling headers are visible to
  `libclang`. Clang's resource directory is auto-discovered to shadow GCC
  intrinsic headers that `libclang` cannot handle.

  ### Parallel processing

  The bridge processes multiple files in parallel (up to `nproc` threads).
  Include paths are set via `-I` flags or the `METASTATIC_CPP_INCLUDE_PATHS`
  environment variable. Additional source extensions for context discovery
  are added with `-x` / `--extensions`.

  ## Round-Trip Fidelity

  The unparser normalises formatting to 4-space indentation, so
  byte-identical round-trips are not attempted. The target is *semantic*
  equivalence: the re-parsed AST must equal the original, which the
  conformance suite verifies by comparing canonicalised MetaAST.

  ## Usage

      # Parse C++ source
      {:ok, ast} = Metastatic.Adapters.Cpp.parse("int add(int a, int b) { return a + b; }")

      # Transform to MetaAST
      {:ok, meta_ast, metadata} = Metastatic.Adapters.Cpp.to_meta(ast)

      # Transform back to a C++ AST
      {:ok, ast2} = Metastatic.Adapters.Cpp.from_meta(meta_ast, metadata)

      # Unparse to source
      {:ok, source} = Metastatic.Adapters.Cpp.unparse(ast2)
  """

  @behaviour Metastatic.Adapter

  alias Metastatic.Adapters.Cpp.{FromMeta, Subprocess, ToMeta}

  @impl true
  @spec parse(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse(source) when is_binary(source), do: Subprocess.parse(source)
  def parse(other), do: {:error, "C++ source must be a binary, got: #{inspect(other)}"}

  @impl true
  @spec to_meta(map(), keyword()) ::
          {:ok, Metastatic.AST.meta_ast(), map()} | {:error, String.t()}
  def to_meta(ast, opts \\ []) do
    ast
    |> ToMeta.transform()
    |> Metastatic.Adapter.enrich(:cpp, Keyword.take(opts, [:enrich]))
  end

  @impl true
  @spec from_meta(Metastatic.AST.meta_ast(), map()) :: {:ok, map()} | {:error, String.t()}
  def from_meta(ast, metadata \\ %{}), do: FromMeta.transform(ast, metadata)

  @impl true
  @spec unparse(map()) :: {:ok, String.t()} | {:error, String.t()}
  def unparse(%{"source" => source}) when is_binary(source), do: {:ok, source}
  def unparse(ast) when is_map(ast), do: Subprocess.unparse(ast)
  def unparse(other), do: {:error, "Invalid C++ AST: #{inspect(other)}"}

  @impl true
  @spec file_extensions() :: [String.t()]
  def file_extensions, do: [".cpp", ".cxx", ".cc", ".hpp", ".hxx", ".ipp", ".hh", ".h"]

  @impl true
  @spec available?() :: boolean()
  def available?, do: Subprocess.available?()
end
