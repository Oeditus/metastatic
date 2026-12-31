defmodule Metastatic.Adapters.Dart.ToMeta do
  @moduledoc """
  Abstracts the Dart bridge's tagged JSON nodes into conforming MetaAST.

  Native details are kept in per-node skeletons, never as a replayable whole
  file. Recursive fields remain MetaAST so edits survive reification.

  The mapping follows the layered MetaAST model: core constructs
  (`:literal`, `:variable`, `:binary_op`, `:function_call`, `:conditional`,
  `:block`, `:early_return`) are preferred over extended (`:loop`, `:lambda`,
  `:collection_op`, `:exception_handling`) and structural (`:container`,
  `:function_def`, `:param`, `:import`, `:type_annotation`) nodes, with
  `:language_specific` reserved for constructs that have no portable analogue.
  """

  @operators %{
    "+" => {:arithmetic, :+},
    "-" => {:arithmetic, :-},
    "*" => {:arithmetic, :*},
    "/" => {:arithmetic, :/},
    "~/" => {:arithmetic, :div},
    "%" => {:arithmetic, :rem},
    "==" => {:comparison, :==},
    "!=" => {:comparison, :!=},
    "<" => {:comparison, :<},
    ">" => {:comparison, :>},
    "<=" => {:comparison, :<=},
    ">=" => {:comparison, :>=},
    "&&" => {:boolean, :and},
    "||" => {:boolean, :or},
    "&" => {:bitwise, :band},
    "|" => {:bitwise, :bor},
    "^" => {:bitwise, :bxor},
    "<<" => {:bitwise, :bsl},
    ">>" => {:bitwise, :bsr},
    "??" => {:boolean, :"??"}
  }

  @doc """
  Converts a tagged Dart M1 node to MetaAST.

      iex> {:ok, {:variable, _, "x"}, %{}} =
      ...>   Metastatic.Adapters.Dart.ToMeta.transform(%{"kind" => "SimpleIdentifier", "name" => "x"})
  """
  @spec transform(map()) :: {:ok, Metastatic.AST.meta_ast(), map()} | {:error, String.t()}
  def transform(%{"kind" => _} = node) do
    {:ok, convert(node), %{}}
  rescue
    error in [ArgumentError, FunctionClauseError, MatchError] ->
      {:error, "Invalid Dart AST: #{Exception.message(error)}"}
  catch
    {:dart_transform, reason} -> {:error, reason}
  end

  def transform(_), do: {:error, "Expected a tagged Dart AST node"}

  defp convert(%{"kind" => kind} = node) do
    validate_wire_node(node)

    children =
      node
      |> Map.get("children", [])
      |> Enum.map(&convert/1)

    meta =
      [dart_kind: kind, original_dart: Map.drop(node, ["children", "type_node"])]
      |> optional(:dart_type, node["type_node"])
      |> location(node["span"])

    {type, attributes, value} = abstract(kind, node, children)
    meta = Keyword.merge(meta, attributes)

    meta =
      if type in [:container, :function_def, :import, :language_specific],
        do: Keyword.put_new(meta, :language, :dart),
        else: meta

    meta = if type == :literal, do: Keyword.put(meta, :dart_baseline, value), else: meta
    {type, meta, value}
  end

  defp convert(_), do: fail("Invalid child in Dart AST")

  # ── Structural / top-level ────────────────────────────────────────────

  defp abstract("CompilationUnit", node, children) do
    {:container, [container_type: :module, name: node["name"] || "", module: node["name"] || ""],
     children}
  end

  defp abstract(kind, node, children)
       when kind in [
              "ClassDeclaration",
              "MixinDeclaration",
              "EnumDeclaration",
              "ExtensionDeclaration"
            ] do
    container_type =
      case kind do
        "MixinDeclaration" -> :mixin
        "EnumDeclaration" -> :enum
        "ExtensionDeclaration" -> :extension
        _ -> :class
      end

    {:container,
     [container_type: container_type, name: node["name"] || "", parent: parent_name(node)],
     children}
  end

  defp abstract("FunctionDeclaration", node, children) do
    {params, body} = split_params_body(children)
    name = node["name"] || ""

    {:function_def,
     [
       name: name,
       function: name,
       params: params,
       arity: length(params),
       visibility: visibility(name),
       dart_return_type: dart_type(node)
     ], body}
  end

  defp abstract("MethodDeclaration", node, children) do
    {params, body} = split_params_body(children)
    name = node["name"] || ""

    {:function_def,
     [
       name: name,
       function: name,
       params: params,
       arity: length(params),
       visibility: visibility(name),
       dart_return_type: dart_type(node)
     ], body}
  end

  defp abstract("ConstructorDeclaration", node, children) do
    {params, body} = split_params_body(children)
    name = node["name"] || ""

    {:function_def,
     [
       name: name,
       function: name,
       params: params,
       arity: length(params),
       visibility: visibility(name),
       constructor: true
     ], body}
  end

  defp abstract("FieldDeclaration", node, children) do
    {:property, [name: node["name"] || ""], children}
  end

  defp abstract("VariableDeclaration", node, children) do
    name = node["name"] || ""

    case children do
      [value] ->
        {:assignment, [declaration: true, dart_type: dart_type(node)],
         [{:variable, [scope: :local], name}, value]}

      [] ->
        {:variable, [scope: :local, declaration: true], name}

      values ->
        {:assignment, [declaration: true], [{:variable, [scope: :local], name}, pack(values)]}
    end
  end

  defp abstract("VariableDeclarationStatement", _node, children),
    do: {:block, [], children}

  defp abstract("FormalParameter", node, children) do
    name = node["name"] || "_"
    kind = param_kind(node)

    attributes =
      [
        name: name,
        kind: kind,
        dart_type: dart_type(node)
      ] ++ default_attribute(children)

    {:param, attributes, name}
  end

  defp abstract("Block", _node, children), do: {:block, [], children}

  # A Dart `ExpressionStatement` is an expression plus a `;`. MetaAST has no
  # statement wrapper — an expression statement is just its expression — so
  # the wrapper is dropped here and recorded in metadata instead. Without the
  # marker `FromMeta` has no way to know a `;` belongs after the expression,
  # and the printer emits `print(x)` where `print(x);` is required.
  defp abstract("ExpressionStatement", _node, children) do
    case children do
      [single] ->
        {type, meta, value} = single
        {type, Keyword.put(meta, :dart_expression_statement, true), value}

      [] ->
        {:block, [], []}

      many ->
        {:block, [], many}
    end
  end

  defp abstract("ReturnStatement", _node, children) do
    case children do
      [] -> {:early_return, [], []}
      [single] -> {:early_return, [], [single]}
      many -> {:early_return, [], [pack(many)]}
    end
  end

  defp abstract("IfStatement", _node, children) do
    case children do
      [condition, then_block] ->
        {:conditional, [], [condition, then_block, nil]}

      [condition, then_block, else_block] ->
        {:conditional, [], [condition, then_block, else_block]}

      _ ->
        fail("Invalid IfStatement child boundaries")
    end
  end

  defp abstract("ForStatement", _node, children) do
    case children do
      [init, condition, updaters, body] ->
        {:loop, [loop_type: :for], [init, condition, updaters, body]}

      [body] ->
        {:loop, [loop_type: :infinite], [body]}

      _ ->
        fail("Invalid ForStatement child boundaries")
    end
  end

  defp abstract("ForEachStatement", _node, children) do
    case children do
      [variable, iterable, body] ->
        {:loop, [loop_type: :for_each], [variable, iterable, body]}

      _ ->
        fail("Invalid ForEachStatement child boundaries")
    end
  end

  defp abstract("WhileStatement", _node, children) do
    case children do
      [condition, body] -> {:loop, [loop_type: :while], [condition, body]}
      _ -> fail("Invalid WhileStatement")
    end
  end

  defp abstract("DoStatement", _node, children) do
    case children do
      [body, condition] -> {:loop, [loop_type: :do_while], [body, condition]}
      _ -> fail("Invalid DoStatement")
    end
  end

  defp abstract("SwitchStatement", _node, [expression | members]) do
    {:pattern_match, [], [expression | members]}
  end

  # A switch *expression* (`return switch (x) { >= 90 => 'A', ... }`) is the
  # expression form of the same construct: a scrutinee plus one arm per case.
  # Mapping it to `:pattern_match` keeps it in the portable layer instead of
  # falling through to `:language_specific`, and gives the arms the
  # `:match_arm` shape `AST.conforms?/1` requires of a `:pattern_match`.
  defp abstract("SwitchExpression", _node, [expression | cases]) do
    {:pattern_match, [switch_expression: true], [expression | cases]}
  end

  # `SwitchExpressionCase` children are `[pattern, value]`. The pattern is a
  # `Pattern` node (kept verbatim as `:language_specific`), and the value is
  # the arm body — a single expression, so it becomes a one-element body.
  defp abstract("SwitchExpressionCase", _node, [pattern, value]) do
    {:match_arm, [pattern: pattern], [value]}
  end

  defp abstract("SwitchExpressionCase", _node, [pattern]) do
    {:match_arm, [pattern: pattern], []}
  end

  defp abstract("SwitchExpressionCase", _node, children) do
    {:match_arm, [pattern: :_], children}
  end

  defp abstract("SwitchCase", node, children) do
    is_default = node["value"] == true

    case children do
      [] ->
        {:match_arm, [pattern: :_], []}

      [pattern | body] when is_default ->
        _ = pattern
        {:match_arm, [pattern: :_], body}

      [pattern | body] ->
        {:match_arm, [pattern: pattern], body}
    end
  end

  defp abstract("TryStatement", _node, [body | rest]) do
    {catches, finally} = split_catches_finally(rest)
    {:exception_handling, [], [body, catches, finally]}
  end

  defp abstract("CatchClause", node, [body]) do
    {:match_arm,
     [
       clause_type: :catch,
       pattern: {:variable, [scope: :local], node["name"] || "_"},
       exception_name: node["name"]
     ], [body]}
  end

  defp abstract("CatchClause", _node, children),
    do: {:match_arm, [clause_type: :catch], children}

  # ── Expressions ───────────────────────────────────────────────────────

  defp abstract("BinaryExpression", node, [left, right]) do
    {category, operator} = operator(node["name"])
    {:binary_op, [category: category, operator: operator], [left, right]}
  end

  defp abstract("PrefixExpression", node, [operand]) do
    {category, operator} = unary_operator(node["name"])
    {:unary_op, [category: category, operator: operator], [operand]}
  end

  defp abstract("PostfixExpression", node, [operand]) do
    {category, operator} = unary_operator(node["name"])
    {:unary_op, [category: category, operator: operator, postfix: true], [operand]}
  end

  defp abstract("AssignmentExpression", node, [left, right]) do
    token = node["name"] || "="

    if token == "=" do
      {:assignment, [operator: :=, dart_token: token], [left, right]}
    else
      base = String.trim_trailing(token, "=")
      {category, operator} = operator(base)

      {:augmented_assignment, [category: category, operator: operator, dart_token: token],
       [left, right]}
    end
  end

  defp abstract("ConditionalExpression", _node, [condition, then_expr, else_expr]) do
    {:conditional, [ternary: true], [condition, then_expr, else_expr]}
  end

  defp abstract("SimpleIdentifier", node, _),
    do: {:variable, [scope: :local], node["name"] || "_"}

  # `a.b` where `a` is a plain identifier. The bridge emits the prefix as a
  # `SimpleIdentifier` child, so the receiver is kept — an `:attribute_access`
  # node with no children does not conform to the MetaAST contract.
  defp abstract("PrefixedIdentifier", node, [receiver | _]) do
    {:attribute_access, [attribute: node["name"] || ""], [receiver]}
  end

  defp abstract("PrefixedIdentifier", node, _children) do
    {:attribute_access, [attribute: node["name"] || ""], []}
  end

  defp abstract("PropertyAccess", node, [target]) do
    {:attribute_access, [attribute: node["name"] || ""], [target]}
  end

  defp abstract("MethodInvocation", node, children) do
    has_target = get_in(node, ["extra", "has_target"]) == true

    {target, rest} =
      if has_target do
        case children do
          [t | tail] -> {t, tail}
          [] -> {nil, []}
        end
      else
        {nil, children}
      end

    # The bridge wraps arguments in an `ArgumentList` node, which abstracts to
    # a `{:block, [arguments: true], args}`. Flatten it so the call's children
    # are the arguments themselves, matching every other adapter's shape.
    args = flatten_arguments(rest)

    attributes =
      [
        name: node["name"] || "",
        dart_has_target: has_target
      ] ++ if(target, do: [receiver: target], else: [])

    {:function_call, attributes, args}
  end

  defp abstract("FunctionExpression", _node, children) do
    {params, body} = split_params_body(children)
    {:lambda, [params: params, arity: length(params), captures: []], body}
  end

  defp abstract("ExpressionFunctionBody", _node, children) do
    case children do
      [expr] -> {:block, [expression_body: true], [expr]}
      other -> {:block, [expression_body: true], other}
    end
  end

  defp abstract("BlockFunctionBody", _node, children), do: {:block, [], children}

  defp abstract("EmptyFunctionBody", _node, _children), do: {:block, [], []}

  # `'$x'` / `'${x}'`. MetaAST has no interpolation-expression node, so the
  # inner expression is kept as-is and tagged in metadata. Without the tag
  # `FromMeta` had no way to know the `$`/`${}` marker belonged there, and
  # `'Vector($x, $y)'` printed as `'Vector(x, y)'` -- a plain string literal,
  # which re-parsed to a different node entirely. The `braced` flag is
  # carried too so `${x}` is not silently rewritten as `$x`.
  defp abstract("InterpolationExpression", node, [expr]) do
    {type, meta, value} = expr
    extra = node["extra"] || %{}

    meta =
      meta
      |> Keyword.put(:dart_interpolation_expression, true)
      |> then(fn m ->
        if extra["braced"] == true, do: Keyword.put(m, :dart_braced, true), else: m
      end)

    {type, meta, value}
  end

  defp abstract("InterpolationExpression", _node, children), do: {:block, [], children}

  defp abstract("TypeAnnotation", node, _children),
    do: {:type_annotation, [annotation_type: :type, name: node["name"] || ""], []}

  defp abstract("ArgumentList", _node, children), do: {:block, [arguments: true], children}

  defp abstract("NamedExpression", node, [value]) do
    {:pair, [name: node["name"] || ""], [{:variable, [scope: :label], node["name"] || ""}, value]}
  end

  defp abstract("ThrowExpression", _node, [expr]) do
    {:throw, [], [expr]}
  end

  # Parentheses are load-bearing for precedence: `(a ?? b) + c` and
  # `a ?? b + c` parse differently. MetaAST has no grouping node, so the
  # fact is recorded in metadata and `FromMeta` re-wraps the expression in a
  # `ParenthesizedExpression`. Dropping it silently changed the meaning of
  # the printed code.
  defp abstract("ParenthesizedExpression", _node, [expr]) do
    {type, meta, value} = expr
    {type, Keyword.put(meta, :dart_parenthesized, true), value}
  end

  defp abstract("InstanceCreationExpression", node, children) do
    {constructor, args} =
      case children do
        [c | rest] -> {c, rest}
        [] -> {{:variable, [], node["name"] || "new"}, []}
      end

    # The bridge wraps the arguments in an `ArgumentList` node, which
    # abstracts to a `{:block, [arguments: true], args}`. Flatten it exactly
    # as `MethodInvocation` does: `FromMeta` re-wraps the children in a single
    # `ArgumentList`, so leaving the block in place produced a second one and
    # `Duration(milliseconds: 10)` printed as `Duration((milliseconds: 10))`.
    {:function_call, [name: node["name"] || "", constructor: true, dart_constructor: constructor],
     flatten_arguments(args)}
  end

  defp abstract("CascadeExpression", _node, [target | sections]) do
    {:language_specific, [language: :dart, hint: :cascade], [target | sections]}
  end

  # `for (var x in xs)` and `for (var i = 0; ...)` loop variables. A
  # `DeclaredIdentifier` is the loop variable declaration itself, which has a
  # portable analogue: a local variable. The `final`/`const`/`keyword`
  # modifiers are kept in metadata so `FromMeta` can restore the
  # `DeclaredIdentifier` shape — without them `for (final x in xs)` printed
  # as `for (x in xs)`, which changes the variable's mutability.
  defp abstract("DeclaredIdentifier", node, _children) do
    extra = node["extra"] || %{}

    attributes =
      [
        scope: :local,
        declaration: true,
        dart_type: dart_type(node),
        dart_declared_identifier: true
      ] ++
        if(extra["final"] == true, do: [dart_final: true], else: []) ++
        if(extra["const"] == true, do: [dart_const: true], else: []) ++
        if(is_binary(extra["keyword"]), do: [dart_keyword: extra["keyword"]], else: [])

    {:variable, attributes, node["name"] || "_"}
  end

  # `xs[i]`. There is no portable indexing node, so the target and the index
  # are kept as children of an `:attribute_access` whose attribute is the
  # index expression — the same shape `PropertyAccess` produces for `a.b`.
  defp abstract("IndexExpression", _node, [target, index]) do
    {:attribute_access, [attribute: "[]", index: index], [target]}
  end

  defp abstract("IndexExpression", _node, children) do
    {:language_specific, [language: :dart, hint: :index], children}
  end

  # ── Literals ──────────────────────────────────────────────────────────

  defp abstract("IntegerLiteral", node, _), do: {:literal, [subtype: :integer], node["value"]}

  defp abstract("DoubleLiteral", node, _), do: {:literal, [subtype: :float], node["value"]}

  defp abstract("SimpleStringLiteral", node, _),
    do: {:literal, [subtype: :string], node["value"] || ""}

  defp abstract("BooleanLiteral", node, _),
    do: {:literal, [subtype: :boolean], node["value"] == true}

  defp abstract("NullLiteral", _node, _), do: {:literal, [subtype: :null], nil}

  defp abstract("ListLiteral", _node, children), do: {:list, [], children}

  defp abstract("SetOrMapLiteral", _node, children), do: {:map, [], children}

  defp abstract("MapLiteralEntry", _node, [key, value]), do: {:pair, [], [key, value]}

  defp abstract("StringInterpolation", _node, parts), do: {:string_interpolation, [], parts}

  defp abstract("InterpolationString", node, _),
    do: {:literal, [subtype: :string], node["value"] || ""}

  # ── Fallback ──────────────────────────────────────────────────────────

  defp abstract(_kind, _node, children), do: {:language_specific, [], children}

  # ── Helpers ───────────────────────────────────────────────────────────

  # Unwraps a trailing `ArgumentList` block so a call's children are its
  # arguments directly. Non-`ArgumentList` children pass through unchanged.
  defp flatten_arguments(children) do
    Enum.flat_map(children, fn
      {:block, meta, args} when is_list(args) ->
        if Keyword.get(meta, :arguments), do: args, else: [{:block, meta, args}]

      other ->
        [other]
    end)
  end

  # Splits `[param, param, ..., body]` into `{params, body}`.
  defp split_params_body(children) do
    {params, rest} =
      Enum.split_while(children, fn
        {:param, _, _} -> true
        _ -> false
      end)

    {params, rest}
  end

  # `CatchClause` abstracts to `:match_arm` with `clause_type: :catch`, so that
  # is the tag to split on. Matching the M1 kind here would leave every catch
  # clause in the `finally` slot and drop it from the tree.
  defp split_catches_finally(rest) do
    {catches, finally} =
      Enum.split_with(rest, fn
        {:match_arm, meta, _} -> Keyword.get(meta, :clause_type) == :catch
        _ -> false
      end)

    {catches, List.first(finally)}
  end

  defp param_kind(node) do
    case node["value_type"] do
      "required_positional" -> :positional
      "optional_positional" -> :optional
      "named" -> :named
      _ -> :positional
    end
  end

  defp default_attribute(children) do
    case children do
      [default | _] -> [default: default]
      _ -> []
    end
  end

  defp parent_name(node) do
    case node["type_node"] do
      %{"name" => name} when is_binary(name) -> name
      _ -> nil
    end
  end

  defp pack([single]), do: single
  defp pack(nodes), do: {:tuple, [dart_sequence: true], nodes}

  defp optional(meta, _key, nil), do: meta
  defp optional(meta, key, value), do: Keyword.put(meta, key, convert(value))

  # Converts a node's declared type into MetaAST, or `nil` when it has none.
  #
  # Every `dart_type` attribute must go through here: attaching the raw M1 map
  # leaves a non-MetaAST value in the metadata, which `FromMeta` cannot reify
  # and which makes the node fail `AST.conforms?/1`.
  defp dart_type(%{"type_node" => %{"kind" => _} = type_node}), do: convert(type_node)
  defp dart_type(_node), do: nil

  defp location(meta, span) when is_map(span) do
    Enum.reduce(
      [{"line", :line}, {"col", :col}, {"end_line", :end_line}, {"end_col", :end_col}],
      meta,
      fn {wire_key, meta_key}, acc ->
        case span[wire_key] do
          value when is_integer(value) -> Keyword.put(acc, meta_key, value)
          _ -> acc
        end
      end
    )
  end

  defp location(meta, _), do: meta

  defp operator(token) do
    case @operators[token] do
      nil -> fail("Unsupported Dart operator #{inspect(token)}")
      operator -> operator
    end
  end

  defp unary_operator(token) do
    case token do
      "-" -> {:arithmetic, :-}
      "+" -> {:arithmetic, :+}
      "!" -> {:boolean, :not}
      "~" -> {:bitwise, :bnot}
      "++" -> {:arithmetic, :inc}
      "--" -> {:arithmetic, :dec}
      other -> fail("Unsupported Dart unary operator #{inspect(other)}")
    end
  end

  defp visibility(name) do
    if Regex.match?(~r/^[A-Z]/, name), do: :public, else: :private
  end

  defp validate_wire_node(node) do
    unless is_binary(node["kind"]), do: fail("Dart AST kind must be a string")

    for {key, predicate} <- [
          {"children", &is_list/1},
          {"extra", &is_map/1},
          {"span", &is_map/1},
          {"type_node", &is_map/1}
        ] do
      if Map.has_key?(node, key) and not predicate.(node[key]),
        do: fail("Dart AST #{key} has an invalid value")
    end
  end

  defp fail(reason), do: throw({:dart_transform, reason})
end
