defmodule Metastatic.Adapters.DartTest do
  use ExUnit.Case, async: true

  alias Metastatic.Adapters.Dart
  alias Metastatic.Adapters.Dart.{Flutter, FromMeta, Subprocess, ToMeta}
  alias Metastatic.{AST, Builder, Languages, Languages.Builtin, Validator}

  @moduletag timeout: 180_000
  unless Subprocess.available?(), do: @moduletag(skip: "Dart SDK or prebuilt bridge required")

  doctest Dart
  doctest Subprocess
  doctest Metastatic.Adapters.Dart.Flutter

  describe "registration and detection" do
    test "registers without hand-maintained registry entries" do
      assert {:ok, Dart} = Languages.get_adapter(:dart)
      assert {:ok, :dart} = Languages.detect_language("main.dart")
      assert {:ok, :dart} = Languages.parse_language("dart")
      assert [".dart"] = Dart.file_extensions()
    end

    test "is flagged experimental because its toolchain is not part of OTP" do
      assert :dart in Builtin.experimental_languages()
    end
  end

  describe "parse/1" do
    test "parses valid Dart source" do
      assert {:ok, ast} = Dart.parse("var x = 42;")
      assert is_map(ast)
      assert ast["kind"] == "CompilationUnit"
    end

    test "parses a bare expression" do
      assert {:ok, ast} = Dart.parse("1 + 2")
      assert ast["kind"] == "BinaryExpression"
    end

    test "returns an error for invalid syntax" do
      assert {:error, reason} = Dart.parse("int f( {")
      assert is_binary(reason)
    end

    test "rejects non-binary input" do
      assert {:error, reason} = Dart.parse(nil)
      assert reason =~ "must be a binary"
    end
  end

  describe "ToMeta - literals" do
    test "transforms integer literals" do
      assert {:ok, {:literal, meta, 42}, _} =
               ToMeta.transform(%{"kind" => "IntegerLiteral", "value" => 42})

      assert Keyword.get(meta, :subtype) == :integer
    end

    test "transforms double literals" do
      assert {:ok, {:literal, meta, 3.14}, _} =
               ToMeta.transform(%{"kind" => "DoubleLiteral", "value" => 3.14})

      assert Keyword.get(meta, :subtype) == :float
    end

    test "transforms string literals" do
      assert {:ok, {:literal, meta, "hello"}, _} =
               ToMeta.transform(%{"kind" => "SimpleStringLiteral", "value" => "hello"})

      assert Keyword.get(meta, :subtype) == :string
    end

    test "transforms boolean literals" do
      assert {:ok, {:literal, meta, true}, _} =
               ToMeta.transform(%{"kind" => "BooleanLiteral", "value" => true})

      assert Keyword.get(meta, :subtype) == :boolean
    end

    test "transforms null literals" do
      assert {:ok, {:literal, meta, nil}, _} =
               ToMeta.transform(%{"kind" => "NullLiteral"})

      assert Keyword.get(meta, :subtype) == :null
    end
  end

  describe "ToMeta - variables and identifiers" do
    test "transforms simple identifiers" do
      assert {:ok, {:variable, meta, "x"}, _} =
               ToMeta.transform(%{"kind" => "SimpleIdentifier", "name" => "x"})

      assert Keyword.get(meta, :scope) == :local
    end
  end

  describe "ToMeta - binary and unary operators" do
    test "transforms addition" do
      ast = %{
        "kind" => "BinaryExpression",
        "name" => "+",
        "children" => [
          %{"kind" => "IntegerLiteral", "value" => 5},
          %{"kind" => "IntegerLiteral", "value" => 3}
        ]
      }

      assert {:ok, {:binary_op, meta, [left, right]}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :arithmetic
      assert Keyword.get(meta, :operator) == :+
      assert {:literal, _, 5} = left
      assert {:literal, _, 3} = right
    end

    test "transforms comparison operators" do
      ast = %{
        "kind" => "BinaryExpression",
        "name" => ">",
        "children" => [
          %{"kind" => "SimpleIdentifier", "name" => "x"},
          %{"kind" => "IntegerLiteral", "value" => 10}
        ]
      }

      assert {:ok, {:binary_op, meta, _}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :comparison
      assert Keyword.get(meta, :operator) == :>
    end

    test "transforms boolean operators" do
      ast = %{
        "kind" => "BinaryExpression",
        "name" => "&&",
        "children" => [
          %{"kind" => "BooleanLiteral", "value" => true},
          %{"kind" => "BooleanLiteral", "value" => false}
        ]
      }

      assert {:ok, {:binary_op, meta, _}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :boolean
      assert Keyword.get(meta, :operator) == :and
    end

    test "transforms unary negation" do
      ast = %{
        "kind" => "PrefixExpression",
        "name" => "-",
        "children" => [%{"kind" => "IntegerLiteral", "value" => 42}]
      }

      assert {:ok, {:unary_op, meta, [operand]}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :arithmetic
      assert Keyword.get(meta, :operator) == :-
      assert {:literal, _, 42} = operand
    end

    test "transforms logical not" do
      ast = %{
        "kind" => "PrefixExpression",
        "name" => "!",
        "children" => [%{"kind" => "BooleanLiteral", "value" => true}]
      }

      assert {:ok, {:unary_op, meta, _}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :boolean
      assert Keyword.get(meta, :operator) == :not
    end
  end

  describe "ToMeta - calls" do
    test "transforms a local method invocation" do
      ast = %{
        "kind" => "MethodInvocation",
        "name" => "print",
        "extra" => %{"has_target" => false},
        "children" => [%{"kind" => "IntegerLiteral", "value" => 1}]
      }

      assert {:ok, {:function_call, meta, args}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :name) == "print"
      assert length(args) == 1
    end

    test "transforms a method invocation with a target" do
      ast = %{
        "kind" => "MethodInvocation",
        "name" => "forEach",
        "extra" => %{"has_target" => true},
        "children" => [
          %{"kind" => "SimpleIdentifier", "name" => "list"},
          %{"kind" => "SimpleIdentifier", "name" => "n"}
        ]
      }

      assert {:ok, {:function_call, meta, args}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :name) == "forEach"
      assert Keyword.get(meta, :dart_has_target) == true
      assert {:variable, _, "list"} = Keyword.get(meta, :receiver)
      assert length(args) == 1
    end
  end

  describe "ToMeta - conditionals and blocks" do
    test "transforms if without else" do
      ast = %{
        "kind" => "IfStatement",
        "children" => [
          %{"kind" => "BooleanLiteral", "value" => true},
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:conditional, _, [condition, then_block, nil]}, _} = ToMeta.transform(ast)
      assert {:literal, _, true} = condition
      assert {:block, _, []} = then_block
    end

    test "transforms if with else" do
      ast = %{
        "kind" => "IfStatement",
        "children" => [
          %{"kind" => "SimpleIdentifier", "name" => "x"},
          %{"kind" => "Block", "children" => []},
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:conditional, _, [_, _, else_block]}, _} = ToMeta.transform(ast)
      assert {:block, _, []} = else_block
    end

    test "transforms blocks" do
      ast = %{
        "kind" => "Block",
        "children" => [
          %{"kind" => "IntegerLiteral", "value" => 1},
          %{"kind" => "IntegerLiteral", "value" => 2}
        ]
      }

      assert {:ok, {:block, _, statements}, _} = ToMeta.transform(ast)
      assert length(statements) == 2
    end
  end

  describe "ToMeta - loops (M2.2 Extended Layer)" do
    test "transforms a for loop" do
      ast = %{
        "kind" => "ForStatement",
        "children" => [
          %{"kind" => "Block", "children" => []},
          %{
            "kind" => "BinaryExpression",
            "name" => "<",
            "children" => [
              %{"kind" => "SimpleIdentifier", "name" => "i"},
              %{"kind" => "IntegerLiteral", "value" => 10}
            ]
          },
          %{
            "kind" => "PostfixExpression",
            "name" => "++",
            "children" => [
              %{"kind" => "SimpleIdentifier", "name" => "i"}
            ]
          },
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:loop, meta, [_, _, _, body]}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :loop_type) == :for
      assert {:block, _, []} = body
    end

    test "transforms a for-each loop" do
      ast = %{
        "kind" => "ForEachStatement",
        "children" => [
          %{"kind" => "SimpleIdentifier", "name" => "n"},
          %{"kind" => "SimpleIdentifier", "name" => "numbers"},
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:loop, meta, [variable, iterable, body]}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :loop_type) == :for_each
      assert {:variable, _, "n"} = variable
      assert {:variable, _, "numbers"} = iterable
      assert {:block, _, []} = body
    end

    test "transforms a while loop" do
      ast = %{
        "kind" => "WhileStatement",
        "children" => [
          %{"kind" => "BooleanLiteral", "value" => true},
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:loop, meta, [_, _]}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :loop_type) == :while
    end
  end

  describe "ToMeta - lambdas (M2.2 Extended Layer)" do
    test "transforms a function expression" do
      ast = %{
        "kind" => "FunctionExpression",
        "children" => [
          %{
            "kind" => "FormalParameter",
            "name" => "n",
            "value_type" => "required_positional"
          },
          %{
            "kind" => "ExpressionFunctionBody",
            "children" => [
              %{"kind" => "SimpleIdentifier", "name" => "n"}
            ]
          }
        ]
      }

      assert {:ok, {:lambda, meta, body}, _} = ToMeta.transform(ast)
      assert [{:param, _, "n"}] = Keyword.get(meta, :params)
      assert is_list(body)
    end
  end

  describe "ToMeta - structural layer" do
    test "transforms a class declaration" do
      ast = %{
        "kind" => "ClassDeclaration",
        "name" => "Point",
        "children" => []
      }

      assert {:ok, {:container, meta, []}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :container_type) == :class
      assert Keyword.get(meta, :name) == "Point"
    end

    test "transforms a function declaration" do
      ast = %{
        "kind" => "FunctionDeclaration",
        "name" => "add",
        "children" => [
          %{"kind" => "FormalParameter", "name" => "a", "value_type" => "required_positional"},
          %{"kind" => "FormalParameter", "name" => "b", "value_type" => "required_positional"},
          %{"kind" => "Block", "children" => []}
        ]
      }

      assert {:ok, {:function_def, meta, body}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :name) == "add"
      assert Keyword.get(meta, :arity) == 2
      assert [{:param, _, "a"}, {:param, _, "b"}] = Keyword.get(meta, :params)
      assert is_list(body)
    end
  end

  describe "ToMeta - exception handling (M2.2 Extended Layer)" do
    test "transforms a try/catch" do
      ast = %{
        "kind" => "TryStatement",
        "children" => [
          %{"kind" => "Block", "children" => []},
          %{
            "kind" => "CatchClause",
            "name" => "e",
            "children" => [%{"kind" => "Block", "children" => []}]
          }
        ]
      }

      assert {:ok, {:exception_handling, _, [body, catches, nil]}, _} = ToMeta.transform(ast)
      assert {:block, _, []} = body
      assert [{:match_arm, meta, _}] = catches
      assert Keyword.get(meta, :clause_type) == :catch
    end
  end

  describe "ToMeta - pattern matching (switch)" do
    test "transforms a switch statement" do
      ast = %{
        "kind" => "SwitchStatement",
        "children" => [
          %{"kind" => "SimpleIdentifier", "name" => "x"},
          %{
            "kind" => "SwitchCase",
            "children" => [
              %{"kind" => "IntegerLiteral", "value" => 1},
              %{"kind" => "Block", "children" => []}
            ]
          }
        ]
      }

      assert {:ok, {:pattern_match, _, [subject | arms]}, _} = ToMeta.transform(ast)
      assert {:variable, _, "x"} = subject
      assert [{:match_arm, _, _}] = arms
    end

    test "transforms a default switch case" do
      ast = %{
        "kind" => "SwitchCase",
        "value" => true,
        "children" => [%{"kind" => "Block", "children" => []}]
      }

      assert {:ok, {:match_arm, meta, _body}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :pattern) == :_
    end
  end

  describe "integration - parse and transform" do
    test "parses and transforms arithmetic" do
      {:ok, ast} = Dart.parse("5 + 3")
      assert {:ok, {:binary_op, meta, _}, _} = ToMeta.transform(ast)
      assert Keyword.get(meta, :category) == :arithmetic
      assert Keyword.get(meta, :operator) == :+
    end

    test "parses and transforms a function" do
      {:ok, ast} = Dart.parse("int add(int a, int b) { return a + b; }")

      # A complete compilation unit abstracts to a module container whose
      # child is the function — the same shape the Go adapter produces.
      assert {:ok, {:container, _module, [{:function_def, meta, _body}]}, _} =
               ToMeta.transform(ast)

      assert Keyword.get(meta, :name) == "add"
      assert Keyword.get(meta, :arity) == 2
    end
  end

  describe "FromMeta - reification" do
    test "reifies a variable" do
      assert {:ok, node} = FromMeta.transform({:variable, [], "x"})
      assert node["kind"] == "SimpleIdentifier"
      assert node["name"] == "x"
    end

    test "reifies a literal" do
      assert {:ok, node} = FromMeta.transform({:literal, [subtype: :integer], 42})
      assert node["kind"] == "IntegerLiteral"
      assert node["value"] == 42
    end

    test "reifies a binary operation" do
      ast =
        {:binary_op, [category: :arithmetic, operator: :+],
         [{:literal, [subtype: :integer], 1}, {:literal, [subtype: :integer], 2}]}

      assert {:ok, node} = FromMeta.transform(ast)
      assert node["kind"] == "BinaryExpression"
      assert node["name"] == "+"
    end

    test "reifies a function definition" do
      ast =
        {:function_def,
         [
           name: "add",
           params: [{:param, [kind: :positional], "a"}, {:param, [kind: :positional], "b"}],
           visibility: :public,
           arity: 2
         ], [{:early_return, [], [{:variable, [], "a"}]}]}

      assert {:ok, node} = FromMeta.transform(ast)
      assert node["kind"] == "FunctionDeclaration"
      assert node["name"] == "add"
    end

    test "rejects a non-conforming MetaAST" do
      assert {:error, reason} = FromMeta.transform(:not_a_node)
      assert reason =~ "non-conforming"
    end
  end

  describe "round-trip" do
    @expressions [
      "1 + 2",
      "a * b",
      "x > 0",
      "x && y",
      "!flag",
      "-x",
      "f(1, 2)",
      "obj.method()",
      "obj.method(1, 2)",
      "a.b.c",
      "[1, 2, 3]",
      "'hello'",
      "42",
      "3.14",
      "true",
      "false",
      "null",
      "list[0]",
      "list?[0]",
      "list..[0] = 1..[1] = 2"
    ]

    for {source, index} <- Enum.with_index(@expressions) do
      test "expression round-trip #{index}: #{source}" do
        source = unquote(source)
        assert {:ok, native} = Dart.parse(source)
        assert {:ok, meta, metadata} = Dart.to_meta(native)
        assert AST.conforms?(meta), inspect(meta)
        assert {:ok, reified} = Dart.from_meta(meta, metadata)
        assert {:ok, output} = Dart.unparse(reified)
        assert {:ok, reparsed} = Dart.parse(output)
        assert {:ok, meta2, _} = Dart.to_meta(reparsed)
        assert AST.canonicalize(meta2) == AST.canonicalize(meta)
      end
    end
  end

  describe "fixtures" do
    @fixtures Path.wildcard(Path.expand("../../fixtures/dart/*.dart", __DIR__))
    for fixture <- @fixtures do
      @external_resource fixture
      test "complete source round-trip: #{Path.basename(fixture)}" do
        source = File.read!(unquote(fixture))
        assert {:ok, document} = Builder.from_source(source, :dart)
        assert AST.conforms?(document.ast)
        assert {:ok, _} = Validator.validate(document)
        assert {:ok, output} = Builder.to_source(document)
        assert {:ok, document2} = Builder.from_source(output, :dart)
        assert AST.canonicalize(document2.ast) == AST.canonicalize(document.ast)
      end
    end
  end

  describe "Flutter classification" do
    test "classifies a StatelessWidget" do
      ast =
        {:container, [container_type: :class, name: "MyApp", parent: "StatelessWidget"], []}

      assert {:ok, :stateless_widget} = Flutter.widget_kind(ast)
    end

    test "classifies a StatefulWidget" do
      ast =
        {:container, [container_type: :class, name: "CounterPage", parent: "StatefulWidget"], []}

      assert {:ok, :stateful_widget} = Flutter.widget_kind(ast)
    end

    test "does not classify a plain class as a widget" do
      ast = {:container, [container_type: :class, name: "Point", parent: nil], []}
      assert :not_a_widget = Flutter.widget_kind(ast)
    end

    test "classifies a parsed Flutter fixture" do
      source = File.read!("test/fixtures/dart/flutter_widget.dart")
      {:ok, native} = Dart.parse(source)
      {:ok, meta, _} = Dart.to_meta(native)

      widgets = Flutter.widgets(meta)
      names = Enum.map(widgets, fn {:container, m, _} -> Keyword.get(m, :name) end)

      assert "MyApp" in names
      assert "CounterPage" in names
    end
  end

  describe "malformed input" do
    test "parse rejects malformed source" do
      for source <- ["", "class", "int f(", "1 +", "@@@"] do
        assert {:error, reason} = Dart.parse(source)
        assert is_binary(reason)
      end
    end

    test "unparse rejects malformed native nodes" do
      for native <- [nil, [], %{}, %{"kind" => "Unknown"}] do
        assert {:error, reason} = Dart.unparse(native)
        assert is_binary(reason)
      end
    end
  end
end
