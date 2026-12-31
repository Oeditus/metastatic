defmodule Metastatic.Adapters.Cpp.ToMeta do
  ## Copyright (c) 2026, Serge Aleynikov

  @moduledoc """
  Transform C++ AST from libclang (M1) to MetaAST (M2).

  Transforms declarations, statements, expressions and literals into uniform
  MetaAST 3-tuples: `{type_atom, keyword_meta, children_or_value}`.

  ## Mapping strategy

  Every node is mapped to the highest (most portable) MetaAST layer it can
  reach; `:language_specific` is used only for constructs with no
  cross-language analogue (templates, raw pointers, etc.).

  ### M2.1 Core

  | C++ (M1) | MetaAST (M2) |
  | :--- | :--- |
  | `IntLiteral` | `{:literal, [subtype: :integer], value}` |
  | `FloatLiteral` | `{:literal, [subtype: :float], value}` |
  | `StringLiteral` | `{:literal, [subtype: :string], value}` |
  | `CharLiteral` | `{:literal, [subtype: :char], value}` |
  | `BoolLiteral` | `{:literal, [subtype: :boolean], value}` |
  | `NullLiteral` | `{:literal, [subtype: :null], nil}` |
  | `Identifier` | `{:variable, [scope: :local], name}` |
  | `BinaryExpr` | `{:binary_op, [category: ..., operator: ...], [l, r]}` |
  | `UnaryExpr` | `{:unary_op, [category: ..., operator: ...], [operand]}` |
  | `CallExpr` | `{:function_call, [name: ...], args}` |
  | `IfStmt` | `{:conditional, [], [cond, then, else]}` |
  | `ReturnStmt` | `{:early_return, [], [value]}` |
  | `Block` | `{:block, [], statements}` |
  | `CompoundAssignment` | `{:augmented_assignment, [...], [target, value]}` |

  ### M2.2 Extended

  | C++ | MetaAST |
  | :--- | :--- |
  | `WhileStmt` / `DoStmt` / `ForStmt` / `ForRangeStmt` | `{:loop, [loop_type: ...], ...}` |
  | `SwitchStmt` | `{:pattern_match, [], [scrutinee, arms...]}` |
  | `LambdaExpr` | `{:lambda, [params: ...], body}` |
  | `TryStmt` | `{:exception_handling, [], [block, catches, nil]}` |

  ### M2.2s Structural

  | C++ | MetaAST |
  | :--- | :--- |
  | `FunctionDef` | `{:function_def, [name:, params:, visibility:, arity:], body}` |
  | `ClassDef` / `StructDef` / `EnumDef` / `NamespaceDef` | `{:container, [container_type:, name:], body}` |
  | `Param` | `{:param, [type: ...], name}` |
  | `MemberExpr` | `{:attribute_access, [attribute: name], [receiver]}` |
  | `IncludeDirective` | `{:import, [source:, import_type: :include], []}` |
  | `UsingDecl` | `{:import, [source:, import_type: :use], []}` |

  ### M2.3 Native

  Anything else becomes `{:language_specific, [language: :cpp, hint: ...], node}`,
  preserving the original M1 node so `FromMeta` can restore it.
  """

  alias Metastatic.AST

  @binary_operators %{
    "+" => {:arithmetic, :+},
    "-" => {:arithmetic, :-},
    "*" => {:arithmetic, :*},
    "/" => {:arithmetic, :/},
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
    ">>" => {:bitwise, :bsr}
  }

  @unary_operators %{
    "!" => {:boolean, :not},
    "-" => {:arithmetic, :-},
    "+" => {:arithmetic, :+},
    "~" => {:bitwise, :bnot},
    "*" => {:arithmetic, :deref},
    "&" => {:arithmetic, :ref}
  }

  @compound_operators %{
    "+=" => :+,
    "-=" => :-,
    "*=" => :*,
    "/=" => :/,
    "%=" => :rem,
    "&=" => :band,
    "|=" => :bor,
    "^=" => :bxor,
    "<<=" => :bsl,
    ">>=" => :bsr
  }

  @spec transform(term()) :: {:ok, term(), map()} | {:error, String.t()}
  def transform(%{"kind" => "File"} = file) do
    with {:ok, statements} <- transform_children(file) do
      {:ok, {:block, [scope: :module] ++ location(file), statements}, %{}}
    end
  end

  def transform(%{"kind" => _} = node) do
    with {:ok, meta_node} <- transform_node(node) do
      {:ok, meta_node, %{}}
    end
  end

  def transform(other) do
    {:error, "Unsupported C++ AST: #{inspect(other, limit: 5)}"}
  end

  # ----- Literals (libclang format) -----

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["IntLiteral", "FloatLiteral"] do
    raw = Map.get(node, "value", 0)
    value_type = Map.get(node, "value_type", "int")

    case value_type do
      "float" when is_number(raw) ->
        {:ok, {:literal, [subtype: :float] ++ location(node), raw * 1.0}}

      _ when is_integer(raw) ->
        {:ok, {:literal, [subtype: :integer] ++ location(node), raw}}

      _ when is_number(raw) ->
        {:ok, {:literal, [subtype: :float] ++ location(node), raw * 1.0}}

      _ ->
        {:ok, {:literal, [subtype: :integer] ++ location(node), 0}}
    end
  end

  defp transform_node(%{"kind" => "StringLiteral"} = node) do
    value = Map.get(node, "value", "")
    {:ok, {:literal, [subtype: :string] ++ location(node), value}}
  end

  defp transform_node(%{"kind" => "CharLiteral"} = node) do
    value = Map.get(node, "value", "")
    {:ok, {:literal, [subtype: :char] ++ location(node), value}}
  end

  defp transform_node(%{"kind" => "BoolLiteral"} = node) do
    value = Map.get(node, "value", false)
    {:ok, {:literal, [subtype: :boolean] ++ location(node), value}}
  end

  defp transform_node(%{"kind" => "NullLiteral"} = node) do
    {:ok, {:literal, [subtype: :null] ++ location(node), nil}}
  end

  defp transform_node(%{"kind" => "ThisExpr"} = node) do
    {:ok, {:variable, [scope: :self] ++ location(node), "this"}}
  end

  # ----- Identifiers -----

  defp transform_node(%{"kind" => "Identifier"} = node) do
    name = Map.get(node, "name", "_")
    children = Map.get(node, "children", [])

    qualifier =
      case children do
        [%{"kind" => "TypeRef", "name" => tname}] ->
          tname |> String.replace_leading("enum ", "") |> String.replace_leading("class ", "")

        [%{"kind" => "NamespaceRef", "name" => nsname}] ->
          nsname

        _ ->
          nil
      end

    qualified_name = if qualifier, do: "#{qualifier}::#{name}", else: name
    {:ok, {:variable, [scope: :local] ++ location(node), qualified_name}}
  end

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["TypeRef", "TemplateRef", "NamespaceRef"] do
    name = Map.get(node, "name", "_")
    {:ok, {:variable, [scope: :local] ++ location(node), name}}
  end

  defp transform_node(%{"kind" => "TypeName"} = node) do
    name = Map.get(node, "name", "auto")

    {:ok,
     {:type_annotation, [annotation_type: :type, type: name, language: :cpp] ++ location(node),
      []}}
  end

  # ----- Operators (libclang uses "op" field) -----

  defp transform_node(%{"kind" => "BinaryExpr"} = node) do
    op_str = Map.get(node, "op", "+")

    if op_str == "=" do
      with {:ok, [target, value]} <- transform_two_children(node) do
        {:ok, {:assignment, [operator: :=] ++ location(node), [target, value]}}
      end
    else
      with {:ok, [left, right]} <- transform_two_children(node) do
        case Map.get(@binary_operators, op_str) do
          {category, operator} ->
            {:ok,
             {:binary_op, [category: category, operator: operator] ++ location(node),
              [left, right]}}

          nil ->
            {:ok,
             {:binary_op,
              [category: :arithmetic, operator: String.to_atom(op_str)] ++ location(node),
              [left, right]}}
        end
      end
    end
  end

  defp transform_node(%{"kind" => "UnaryExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      op_str = Map.get(node, "op", "-")

      if op_str in ["++", "--"] do
        operator = if op_str == "++", do: :+, else: :-

        {:ok,
         {:augmented_assignment,
          [category: :arithmetic, operator: operator, cpp_increment: true] ++ location(node),
          [hd(children), {:literal, [subtype: :integer], 1}]}}
      else
        case Map.get(@unary_operators, op_str) do
          {category, operator} ->
            {:ok,
             {:unary_op, [category: category, operator: operator] ++ location(node), children}}

          nil ->
            {:ok,
             {:unary_op,
              [category: :arithmetic, operator: String.to_atom(op_str)] ++ location(node),
              children}}
        end
      end
    end
  end

  defp transform_node(%{"kind" => "CompoundAssignment"} = node) do
    with {:ok, [target, value]} <- transform_two_children(node) do
      op_str = Map.get(node, "op", "+=")
      operator = Map.get(@compound_operators, op_str, :+)
      {:ok, {:augmented_assignment, [operator: operator] ++ location(node), [target, value]}}
    end
  end

  # ----- Calls and member access -----

  defp transform_node(%{"kind" => "CallExpr"} = node) do
    children = Map.get(node, "children", [])
    call_name = Map.get(node, "name", "call")

    if call_name == "operator()" and length(children) >= 2 do
      [receiver | rest] = children

      actual_args =
        Enum.reject(rest, fn child ->
          Map.get(child, "name") == "operator()"
        end)

      receiver_name = extract_receiver_name(receiver)

      with {:ok, arg_asts} <- transform_list(actual_args) do
        {:ok, {:function_call, [name: receiver_name] ++ location(node), arg_asts}}
      end
    else
      non_type_children =
        Enum.reject(children, fn c ->
          Map.get(c, "kind") in ["TypeRef", "TemplateRef", "NamespaceRef"]
        end)

      case non_type_children do
        [callee | args] ->
          with {:ok, callee_ast} <- transform_node(callee),
               {:ok, arg_asts} <- transform_list(args) do
            name = Map.get(node, "name", extract_name(callee_ast))

            call_children =
              case callee do
                %{"kind" => "Identifier"} ->
                  arg_asts

                %{"kind" => "UnexposedExpr", "children" => [%{"kind" => "Identifier"}]} ->
                  arg_asts

                _ ->
                  [callee_ast | arg_asts]
              end

            {:ok, {:function_call, [name: name] ++ location(node), call_children}}
          end

        [] ->
          name = Map.get(node, "name", "call")
          {:ok, {:function_call, [name: name] ++ location(node), []}}
      end
    end
  end

  defp transform_node(%{"kind" => "MemberExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      attr = Map.get(node, "name", "member")
      arrow = Map.get(node, "arrow", false)

      {children, arrow} =
        case children do
          [] -> {[{:variable, [scope: :self], "this"}], true}
          _ -> {children, arrow}
        end

      meta = [attribute: attr, arrow: arrow] ++ location(node)
      {:ok, {:attribute_access, meta, children}}
    end
  end

  defp transform_node(%{"kind" => "SubscriptExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:function_call, [name: "[]"] ++ location(node), children}}
    end
  end

  defp transform_node(%{"kind" => "ParenExpr"} = node) do
    children = Map.get(node, "children", [])

    case children do
      [single] -> transform_node(single)
      _ -> transform_children_as_block(node)
    end
  end

  defp transform_node(%{"kind" => "TernaryExpr"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      case nodes do
        [condition, then_val, else_val] ->
          {:ok,
           {:conditional, [ternary: true] ++ location(node), [condition, then_val, else_val]}}

        _ ->
          {:ok, {:language_specific, [language: :cpp, hint: :ternary] ++ location(node), node}}
      end
    end
  end

  # ----- Statements -----

  defp transform_node(%{"kind" => "Block"} = node) do
    with {:ok, statements} <- transform_children(node) do
      {:ok, {:block, location(node), statements}}
    end
  end

  defp transform_node(%{"kind" => "DeclStmt"} = node) do
    with {:ok, children} <- transform_children(node) do
      case children do
        [single] -> {:ok, single}
        many -> {:ok, {:block, [declaration: true] ++ location(node), many}}
      end
    end
  end

  defp transform_node(%{"kind" => "EmptyStmt"} = node) do
    {:ok, {:block, [empty: true] ++ location(node), []}}
  end

  defp transform_node(%{"kind" => "ReturnStmt"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:early_return, [kind: :return] ++ location(node), children}}
    end
  end

  defp transform_node(%{"kind" => "BreakStmt"} = node) do
    {:ok, {:early_return, [kind: :break] ++ location(node), []}}
  end

  defp transform_node(%{"kind" => "ContinueStmt"} = node) do
    {:ok, {:early_return, [kind: :continue] ++ location(node), []}}
  end

  defp transform_node(%{"kind" => "GotoStmt"} = node) do
    name = Map.get(node, "name", "")
    {:ok, {:early_return, [kind: :goto, label: name] ++ location(node), []}}
  end

  defp transform_node(%{"kind" => "LabelStmt"} = node) do
    name = Map.get(node, "name", "")

    with {:ok, children} <- transform_children(node) do
      body =
        case children do
          [single] -> single
          many -> {:block, [], many}
        end

      {:ok, {:labeled, [label: name] ++ location(node), [body]}}
    end
  end

  # ----- Variable declarations -----

  defp transform_node(%{"kind" => "VarDecl"} = node) do
    name = Map.get(node, "name", "_")
    is_const = Map.get(node, "const", false)
    children = Map.get(node, "children", [])
    type_str = get_in(node, ["type_node", "name"]) || ""
    has_array_type = String.contains?(type_str, "[")

    non_type_children =
      Enum.reject(children, fn c ->
        Map.get(c, "kind") in ["TypeRef", "TemplateRef", "NamespaceRef"]
      end)

    init_child =
      cond do
        Enum.any?(children, fn c -> Map.get(c, "kind") == "InitListExpr" end) ->
          Enum.find(children, fn c -> Map.get(c, "kind") == "InitListExpr" end)

        has_array_type and non_type_children == [] ->
          nil

        non_type_children != [] ->
          List.last(non_type_children)

        true ->
          nil
      end

    with {:ok, init_ast} <- transform_optional(init_child) do
      target = {:variable, [scope: :local, declaration: true] ++ location(node), name}

      meta =
        [mutable: not is_const, declaration: true, language: :cpp] ++
          type_meta(node) ++ location(node)

      {:ok, {:assignment, meta, [target, init_ast]}}
    end
  end

  defp transform_node(%{"kind" => "FieldDecl"} = node) do
    name = Map.get(node, "name", "_")

    meta =
      [field: true, language: :cpp] ++
        type_meta(node) ++ location(node)

    {:ok, {:assignment, meta, [{:variable, [scope: :instance], name}, nil]}}
  end

  # ----- Control flow -----

  defp transform_node(%{"kind" => "IfStmt"} = node) do
    children = Map.get(node, "children", [])
    has_init = match?([%{"kind" => "DeclStmt"} | _], children)

    with {:ok, nodes} <- transform_list(children) do
      case {has_init, nodes} do
        {true, [init, condition, then_branch]} ->
          {:ok,
           {:conditional, location(node),
            [{:block, [init_if: true], [init, condition]}, unwrap_single_block(then_branch), nil]}}

        {true, [init, condition, then_branch, else_branch]} ->
          {:ok,
           {:conditional, location(node),
            [
              {:block, [init_if: true], [init, condition]},
              unwrap_single_block(then_branch),
              unwrap_single_block(else_branch)
            ]}}

        {false, [condition, then_branch]} ->
          {:ok,
           {:conditional, location(node), [condition, unwrap_single_block(then_branch), nil]}}

        {false, [condition, then_branch, else_branch]} ->
          {:ok,
           {:conditional, location(node),
            [condition, unwrap_single_block(then_branch), unwrap_single_block(else_branch)]}}

        _ ->
          {:ok, {:language_specific, [language: :cpp, hint: :if] ++ location(node), node}}
      end
    end
  end

  defp transform_node(%{"kind" => "WhileStmt"} = node) do
    with {:ok, children} <- transform_children(node) do
      case children do
        [condition, body] ->
          {:ok, {:loop, [loop_type: :while] ++ location(node), [condition, body]}}

        [init, condition, body] ->
          {:ok,
           {:loop, [loop_type: :while] ++ location(node), [{:block, [], [init, condition]}, body]}}

        other ->
          {:error, "WhileStmt: expected 2-3 children, got #{length(other)}"}
      end
    end
  end

  defp transform_node(%{"kind" => "DoStmt"} = node) do
    with {:ok, [body, condition]} <- transform_two_children(node) do
      {:ok, {:loop, [loop_type: :do_while] ++ location(node), [condition, body]}}
    end
  end

  defp transform_node(%{"kind" => "ForStmt"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      case nodes do
        [init, condition, update, body] ->
          {:ok, {:loop, [loop_type: :for] ++ location(node), [init, condition, update, body]}}

        _ ->
          {:ok, {:language_specific, [language: :cpp, hint: :for] ++ location(node), node}}
      end
    end
  end

  defp transform_node(%{"kind" => "ForRangeStmt"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      case nodes do
        [decl, range, body] ->
          iterator =
            case decl do
              {:assignment, meta, [{:variable, _, vname} | _]} ->
                type = Keyword.get(meta, :declared_type)
                loc = location(node)

                if type,
                  do: {:variable, [scope: :local, type: type] ++ loc, vname},
                  else: {:variable, [scope: :local] ++ loc, vname}

              other ->
                other
            end

          {:ok, {:loop, [loop_type: :for_each] ++ location(node), [iterator, range, body]}}

        _ ->
          {:ok, {:language_specific, [language: :cpp, hint: :for_range] ++ location(node), node}}
      end
    end
  end

  defp transform_node(%{"kind" => "SwitchStmt"} = node) do
    children = Map.get(node, "children", [])
    {subject_node, arm_nodes} = List.pop_at(children, 0)

    arm_nodes =
      case arm_nodes do
        [%{"kind" => "Block", "children" => block_children}] -> block_children
        other -> other
      end

    with {:ok, subject} <- transform_optional(subject_node),
         {:ok, arms} <- transform_list(arm_nodes) do
      arms =
        Enum.flat_map(arms, fn
          {:block, _, inner_arms} -> inner_arms
          arm -> [arm]
        end)

      {:ok, {:pattern_match, location(node), [subject | arms]}}
    end
  end

  defp transform_node(%{"kind" => "CaseStmt"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      {pattern, body} =
        case nodes do
          [pattern | rest] -> {pattern, rest}
          [] -> {{:literal, [subtype: :integer], 0}, []}
        end

      {:ok, {:match_arm, [pattern: pattern] ++ location(node), body}}
    end
  end

  defp transform_node(%{"kind" => "DefaultStmt"} = node) do
    with {:ok, body} <- transform_children(node) do
      {:ok, {:match_arm, [pattern: :_] ++ location(node), body}}
    end
  end

  # ----- Exceptions -----

  defp transform_node(%{"kind" => "TryStmt"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      {block, catches} =
        case nodes do
          [block | rest] -> {block, rest}
          [] -> {{:block, [], []}, []}
        end

      {:ok, {:exception_handling, location(node), [block, catches, nil]}}
    end
  end

  defp transform_node(%{"kind" => "CatchClause"} = node) do
    children = Map.get(node, "children", [])

    with {:ok, nodes} <- transform_list(children) do
      {param, block} =
        case nodes do
          [param, block] -> {param, block}
          [block] -> {{:wildcard, [], nil}, block}
          [] -> {{:wildcard, [], nil}, {:block, [], []}}
        end

      {:ok, {:match_arm, [clause_type: :catch, pattern: param] ++ location(node), [block]}}
    end
  end

  defp transform_node(%{"kind" => "ThrowExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:throw, [kind: :throw] ++ location(node), children}}
    end
  end

  # ----- Functions and parameters -----

  defp transform_node(%{"kind" => "FunctionDef"} = node) do
    {template_params, params, body} = split_params(node)

    with {:ok, param_nodes} <- transform_params(params),
         {:ok, body_nodes} <- transform_list(body) do
      name = Map.get(node, "name", "anonymous")
      is_template = Map.get(node, "template", false) or template_params != []

      tpl_names =
        Enum.map(template_params, fn tp -> Map.get(tp, "name", "T") end)

      meta = [
        name: name,
        params: param_nodes,
        visibility: :public,
        arity: length(param_nodes),
        return_type: type_name(Map.get(node, "type_node")),
        language: :cpp
      ]

      meta = if is_template, do: Keyword.put(meta, :template_params, tpl_names), else: meta

      meta =
        if Map.get(node, "virtual"), do: Keyword.put(meta, :virtual, true), else: meta

      meta =
        if Map.get(node, "pure_virtual"), do: Keyword.put(meta, :pure_virtual, true), else: meta

      is_const = Map.get(node, "const", false)
      meta = if is_const, do: Keyword.put(meta, :const, true), else: meta

      if Map.get(node, "constructor") do
        {:ok,
         {:function_def, Keyword.put(meta, :constructor, true) ++ location(node), body_nodes}}
      else
        {:ok, {:function_def, meta ++ location(node), body_nodes}}
      end
    end
  end

  defp transform_node(%{"kind" => "Param"} = node) do
    name = Map.get(node, "name", "_")
    type_node = Map.get(node, "type_node")

    with {:ok, type_ast} <- transform_optional(type_node) do
      meta = [type: type_ast, type_name: type_name(type_node)]
      {:ok, {:param, meta ++ location(node), name}}
    end
  end

  # ----- Containers -----

  defp transform_node(%{"kind" => "UnionDef"} = node) do
    with {:ok, body} <- transform_children(node) do
      meta = [
        container_type: :union,
        name: Map.get(node, "name", "anonymous"),
        language: :cpp
      ]

      {:ok, {:container, meta ++ location(node), body}}
    end
  end

  defp transform_node(%{"kind" => "ClassTemplateDef", "partial_specialization" => true} = node) do
    {:ok,
     {:language_specific,
      [language: :cpp, hint: :partial_specialization, name: Map.get(node, "name", "")] ++
        location(node), strip_spans(node)}}
  end

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["ClassDef", "ClassTemplateDef", "StructDef", "EnumDef", "NamespaceDef"] do
    children = Map.get(node, "children", [])

    {tpl_params, non_tpl} =
      Enum.split_while(children, fn c ->
        Map.get(c, "kind") in ["TemplateTypeParam", "NonTypeTemplateParam"]
      end)

    with {:ok, body} <- transform_list(non_tpl) do
      meta = [
        container_type: container_type(kind),
        name: Map.get(node, "name", "anonymous"),
        language: :cpp
      ]

      meta =
        if tpl_params != [] do
          tpl_names = Enum.map(tpl_params, fn tp -> Map.get(tp, "name", "T") end)
          Keyword.put(meta, :template_params, tpl_names)
        else
          meta
        end

      meta =
        if Map.get(node, "scoped"), do: Keyword.put(meta, :scoped, true), else: meta

      meta =
        case Map.get(node, "underlying_type") do
          nil -> meta
          utype -> Keyword.put(meta, :underlying_type, utype)
        end

      {:ok, {:container, meta ++ location(node), body}}
    end
  end

  defp transform_node(%{"kind" => "EnumConstant"} = node) do
    name = Map.get(node, "name", "")
    value = Map.get(node, "value")

    {:ok,
     {:assignment, [declaration: true, enum_member: true] ++ location(node),
      [{:variable, [scope: :local], name}, {:literal, [subtype: :integer], value}]}}
  end

  defp transform_node(%{"kind" => "AccessSpec"} = node) do
    access = Map.get(node, "access", "public")

    {:ok,
     {:language_specific,
      [language: :cpp, hint: :access_specifier, access: String.to_atom(access)] ++ location(node),
      []}}
  end

  defp transform_node(%{"kind" => "BaseSpec"} = node) do
    name = Map.get(node, "name", "")
    access = Map.get(node, "access", "public")

    {:ok,
     {:language_specific,
      [language: :cpp, hint: :base_class, name: name, access: String.to_atom(access)] ++
        location(node), strip_spans(node)}}
  end

  # ----- Imports -----

  defp transform_node(%{"kind" => "IncludeDirective"} = node) do
    source = Map.get(node, "name", "")
    system = Map.get(node, "system", false)
    meta = [source: source, import_type: :include, language: :cpp, system: system]
    {:ok, {:import, meta ++ location(node), []}}
  end

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["UsingDecl", "UsingDirective"] do
    source = Map.get(node, "name", "")
    meta = [source: source, import_type: :use, language: :cpp]
    {:ok, {:import, meta ++ location(node), []}}
  end

  # ----- Lambdas -----

  defp transform_node(%{"kind" => "LambdaExpr"} = node) do
    children = Map.get(node, "children", [])
    {captures, params, body} = split_lambda_parts(children)

    with {:ok, capture_nodes} <- transform_captures(captures),
         {:ok, param_nodes} <- transform_params(params),
         {:ok, body_nodes} <- transform_list(body) do
      meta = [params: param_nodes] ++ location(node)
      meta = if capture_nodes != [], do: Keyword.put(meta, :captures, capture_nodes), else: meta
      {:ok, {:lambda, meta, body_nodes}}
    end
  end

  # ----- Casts -----

  defp transform_node(%{"kind" => kind} = node)
       when kind in [
              "CastExpr",
              "StaticCastExpr",
              "DynamicCastExpr",
              "ReinterpretCastExpr",
              "ConstCastExpr",
              "FunctionalCastExpr"
            ] do
    with {:ok, children} <- transform_children(node) do
      cast_type = kind |> String.replace("Expr", "") |> Macro.underscore() |> String.to_atom()

      {:ok,
       {:language_specific, [language: :cpp, hint: :cast, cast_type: cast_type] ++ location(node),
        children}}
    end
  end

  # ----- New/Delete -----

  defp transform_node(%{"kind" => "NewExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:function_call, [name: "new", language: :cpp] ++ location(node), children}}
    end
  end

  defp transform_node(%{"kind" => "DeleteExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:function_call, [name: "delete", language: :cpp] ++ location(node), children}}
    end
  end

  # ----- Init list -----

  defp transform_node(%{"kind" => "InitListExpr"} = node) do
    with {:ok, children} <- transform_children(node) do
      {:ok, {:list, [collection_kind: :init_list, language: :cpp] ++ location(node), children}}
    end
  end

  # ----- Type aliases -----

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["TypeAlias", "TypedefDecl"] do
    name = Map.get(node, "name", "")

    {:ok,
     {:language_specific, [language: :cpp, hint: :type_alias, name: name] ++ location(node), node}}
  end

  # ----- Templates -----

  defp transform_node(%{"kind" => kind} = node)
       when kind in ["TemplateTypeParam", "NonTypeTemplateParam"] do
    {:ok, {:language_specific, [language: :cpp, hint: :template_param] ++ location(node), node}}
  end

  # ----- UnexposedExpr (implicit casts, etc.) -----

  defp transform_node(%{"kind" => "UnexposedExpr"} = node) do
    children = Map.get(node, "children", [])

    case children do
      [single] -> transform_node(single)
      _ -> transform_children_as_block(node)
    end
  end

  # ----- Static assert -----

  defp transform_node(%{"kind" => "StaticAssert"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :static_assert] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Friend declarations -----

  defp transform_node(%{"kind" => "FriendDecl"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :friend] ++ location(node), strip_spans(node)}}
  end

  # ----- Linkage spec (extern "C") -----

  defp transform_node(%{"kind" => "LinkageSpec"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :linkage_spec] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Concept declarations (C++20) -----

  defp transform_node(%{"kind" => "ConceptDecl"} = node) do
    name = Map.get(node, "name", "")

    {:ok,
     {:language_specific, [language: :cpp, hint: :concept, name: name] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Requires expressions (C++20) -----

  defp transform_node(%{"kind" => "RequiresExpr"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :requires_expr] ++ location(node),
      strip_spans(node)}}
  end

  # ----- sizeof/alignof/noexcept expression -----

  defp transform_node(%{"kind" => "SizeofExpr"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :sizeof_expr] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Pack expansion (variadic template) -----

  defp transform_node(%{"kind" => "PackExpansionExpr"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :pack_expansion] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Asm statement -----

  defp transform_node(%{"kind" => "AsmStmt"} = node) do
    {:ok, {:language_specific, [language: :cpp, hint: :asm] ++ location(node), strip_spans(node)}}
  end

  # ----- Type alias template -----

  defp transform_node(%{"kind" => "TypeAliasTemplate"} = node) do
    name = Map.get(node, "name", "")

    {:ok,
     {:language_specific,
      [language: :cpp, hint: :type_alias_template, name: name] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Template template parameter -----

  defp transform_node(%{"kind" => "TemplateTemplateParam"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :template_template_param] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Attribute -----

  defp transform_node(%{"kind" => "Attribute"} = node) do
    text = Map.get(node, "text", "")

    {:ok,
     {:language_specific, [language: :cpp, hint: :attribute, text: text] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Member ref (designated initializer) -----

  defp transform_node(%{"kind" => "MemberRef"} = node) do
    name = Map.get(node, "name", "")

    {:ok,
     {:language_specific, [language: :cpp, hint: :member_ref, name: name] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Overloaded decl ref -----

  defp transform_node(%{"kind" => "OverloadedDeclRef"} = node) do
    name = Map.get(node, "name", "")
    {:ok, {:variable, [scope: :local] ++ location(node), name}}
  end

  # ----- Unexposed declarations (structured bindings, using enum, etc.) -----

  defp transform_node(%{"kind" => "UnexposedDecl"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :unexposed_decl] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Unsupported / fallback -----

  defp transform_node(%{"kind" => "MacroExpansion"}) do
    :skip
  end

  defp transform_node(%{"kind" => "MacroDefinition"}) do
    :skip
  end

  defp transform_node(%{"kind" => "Unsupported", "native_kind" => "macro expansion"}) do
    :skip
  end

  defp transform_node(%{"kind" => "Unsupported"} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: :unsupported] ++ location(node),
      strip_spans(node)}}
  end

  defp transform_node(%{"kind" => kind} = node) do
    {:ok,
     {:language_specific, [language: :cpp, hint: hint_for(kind)] ++ location(node),
      strip_spans(node)}}
  end

  # ----- Helpers -----

  defp transform_children(node) do
    node
    |> Map.get("children", [])
    |> transform_list()
  end

  defp transform_children_as_block(node) do
    with {:ok, statements} <- transform_children(node) do
      {:ok, {:block, location(node), statements}}
    end
  end

  defp transform_list(children) when is_list(children) do
    reduce_ok(children, &transform_node/1)
  end

  defp transform_list(_), do: {:ok, []}

  defp transform_two_children(node) do
    case transform_children(node) do
      {:ok, [_, _] = pair} -> {:ok, pair}
      {:ok, other} -> {:error, "expected two children, got #{length(other)}"}
      error -> error
    end
  end

  defp transform_optional(nil), do: {:ok, nil}
  defp transform_optional(node), do: transform_node(node)

  defp transform_params(params) do
    reduce_ok(params, &transform_param/1)
  end

  defp transform_param(%{"kind" => "Param"} = node) do
    name = Map.get(node, "name", "_")
    type_node = Map.get(node, "type_node")

    with {:ok, type_ast} <- transform_optional(type_node) do
      meta = [type: type_ast, type_name: type_name(type_node)]
      {:ok, {:param, meta ++ location(node), name}}
    end
  end

  defp transform_param(node), do: transform_node(node)

  defp split_params(node) do
    children = Map.get(node, "children", [])

    {preamble, rest} =
      Enum.split_while(children, fn c ->
        Map.get(c, "kind") in [
          "TemplateTypeParam",
          "NonTypeTemplateParam",
          "TypeRef",
          "TemplateRef",
          "NamespaceRef"
        ]
      end)

    split_at =
      Enum.find_index(rest, &(Map.get(&1, "kind") != "Param")) || length(rest)

    {params, body} = Enum.split(rest, split_at)

    template_params =
      Enum.filter(
        preamble,
        &(Map.get(&1, "kind") in ["TemplateTypeParam", "NonTypeTemplateParam"])
      )

    {template_params, params, body}
  end

  defp split_lambda_parts(children) do
    {captures, rest} =
      Enum.split_while(children, fn child ->
        kind = Map.get(child, "kind", "")
        native_kind = Map.get(child, "native_kind", "")

        (kind == "Unsupported" and native_kind == "VariableRef") or
          (kind == "Identifier" and
             Enum.any?(children, fn c ->
               Map.get(c, "kind") == "Unsupported" and
                 Map.get(c, "native_kind") == "VariableRef" and
                 Map.get(c, "name") == Map.get(child, "name")
             end) and Map.get(child, "kind") != "Param")
      end)

    # Filter out duplicate Identifier refs that shadow the VariableRef captures
    capture_names =
      captures
      |> Enum.filter(&(Map.get(&1, "kind") == "Unsupported"))
      |> Enum.map(&Map.get(&1, "name"))

    captures =
      Enum.filter(captures, fn child ->
        Map.get(child, "kind") == "Unsupported" and Map.get(child, "native_kind") == "VariableRef"
      end)

    # Remove Identifier duplicates of captures from rest
    rest =
      Enum.reject(rest, fn child ->
        Map.get(child, "kind") == "Identifier" and Map.get(child, "name") in capture_names
      end)

    {params, body} =
      Enum.split_while(rest, &(Map.get(&1, "kind") == "Param"))

    {captures, params, body}
  end

  defp transform_captures(captures) do
    reduce_ok(captures, fn cap ->
      name = Map.get(cap, "name", "")
      by_ref = Map.get(cap, "by_ref", false)
      {:ok, {:variable, [scope: :local, capture: true, by_ref: by_ref], name}}
    end)
  end

  defp reduce_ok(items, fun) when is_list(items) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, value} -> {:cont, {:ok, [value | acc]}}
        :skip -> {:cont, {:ok, acc}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp extract_name({:variable, _, name}) when is_binary(name), do: name
  defp extract_name({:attribute_access, meta, _}), do: Keyword.get(meta, :attribute, "call")
  defp extract_name(_), do: "call"

  defp extract_receiver_name(%{"name" => name}) when is_binary(name) and name != "operator()",
    do: name

  defp extract_receiver_name(%{"children" => [%{"name" => name}]}) when is_binary(name),
    do: name

  defp extract_receiver_name(_), do: "call"

  defp type_name(%{"name" => name}) when is_binary(name), do: name
  defp type_name(_), do: nil

  defp type_meta(%{"type_node" => %{"name" => name}}) when is_binary(name),
    do: [declared_type: name]

  defp type_meta(_), do: []

  defp container_type("ClassDef"), do: :class
  defp container_type("ClassTemplateDef"), do: :class
  defp container_type("StructDef"), do: :struct
  defp container_type("UnionDef"), do: :union
  defp container_type("EnumDef"), do: :enum
  defp container_type("NamespaceDef"), do: :module
  defp container_type(_), do: :class

  defp hint_for(kind), do: kind |> Macro.underscore() |> String.to_atom()

  defp unwrap_single_block({:block, _meta, [single]}), do: single
  defp unwrap_single_block(other), do: other

  defp strip_spans(map) when is_map(map) do
    map
    |> Map.delete("span")
    |> Map.new(fn
      {k, v} when is_map(v) -> {k, strip_spans(v)}
      {k, v} when is_list(v) -> {k, Enum.map(v, &strip_spans_val/1)}
      pair -> pair
    end)
  end

  defp strip_spans_val(v) when is_map(v), do: strip_spans(v)
  defp strip_spans_val(v), do: v

  defp location(%{"span" => %{"line" => line, "col" => col}})
       when is_integer(line) and line > 0 do
    [line: line, col: col]
  end

  defp location(_), do: []

  @doc false
  def layer(node), do: AST.layer(node)
end
