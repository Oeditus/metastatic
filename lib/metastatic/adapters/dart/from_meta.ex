defmodule Metastatic.Adapters.Dart.FromMeta do
  import Kernel, except: [node: 1]

  @moduledoc """
  Reifies MetaAST into the Dart bridge's tagged JSON contract.

  Every child is rebuilt recursively. Only unchanged primitive literal
  spelling is restored from preservation metadata; an original file is never
  replayed.
  """

  @operators %{
    :+ => "+",
    :- => "-",
    :* => "*",
    :/ => "/",
    :div => "~/",
    :rem => "%",
    :== => "==",
    :!= => "!=",
    :< => "<",
    :> => ">",
    :<= => "<=",
    :>= => ">=",
    :and => "&&",
    :or => "||",
    :band => "&",
    :bor => "|",
    :bxor => "^",
    :bsl => "<<",
    :bsr => ">>",
    :"??" => "??"
  }

  @doc """
  Converts MetaAST to a Dart M1 node, returning errors for unsupported syntax.

      iex> {:ok, node} = Metastatic.Adapters.Dart.FromMeta.transform({:variable, [], "x"})
      iex> node["kind"]
      "SimpleIdentifier"
  """
  @spec transform(Metastatic.AST.meta_ast(), map()) :: {:ok, map()} | {:error, String.t()}
  def transform(ast, metadata \\ %{}) do
    _ = metadata

    if Metastatic.AST.conforms?(ast) do
      try do
        {:ok, convert(ast)}
      rescue
        error in [ArgumentError, FunctionClauseError, MatchError] ->
          {:error, "Invalid MetaAST for Dart: #{Exception.message(error)}"}
      catch
        {:dart_reification, reason} -> {:error, reason}
      end
    else
      {:error, "Cannot reify a non-conforming MetaAST as Dart"}
    end
  end

  defp convert({type, meta, value}) do
    base = meta[:original_dart] || node(default_kind(type, meta))
    base = recursive_field(base, "type_node", meta[:dart_type])
    node = reify(type, meta, value, base)

    # `ToMeta` drops the `ExpressionStatement` wrapper (an expression
    # statement *is* its expression in MetaAST) and records the fact in
    # metadata. Restore it so the printer emits the trailing `;`.
    node =
      if meta[:dart_expression_statement] do
        node("ExpressionStatement") |> Map.put("children", [node])
      else
        node
      end

    # Parentheses are preserved for precedence: `ToMeta` records the grouping
    # in metadata because MetaAST has no grouping node.
    node =
      if meta[:dart_parenthesized] do
        node("ParenthesizedExpression") |> Map.put("children", [node])
      else
        node
      end

    # `'$x'` / `'${x}'`: `ToMeta` keeps the inner expression and tags it,
    # because MetaAST has no interpolation-expression node. Restore the
    # wrapper so the printer emits the `$`/`${}` marker -- without it
    # `'Vector($x, $y)'` printed as the plain string `'Vector(x, y)'`.
    if meta[:dart_interpolation_expression] do
      extra = if meta[:dart_braced], do: %{"braced" => true}, else: %{}

      node("InterpolationExpression")
      |> Map.put("children", [node])
      |> Map.put("extra", extra)
    else
      node
    end
  end

  defp reify(:variable, meta, name, base) do
    if meta[:dart_declared_identifier] do
      extra = %{}
      extra = if meta[:dart_final], do: Map.put(extra, "final", true), else: extra
      extra = if meta[:dart_const], do: Map.put(extra, "const", true), else: extra

      extra =
        if is_binary(meta[:dart_keyword]),
          do: Map.put(extra, "keyword", meta[:dart_keyword]),
          else: extra

      base
      |> kind("DeclaredIdentifier")
      |> Map.put("name", to_string(name))
      |> Map.put("extra", extra)
    else
      base |> kind("SimpleIdentifier") |> Map.put("name", to_string(name))
    end
  end

  defp reify(:literal, meta, value, base) do
    case meta[:subtype] do
      :null ->
        base |> kind("NullLiteral") |> Map.put("value_type", "null")

      :boolean ->
        base |> kind("BooleanLiteral") |> Map.put("value_type", "bool") |> Map.put("value", value)

      subtype when subtype in [:integer, :float, :string] ->
        literal_type = %{integer: "int", float: "double", string: "string"}[subtype]

        kind =
          %{integer: "IntegerLiteral", float: "DoubleLiteral", string: "SimpleStringLiteral"}[
            subtype
          ]

        if meta[:dart_baseline] === value and base["value_type"] == literal_type do
          base
        else
          base |> kind(kind) |> Map.put("value_type", literal_type) |> Map.put("value", value)
        end

      _ ->
        fail("Unsupported Dart literal subtype: #{inspect(meta[:subtype])}")
    end
  end

  defp reify(:binary_op, meta, [left, right], base) do
    base
    |> kind("BinaryExpression")
    |> Map.put("name", operator(meta[:operator]))
    |> put_children([left, right])
  end

  defp reify(:unary_op, meta, [operand], base) do
    kind = if meta[:postfix], do: "PostfixExpression", else: "PrefixExpression"

    base
    |> kind(kind)
    |> Map.put("name", unary_operator(meta[:operator]))
    |> put_children([operand])
  end

  # A `declaration: true` assignment came from a `VariableDeclaration`, not an
  # `AssignmentExpression`. Reifying it as an assignment loses the `var` /
  # `final` / `const` keyword and the declared type, and prints `x = 1` where
  # `var x = 1` is required.
  defp reify(:assignment, meta, [left, right], base) do
    if meta[:declaration] do
      base
      |> kind("VariableDeclaration")
      |> Map.put("name", variable_name(left))
      |> put_children([right])
    else
      token = meta[:dart_token] || "="

      base
      |> kind("AssignmentExpression")
      |> Map.put("name", token)
      |> put_children([left, right])
    end
  end

  defp reify(:augmented_assignment, meta, [left, right], base) do
    token = meta[:dart_token] || operator(meta[:operator]) <> "="

    base
    |> kind("AssignmentExpression")
    |> Map.put("name", token)
    |> put_children([left, right])
  end

  defp reify(:conditional, meta, [condition, then_expr, else_expr], base) do
    children = Enum.reject([condition, then_expr, else_expr], &is_nil/1)

    base
    |> kind(if(meta[:ternary], do: "ConditionalExpression", else: "IfStatement"))
    |> put_children(children)
  end

  # An `:attribute_access` whose attribute is "[]" came from a Dart
  # `IndexExpression` (`xs[i]`), which carries the index in metadata. Reify it
  # back to the two-child `IndexExpression` shape the bridge expects.
  defp reify(:attribute_access, meta, children, base) do
    if meta[:attribute] == "[]" and meta[:index] do
      base
      |> kind("IndexExpression")
      |> put_children(children ++ [meta[:index]])
    else
      base
      |> kind("PropertyAccess")
      |> Map.put("name", meta[:attribute])
      |> put_children(children)
    end
  end

  # A declared type (`int`, `List<int>`, `Widget`). The bridge keeps types
  # opaque, so the printed source is restored verbatim from `name`.
  defp reify(:type_annotation, meta, _children, base) do
    base
    |> kind("TypeAnnotation")
    |> Map.put("name", meta[:name])
    |> Map.put_new("source", meta[:name])
  end

  defp reify(:function_call, meta, args, base) do
    if meta[:constructor] do
      constructor =
        meta[:dart_constructor] || node("SimpleIdentifier") |> Map.put("name", meta[:name])

      base
      |> kind("InstanceCreationExpression")
      |> Map.put("name", meta[:name])
      |> Map.put("children", [convert(constructor), argument_list(args)])
    else
      has_target = meta[:dart_has_target] == true

      children =
        if has_target and meta[:receiver] do
          [convert(meta[:receiver]), argument_list(args)]
        else
          [argument_list(args)]
        end

      base
      |> kind("MethodInvocation")
      |> Map.put("name", meta[:name])
      |> extra("has_target", has_target)
      |> Map.put("children", children)
    end
  end

  # A `:pair` abstracts two different M1 nodes, and they do not have the same
  # child arity:
  #
  #   * `MapLiteralEntry` (`{'a': 1}`) is `[key, value]` -- both children are
  #     real, and the printer emits both.
  #   * `NamedExpression` (`f(title: 'Demo')`) carries the argument name in
  #     `name` and only the *value* as its child. `ToMeta` synthesises a
  #     `{:variable, [scope: :label], name}` for the key so the MetaAST pair
  #     stays self-describing, but that label is not a printed child: emitting
  #     it made the printer write `title: title` and drop the value.
  defp reify(:pair, meta, [key, value], base) do
    if meta[:name] do
      base
      |> kind("NamedExpression")
      |> Map.put("name", meta[:name])
      |> put_children([value])
    else
      base
      |> kind("MapLiteralEntry")
      |> Map.put("name", meta[:name])
      |> put_children([key, value])
    end
  end

  defp reify(:throw, _meta, [expr], base),
    do: base |> kind("ThrowExpression") |> put_children([expr])

  defp reify(type, _meta, children, base) when type in [:list, :map] do
    kind = if type == :list, do: "ListLiteral", else: "SetOrMapLiteral"
    base |> kind(kind) |> put_children(children)
  end

  defp reify(:string_interpolation, _meta, parts, base),
    do: base |> kind("StringInterpolation") |> put_children(parts)

  defp reify(:block, meta, children, base) do
    cond do
      meta[:expression_body] ->
        base |> kind("ExpressionFunctionBody") |> put_children(children)

      meta[:arguments] ->
        base |> kind("ArgumentList") |> put_children(children)

      # Several distinct M1 kinds are flattened to a plain `:block` by
      # `ToMeta` (function bodies, variable-declaration statements). The
      # printer dispatches on `kind`, so the original has to be restored from
      # the preserved M1 node — a `Block` where a `BlockFunctionBody` is
      # required emits a function with no body, and a `Block` where a
      # `VariableDeclarationStatement` is required emits no `;`.
      flattened_kind(meta) ->
        base |> kind(flattened_kind(meta)) |> put_children(children)

      true ->
        base |> kind("Block") |> put_children(children)
    end
  end

  defp reify(:container, meta, children, base) do
    case {meta[:dart_kind], meta[:container_type]} do
      {"CompilationUnit", _} ->
        base
        |> kind("CompilationUnit")
        |> Map.put("name", meta[:name] || "")
        |> put_children(children)

      {nil, :module} ->
        base
        |> kind("CompilationUnit")
        |> Map.put("name", meta[:name] || "")
        |> put_children(children)

      {_, container_type} ->
        kind =
          case container_type do
            :mixin -> "MixinDeclaration"
            :enum -> "EnumDeclaration"
            :extension -> "ExtensionDeclaration"
            _ -> "ClassDeclaration"
          end

        base
        |> kind(kind)
        |> Map.put("name", meta[:name] || "")
        |> maybe_parent(meta[:parent])
        |> put_children(children)
    end
  end

  defp reify(:property, meta, children, base) do
    base
    |> kind("FieldDeclaration")
    |> Map.put("name", meta[:name])
    |> put_children(children)
  end

  defp reify(type, meta, body, base) when type in [:function_def, :lambda] do
    params = Enum.map(meta[:params] || [], &convert/1)

    if type == :function_def do
      kind =
        cond do
          meta[:constructor] -> "ConstructorDeclaration"
          meta[:dart_kind] == "MethodDeclaration" -> "MethodDeclaration"
          true -> "FunctionDeclaration"
        end

      base
      |> kind(kind)
      |> Map.put("name", meta[:name])
      |> recursive_field("type_node", meta[:dart_return_type])
      |> Map.put("children", params ++ Enum.map(body, &convert/1))
    else
      base
      |> kind("FunctionExpression")
      |> Map.put("children", params ++ Enum.map(body, &convert/1))
    end
  end

  defp reify(:param, meta, name, base) do
    value_type =
      case meta[:kind] do
        :named -> "named"
        :optional -> "optional_positional"
        _ -> "required_positional"
      end

    children =
      case meta[:default] do
        nil -> []
        default -> [convert(default)]
      end

    base
    |> kind("FormalParameter")
    |> Map.put("name", to_string(name))
    |> Map.put("value_type", value_type)
    |> put_children(children)
  end

  defp reify(:early_return, _meta, children, base) do
    values =
      case children do
        [] -> []
        [nil] -> []
        [value] -> sequence(value)
      end

    base |> kind("ReturnStatement") |> put_children(values)
  end

  defp reify(:loop, meta, children, base) do
    case {meta[:loop_type], children} do
      {:infinite, [body]} ->
        base |> kind("ForStatement") |> Map.put("children", [convert(body)])

      {:for, [init, condition, updaters, body]} ->
        base
        |> kind("ForStatement")
        |> put_children([init, condition, updaters, body])

      {:for_each, [variable, iterable, body]} ->
        base |> kind("ForEachStatement") |> put_children([variable, iterable, body])

      {:while, [condition, body]} ->
        base |> kind("WhileStatement") |> put_children([condition, body])

      {:do_while, [body, condition]} ->
        base |> kind("DoStatement") |> put_children([body, condition])

      _ ->
        fail("Unsupported Dart loop shape")
    end
  end

  defp reify(:pattern_match, meta, [expression | members], base) do
    if meta[:switch_expression] do
      base |> kind("SwitchExpression") |> put_children([expression | members])
    else
      base |> kind("SwitchStatement") |> put_children([expression | members])
    end
  end

  # A `:match_arm` reifies to a `CatchClause` (when `clause_type: :catch`),
  # a `SwitchCase` (statement form), or a `SwitchExpressionCase` (expression
  # form). The expression form's children are `[pattern, value]` — a single
  # expression, not a body list.
  defp reify(:match_arm, meta, body, base) do
    pattern = meta[:pattern]

    cond do
      meta[:clause_type] == :catch ->
        name =
          case pattern do
            {:variable, _, n} -> n
            _ -> meta[:exception_name]
          end

        base
        |> kind("CatchClause")
        |> Map.put("name", name)
        |> put_children(body)

      meta[:dart_kind] == "SwitchExpressionCase" ->
        children =
          case body do
            [value] -> [convert(pattern), convert(value)]
            [] -> [convert(pattern)]
            many -> [convert(pattern) | Enum.map(many, &convert/1)]
          end

        base |> kind("SwitchExpressionCase") |> Map.put("children", children)

      true ->
        children =
          if pattern == :_ do
            Enum.map(body, &convert/1)
          else
            [convert(pattern) | Enum.map(body, &convert/1)]
          end

        base
        |> kind("SwitchCase")
        |> Map.put("value", pattern == :_)
        |> Map.put("children", children)
    end
  end

  defp reify(:exception_handling, _meta, [body, catches, finally], base) do
    children =
      [convert(body)] ++
        Enum.map(catches, &convert/1) ++ if(finally, do: [convert(finally)], else: [])

    base |> kind("TryStatement") |> Map.put("children", children)
  end

  defp reify(:language_specific, meta, children, base) when is_list(children) do
    if meta[:language] == :dart and is_binary(meta[:dart_kind]) and is_map(meta[:original_dart]),
      do: put_children(base, children),
      else: fail("Native payload is not a preserved Dart node")
  end

  defp reify(type, _, _, _), do: fail("Unsupported MetaAST node for Dart: #{inspect(type)}")

  # ── Helpers ───────────────────────────────────────────────────────────

  defp sequence({:tuple, meta, elements} = ast) do
    if meta[:dart_sequence], do: elements, else: [ast]
  end

  defp sequence(ast), do: [ast]

  # The printer expects a call's arguments as a single `ArgumentList` child:
  # `MethodInvocation` emits `children[index]` as the argument list, and
  # `InstanceCreationExpression` emits `children.last`. Handing it the bare
  # arguments instead makes it print the first argument where `(...)` belongs
  # — `obj.method(1, 2)` came back as `obj.method1`.
  defp argument_list(args) do
    node("ArgumentList")
    |> Map.put("children", Enum.map(args, &convert/1))
  end

  # The name of the variable an assignment declares, taken from the
  # `:variable` node that `ToMeta` puts in the target position.
  defp variable_name({:variable, _meta, name}), do: to_string(name)
  defp variable_name(other), do: to_string(other)

  # M1 kinds that `ToMeta` abstracts to `:block` and that the printer must see
  # under their original name to emit correctly.
  @flattened_block_kinds [
    "BlockFunctionBody",
    "EmptyFunctionBody",
    "VariableDeclarationStatement"
  ]

  defp flattened_kind(meta) do
    case meta[:dart_kind] do
      kind when kind in @flattened_block_kinds -> kind
      _ -> nil
    end
  end

  defp maybe_parent(base, nil), do: base

  # The bridge models a class's `extends` clause as a `TypeAnnotation` whose
  # `name` is the superclass name and whose `source` is the printed clause.
  # Emitting a `NamedType` here would be a kind the printer does not know.
  defp maybe_parent(base, parent) do
    type_node =
      node("TypeAnnotation")
      |> Map.put("name", parent)
      |> Map.put("source", parent)

    Map.put(base, "type_node", type_node)
  end

  defp recursive_field(base, _, nil), do: base
  defp recursive_field(base, key, ast), do: Map.put(base, key, convert(ast))

  defp put_children(base, children), do: Map.put(base, "children", Enum.map(children, &convert/1))

  defp kind(base, kind), do: Map.put(base, "kind", kind)

  defp node(kind),
    do: %{"kind" => kind, "span" => %{"line" => 0, "col" => 0, "end_line" => 0, "end_col" => 0}}

  defp extra(base, key, value),
    do: Map.update(base, "extra", %{key => value}, &Map.put(&1, key, value))

  defp operator(operator),
    do: @operators[operator] || fail("Unsupported Dart operator: #{inspect(operator)}")

  defp unary_operator(operator) do
    case operator do
      :- -> "-"
      :+ -> "+"
      :not -> "!"
      :bnot -> "~"
      :inc -> "++"
      :dec -> "--"
      other -> fail("Unsupported Dart unary operator: #{inspect(other)}")
    end
  end

  defp default_kind(:variable, _), do: "SimpleIdentifier"
  defp default_kind(:literal, _), do: "IntegerLiteral"
  defp default_kind(:block, _), do: "Block"
  defp default_kind(_, meta), do: meta[:dart_kind] || "Unsupported"

  defp fail(reason), do: throw({:dart_reification, reason})
end
