defmodule Metastatic.Adapters.Dart do
  @moduledoc """
  Dart language adapter backed by the Dart `analyzer` package.

  Dart source is parsed into a flat, tagged JSON tree (M1) by a subprocess
  bridge that uses `package:analyzer`'s `parseString/1`, and translated to the
  uniform MetaAST representation (M2). Reified trees are printed back to Dart
  source and normalised with `package:dart_style`.

  ## M1 shape

  The bridge emits a flat, tagged JSON node:

      %{
        "kind"      => "BinaryExpression",
        "span"      => %{"line" => 1, "col" => 1, "end_line" => 1, "end_col" => 10},
        "name"      => "+",                 # operator / identifier / declaration name
        "value"     => 42,                  # literal payload (JSON scalar)
        "value_type"=> "int",               # literal subtype
        "children"  => [ ...child nodes... ],
        "type_node" => %{ ... }             # optional declared type
      }

  Every node carries a `kind` discriminant so the Elixir side never has to
  know Dart's type names, and every node carries a `span` so MetaAST nodes can
  be given source positions.

  ## Mapping strategy

  Constructs are mapped to the highest (most portable) MetaAST layer that fits:

    * literals, variables, binary/unary operators, calls, conditionals,
      blocks and returns map to **M2.1 Core**;
    * loops, lambdas, collection operations and exception handling map to
      **M2.2 Extended**;
    * classes, functions, parameters and imports map to **M2.2s Structural**;
    * anything with no cross-language analogue (Dart-specific syntax) keeps
      its native M1 payload under **M2.3 Native** (`:language_specific`).

  ## Flutter

  Flutter is a Dart UI framework, so Flutter source *is* Dart source: widgets
  are ordinary constructor invocations (`Container(...)`, `Scaffold(...)`)
  and `build` methods are ordinary methods. The adapter therefore parses and
  round-trips Flutter code with no special handling, and additionally
  recognises Flutter's `StatefulWidget`/`StatelessWidget` class shapes so
  analysis can tell a widget from a plain class. See
  `Metastatic.Adapters.Dart.Flutter` for the widget classification helpers.

  ## Toolchain

  Requires the Dart SDK (`dart` on `PATH`, or `metastatic-dart-bridge`). The
  bridge's dependencies are resolved from the Dart pub cache; a missing SDK
  degrades to a clear `{:error, reason}` rather than raising or hanging.
  """

  @behaviour Metastatic.Adapter

  alias Metastatic.Adapters.Dart.{FromMeta, Subprocess, ToMeta}

  @doc """
  Parses Dart source into its native AST.

  Accepts complete Dart files (a compilation unit) and bare expressions.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.parse("1 + 2")
      iex> ast["kind"]
      "BinaryExpression"
  """
  @impl true
  @spec parse(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse(source) when is_binary(source), do: Subprocess.parse(source)
  def parse(other), do: {:error, "Dart source must be a binary, got: #{inspect(other)}"}

  @doc """
  Abstracts a native Dart AST into MetaAST with semantic enrichment.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.parse("1 + 2")
      iex> {:ok, {kind, _, _}, _} = Metastatic.Adapters.Dart.to_meta(ast)
      iex> kind
      :binary_op
  """
  @impl true
  @spec to_meta(map(), keyword()) ::
          {:ok, Metastatic.AST.meta_ast(), map()} | {:error, String.t()}
  def to_meta(ast, opts \\ []) do
    ast
    |> ToMeta.transform()
    |> Metastatic.Adapter.enrich(:dart, Keyword.take(opts, [:enrich]))
  end

  @doc """
  Reifies MetaAST into a native Dart AST.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.from_meta({:literal, [subtype: :integer], 42}, %{})
      iex> ast["kind"]
      "IntegerLiteral"
  """
  @impl true
  @spec from_meta(Metastatic.AST.meta_ast(), map()) :: {:ok, map()} | {:error, String.t()}
  def from_meta(ast, metadata \\ %{}), do: FromMeta.transform(ast, metadata)

  @doc """
  Prints a native Dart AST back to Dart source.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.parse("1+2")
      iex> Metastatic.Adapters.Dart.unparse(ast)
      {:ok, "1 + 2"}
  """
  @impl true
  @spec unparse(map()) :: {:ok, String.t()} | {:error, String.t()}
  def unparse(ast) when is_map(ast), do: Subprocess.unparse(ast)
  def unparse(other), do: {:error, "Invalid Dart AST: #{inspect(other)}"}

  @doc """
  Returns the Dart source file extensions.

  ## Examples

      iex> Metastatic.Adapters.Dart.file_extensions()
      [".dart"]
  """
  @impl true
  @spec file_extensions() :: [String.t()]
  def file_extensions, do: [".dart"]

  @doc """
  Returns `true` when Dart parsing is available in this environment.
  """
  @impl true
  @spec available?() :: boolean()
  def available?, do: Subprocess.available?()
end
