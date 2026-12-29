defmodule Metastatic.Adapters.DartConformanceTest do
  use ExUnit.Case, async: true

  alias Metastatic.Adapters.Dart.Subprocess

  if Subprocess.available?() do
    use Metastatic.Test.AdapterConformance,
      adapter: Metastatic.Adapters.Dart,
      language: :dart,
      sample: "1 + 2",
      sample_ast:
        {:binary_op, [category: :arithmetic, operator: :+],
         [{:literal, [subtype: :integer], 1}, {:literal, [subtype: :integer], 2}]}
  else
    @moduletag skip: "Dart SDK or prebuilt bridge required"
    test "Dart bridge is optional", do: :ok
  end
end
