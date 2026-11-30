defmodule Metastatic.Adapters.CppConformanceTest do
  @moduledoc """
  Uniform conformance suite for the C++ adapter (see
  `Metastatic.Test.AdapterConformance`).

  The suite parses, abstracts, reifies and unparses real source, so it needs the
  C++ bridge to be available. When no toolchain is available the whole module
  is excluded rather than failed — the same "honest matrix" discipline
  `cross_language_conformance_test.exs` uses.
  """
  use ExUnit.Case, async: true

  @moduletag :cpp

  alias Metastatic.Adapters.Cpp

  if Cpp.available?() do
    use Metastatic.Test.AdapterConformance,
      adapter: Cpp,
      language: :cpp,
      sample: "1 + 2",
      sample_ast:
        {:binary_op, [category: :arithmetic, operator: :+],
         [{:literal, [subtype: :integer], 1}, {:literal, [subtype: :integer], 2}]}
  else
    @tag :skip
    test "C++ bridge unavailable — conformance suite skipped" do
      flunk("""
      The C++ bridge is not available, so the conformance suite cannot run.

      Build it with:

          cd priv/parsers/cpp && make

      or install `metastatic-cpp-parser` on PATH.
      Requires LLVM/Clang development headers.
      """)
    end
  end
end
