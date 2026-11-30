defmodule Metastatic.Adapters.CppExpressionTest do
  @moduledoc """
  Tests for C++ expression snippet parsing via `Builder.from_source/2`.

  These exercise the expression-wrapping path in the C++ bridge, which
  auto-declares undeclared identifiers so that standalone expressions
  like `a + 2` parse without requiring a full translation unit.
  """
  use ExUnit.Case, async: true

  @moduletag :cpp

  alias Metastatic.Builder
  alias Metastatic.Adapters.Cpp

  setup_all do
    unless Cpp.available?() do
      flunk("C++ bridge not available — run `cd priv/parsers/cpp && make`")
    end

    :ok
  end

  describe "Builder.from_source/2 with :cpp expressions" do
    test "integer literal" do
      assert {:ok, doc} = Builder.from_source("42", :cpp)
      assert {:literal, meta, 42} = doc.ast
      assert Keyword.get(meta, :subtype) == :integer
    end

    test "float literal" do
      assert {:ok, doc} = Builder.from_source("3.14", :cpp)
      assert {:literal, meta, val} = doc.ast
      assert Keyword.get(meta, :subtype) == :float
      assert_in_delta val, 3.14, 0.001
    end

    test "string literal" do
      assert {:ok, doc} = Builder.from_source(~s("hello"), :cpp)
      assert {:literal, meta, "hello"} = doc.ast
      assert Keyword.get(meta, :subtype) == :string
    end

    test "boolean literal" do
      assert {:ok, doc} = Builder.from_source("true", :cpp)
      assert {:literal, meta, true} = doc.ast
      assert Keyword.get(meta, :subtype) == :boolean
    end

    test "binary arithmetic with undeclared identifiers" do
      assert {:ok, doc} = Builder.from_source("a + 2", :cpp)
      assert {:binary_op, meta, [left, right]} = doc.ast
      assert Keyword.get(meta, :operator) == :+
      assert {:variable, _, "a"} = left
      assert {:literal, _, 2} = right
    end

    test "multi-identifier expression" do
      assert {:ok, doc} = Builder.from_source("x * y + z", :cpp)
      assert {:binary_op, meta, _children} = doc.ast
      assert Keyword.get(meta, :operator) == :+
    end

    test "comparison expression" do
      assert {:ok, doc} = Builder.from_source("a > b", :cpp)
      assert {:binary_op, meta, [_left, _right]} = doc.ast
      assert Keyword.get(meta, :operator) == :>
    end

    test "logical expression" do
      assert {:ok, doc} = Builder.from_source("a && b", :cpp)
      assert {:binary_op, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :and
    end

    test "unary expression" do
      assert {:ok, doc} = Builder.from_source("!flag", :cpp)
      assert {:unary_op, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :not
    end

    test "nested parenthesized expression" do
      assert {:ok, doc} = Builder.from_source("(a + b) * c", :cpp)
      assert {:binary_op, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :*
    end

    test "ternary / conditional expression" do
      assert {:ok, doc} = Builder.from_source("a ? b : c", :cpp)
      assert {type, _, _} = doc.ast
      assert type in [:conditional, :language_specific, :ternary]
    end

    test "function call expression" do
      assert {:ok, doc} = Builder.from_source("foo(1, 2)", :cpp)
      assert {:function_call, _, _} = doc.ast
    end

    test "assignment expression" do
      assert {:ok, doc} = Builder.from_source("x = 10", :cpp)
      assert {:assignment, _, _} = doc.ast
    end

    test "compound assignment expression" do
      assert {:ok, doc} = Builder.from_source("x += 5", :cpp)
      assert {:augmented_assignment, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :+
    end

    test "bitwise expression" do
      assert {:ok, doc} = Builder.from_source("a & b", :cpp)
      assert {:binary_op, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :band
    end

    test "shift expression" do
      assert {:ok, doc} = Builder.from_source("x << 2", :cpp)
      assert {:binary_op, meta, _} = doc.ast
      assert Keyword.get(meta, :operator) == :bsl
    end

    test "sizeof expression" do
      assert {:ok, doc} = Builder.from_source("sizeof(int)", :cpp)
      assert {_, _, _} = doc.ast
    end

    test "preserves original source" do
      source = "a + 2"
      assert {:ok, doc} = Builder.from_source(source, :cpp)
      assert doc.original_source == source
    end

    test "sets language to :cpp" do
      assert {:ok, doc} = Builder.from_source("42", :cpp)
      assert doc.language == :cpp
    end
  end
end
