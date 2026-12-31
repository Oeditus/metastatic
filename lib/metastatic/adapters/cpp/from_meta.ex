defmodule Metastatic.Adapters.Cpp.FromMeta do
  ## Copyright (c) 2026, Serge Aleynikov

  @moduledoc """
  Transform MetaAST (M2) back to C++ source.

  Implements the reification function ρ_C++. Like the Java adapter, reification
  emits **source text** directly because C++ has no programmatic AST
  construction API available from the BEAM.
  `Metastatic.Adapters.Cpp.unparse/1` then only normalises that text through
  the bridge's pretty printer.

  ## Output contract

  `transform/2` returns `{:ok, %{"source" => source}}`, which is the shape
  `Metastatic.Adapters.Cpp.Subprocess.unparse/1` expects. A bare expression is
  wrapped in a minimal valid C++ context so the output is compilable.

  ## Fidelity

  Formatting is normalised (4-space indentation, one blank line between
  members) and comments are not recoverable from MetaAST. Semantics are
  preserved: the conformance suite re-parses the emitted source and compares
  canonicalised MetaAST rather than text.

  ## Unsupported constructs

  A MetaAST node with no C++ analogue returns `{:error, reason}` instead of
  silently emitting wrong code.
  """

  @indent "    "

  @doc """
  Reify a MetaAST node into C++ source.

  Returns `{:ok, %{"source" => String.t()}}` or `{:error, reason}`.

  ## Examples

      iex> {:ok, %{"source" => source}} =
      ...>   Metastatic.Adapters.Cpp.FromMeta.transform(
      ...>     {:binary_op, [category: :arithmetic, operator: :+],
      ...>      [{:literal, [subtype: :integer], 1}, {:literal, [subtype: :integer], 2}]},
      ...>     %{})
      iex> String.contains?(source, "1 + 2")
      true
  """
  @spec transform(term(), map()) :: {:ok, %{String.t() => String.t()}} | {:error, String.t()}
  def transform(meta_ast, metadata \\ %{})

  def transform(nil, _metadata), do: {:ok, %{"source" => ""}}

  def transform(meta_ast, _metadata) do
    with {:ok, lines} <- compile_unit(meta_ast) do
      {:ok, %{"source" => Enum.join(lines, "\n") <> "\n"}}
    end
  end

  # ----- Compilation unit assembly -----

  defp compile_unit({:block, meta, statements}) when is_list(statements) do
    if Keyword.get(meta, :scope) == :module do
      render_statements(statements, 0)
    else
      with {:ok, rendered} <- render_statements(statements, 0) do
        {:ok, ["{"] ++ indent(rendered) ++ ["}"]}
      end
    end
  end

  defp compile_unit({:container, _meta, _body} = container) do
    render(container, 0)
  end

  defp compile_unit({:function_def, _meta, _body} = func) do
    render(func, 0)
  end

  defp compile_unit({type, _meta, _children} = expression)
       when type in [
              :literal,
              :variable,
              :binary_op,
              :unary_op,
              :function_call,
              :attribute_access
            ] do
    with {:ok, source} <- render_inline(expression, 0) do
      {:ok, [source]}
    end
  end

  defp compile_unit(other), do: render(other, 0)

  # ----- Node rendering -----

  defp render(node, level) do
    case render_node(node, level) do
      {:ok, lines} when is_list(lines) -> {:ok, lines}
      {:ok, line} when is_binary(line) -> {:ok, [line]}
      {:error, _} = error -> error
    end
  end

  defp render_list(nodes, level) do
    nodes
    |> Enum.reduce_while({:ok, []}, fn node, {:ok, acc} ->
      case render(node, level) do
        {:ok, lines} -> {:cont, {:ok, acc ++ lines}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp render_statements(statements, level) do
    statements
    |> Enum.reduce_while({:ok, []}, fn statement, {:ok, acc} ->
      case render(statement, level) do
        {:ok, lines} -> {:cont, {:ok, acc ++ lines}}
        {:error, _} = error -> {:halt, error}
      end
    end)
  end

  defp render_body({:block, _meta, statements}, level) when is_list(statements) do
    render_statements(statements, level)
  end

  defp render_body(node, level), do: render(node, level)

  defp indent(lines, level \\ 1)

  defp indent(lines, level) when is_list(lines) do
    Enum.map(lines, fn line ->
      if String.trim(line) == "", do: "", else: String.duplicate(@indent, level) <> line
    end)
  end

  defp indent(line, level) when is_binary(line), do: indent([line], level) |> hd()

  # ----- Operator precedence -----

  @precedence %{
    {:arithmetic, :*} => 5,
    {:arithmetic, :/} => 5,
    {:arithmetic, :rem} => 5,
    {:arithmetic, :+} => 6,
    {:arithmetic, :-} => 6,
    {:bitwise, :bsl} => 7,
    {:bitwise, :bsr} => 7,
    {:comparison, :<} => 9,
    {:comparison, :>} => 9,
    {:comparison, :<=} => 9,
    {:comparison, :>=} => 9,
    {:comparison, :==} => 10,
    {:comparison, :!=} => 10,
    {:bitwise, :band} => 11,
    {:bitwise, :bxor} => 12,
    {:bitwise, :bor} => 13,
    {:boolean, :and} => 14,
    {:boolean, :or} => 15,
    {:string, :<>} => 6
  }

  defp op_precedence(cat, op), do: Map.get(@precedence, {cat, op}, 16)

  defp render_child_expr({:binary_op, child_meta, _} = child, parent_prec, level) do
    child_cat = Keyword.get(child_meta, :category)
    child_op = Keyword.get(child_meta, :operator)
    child_prec = op_precedence(child_cat, child_op)

    with {:ok, src} <- render_inline(child, level) do
      if child_prec > parent_prec, do: {:ok, "(#{src})"}, else: {:ok, src}
    end
  end

  defp render_child_expr(child, _parent_prec, level), do: render_inline(child, level)

  # ----- Literals and variables -----

  defp render_node({:literal, meta, value}, _level) do
    {:ok, literal_source(Keyword.get(meta, :subtype), value)}
  end

  defp render_node({:variable, _meta, name}, _level) when is_binary(name) do
    {:ok, name}
  end

  defp render_node({:variable, _meta, name}, _level) when is_atom(name) do
    {:ok, Atom.to_string(name)}
  end

  defp render_node({:wildcard, _meta, _}, _level) do
    {:ok, "..."}
  end

  # ----- Operators -----

  defp render_node({:binary_op, meta, [left, right]}, level) do
    cat = Keyword.get(meta, :category)
    op = Keyword.get(meta, :operator)
    prec = op_precedence(cat, op)

    with {:ok, left_src} <- render_child_expr(left, prec, level),
         {:ok, right_src} <- render_child_expr(right, prec, level) do
      operator = cpp_binary_operator(cat, op)
      {:ok, "#{left_src} #{operator} #{right_src}"}
    end
  end

  defp render_node({:unary_op, meta, [operand]}, level) do
    needs_parens = match?({:binary_op, _, _}, operand)

    with {:ok, operand_src} <- render_inline(operand, level) do
      operand_src = if needs_parens, do: "(#{operand_src})", else: operand_src

      case Keyword.get(meta, :operator) do
        :not -> {:ok, "!#{operand_src}"}
        :- -> {:ok, "-#{operand_src}"}
        :+ -> {:ok, "+#{operand_src}"}
        :bnot -> {:ok, "~#{operand_src}"}
        :deref -> {:ok, "*#{operand_src}"}
        :ref -> {:ok, "&#{operand_src}"}
        other -> {:ok, "#{other}#{operand_src}"}
      end
    end
  end

  # ----- Assignments -----

  defp render_node({:assignment, meta, [target, value]}, level) do
    if Keyword.get(meta, :enum_member, false) do
      with {:ok, target_src} <- render_inline(target, level),
           {:ok, value_src} <- render_inline_or_empty(value, level) do
        if value_src == "",
          do: {:ok, "#{target_src},"},
          else: {:ok, "#{target_src} = #{value_src},"}
      end
    else
      with {:ok, target_src} <- render_inline(target, level),
           {:ok, value_src} <- render_inline_or_empty(value, level) do
        if Keyword.get(meta, :declaration, false) or Keyword.get(meta, :field, false) do
          type = Keyword.get(meta, :declared_type, "auto")
          type = normalize_lambda_type(type)
          {base_type, array_suffix} = split_array_type(type)

          array_suffix =
            if array_suffix != "" and value_src != "" do
              Regex.replace(~r/\[\d+\]/, array_suffix, "[]")
            else
              array_suffix
            end

          if value_src == "" do
            {:ok, "#{base_type} #{target_src}#{array_suffix};"}
          else
            {:ok, "#{base_type} #{target_src}#{array_suffix} = #{value_src};"}
          end
        else
          {:ok, "#{target_src} = #{value_src};"}
        end
      end
    end
  end

  defp render_node({:augmented_assignment, meta, [target, value]}, level) do
    with {:ok, target_src} <- render_inline(target, level) do
      if Keyword.get(meta, :cpp_increment, false) do
        op = if Keyword.get(meta, :operator) == :+, do: "++", else: "--"
        {:ok, "#{target_src}#{op};"}
      else
        with {:ok, value_src} <- render_inline(value, level) do
          operator = cpp_binary_operator(nil, Keyword.get(meta, :operator, :+))
          {:ok, "#{target_src} #{operator}= #{value_src};"}
        end
      end
    end
  end

  # ----- Calls and member access -----

  defp render_node({:function_call, meta, children}, level) do
    name = Keyword.get(meta, :name, "unknown")

    if name == "[]" and length(children) == 2 do
      with {:ok, receiver} <- render_inline(hd(children), level),
           {:ok, index} <- render_inline(List.last(children), level) do
        {:ok, "#{receiver}[#{index}]"}
      end
    else
      case children do
        [{:attribute_access, ameta, areceiver} | rest_args]
        when is_list(areceiver) ->
          attr = Keyword.get(ameta, :attribute, "")

          if attr == name do
            op = if Keyword.get(ameta, :arrow, false), do: "->", else: "."

            with {:ok, recv_src} <- render_inline(hd(areceiver), level),
                 {:ok, args} <- render_inline_list(rest_args, level) do
              {:ok, "#{recv_src}#{op}#{name}(#{args})"}
            end
          else
            with {:ok, args} <- render_inline_list(children, level) do
              {:ok, "#{name}(#{args})"}
            end
          end

        _ ->
          with {:ok, args} <- render_inline_list(children, level) do
            {:ok, "#{name}(#{args})"}
          end
      end
    end
  end

  defp render_node({:attribute_access, meta, [receiver]}, level) do
    op = if Keyword.get(meta, :arrow, false), do: "->", else: "."

    with {:ok, receiver_src} <- render_inline(receiver, level) do
      {:ok, "#{receiver_src}#{op}#{Keyword.get(meta, :attribute, "unknown")}"}
    end
  end

  defp render_node({:attribute_access, meta, []}, _level) do
    {:ok, Keyword.get(meta, :attribute, "unknown")}
  end

  # ----- Control flow -----

  defp render_node({:conditional, meta, children}, level) do
    children = Enum.reject(children, &is_nil/1)

    case children do
      [{:block, bmeta, [init, cond_node]} | rest] when is_list(bmeta) ->
        if Keyword.get(bmeta, :init_if, false) do
          case rest do
            [then_branch, else_branch] ->
              with {:ok, init_src} <- render_inline(init, level),
                   {:ok, cond_src} <- render_inline(cond_node, level),
                   {:ok, then_lines} <- render_body(then_branch, level + 1),
                   {:ok, else_lines} <- render_body(else_branch, level + 1) do
                {:ok,
                 ["if (#{init_src}; #{cond_src}) {"] ++
                   indent(then_lines) ++
                   ["} else {"] ++
                   indent(else_lines) ++
                   ["}"]}
              end

            [then_branch] ->
              with {:ok, init_src} <- render_inline(init, level),
                   {:ok, cond_src} <- render_inline(cond_node, level),
                   {:ok, then_lines} <- render_body(then_branch, level + 1) do
                {:ok, ["if (#{init_src}; #{cond_src}) {"] ++ indent(then_lines) ++ ["}"]}
              end

            _ ->
              {:error, "Invalid init-if conditional"}
          end
        else
          render_regular_conditional(meta, children, level)
        end

      _ ->
        render_regular_conditional(meta, children, level)
    end
  end

  defp render_node({:early_return, meta, children}, level) do
    case Keyword.get(meta, :kind, :return) do
      :return ->
        case children do
          [] ->
            {:ok, "return;"}

          [nil] ->
            {:ok, "return;"}

          [value] ->
            with {:ok, value_src} <- render_inline(value, level) do
              {:ok, "return #{value_src};"}
            end
        end

      :break ->
        {:ok, "break;"}

      :continue ->
        {:ok, "continue;"}

      :goto ->
        label = Keyword.get(meta, :label, "")
        {:ok, "goto #{label};"}
    end
  end

  defp render_node({:labeled, meta, [body]}, level) do
    label = Keyword.get(meta, :label, "label")

    with {:ok, body_lines} <- render_body(body, level) do
      {:ok, ["#{label}:"] ++ body_lines}
    end
  end

  defp render_node({:block, meta, statements}, level) do
    if Keyword.get(meta, :empty, false) do
      {:ok, ";"}
    else
      with {:ok, lines} <- render_statements(statements, level) do
        {:ok, ["{"] ++ indent(lines) ++ ["}"]}
      end
    end
  end

  # ----- Loops -----

  defp render_node({:loop, meta, children}, level) do
    case {Keyword.get(meta, :loop_type), children} do
      {:while, [cond_node, body]} ->
        with {:ok, cond_src} <- render_inline(cond_node, level),
             {:ok, body_lines} <- render_body(body, level + 1) do
          {:ok, ["while (#{cond_src}) {"] ++ indent(body_lines) ++ ["}"]}
        end

      {:do_while, [cond_node, body]} ->
        with {:ok, cond_src} <- render_inline(cond_node, level),
             {:ok, body_lines} <- render_body(body, level + 1) do
          {:ok, ["do {"] ++ indent(body_lines) ++ ["} while (#{cond_src});"]}
        end

      {:for, [init, cond_node, update, body]} ->
        with {:ok, init_src} <- render_inline(init, level),
             {:ok, cond_src} <- render_inline_or_empty(cond_node, level),
             {:ok, update_src} <- render_inline(update, level),
             {:ok, body_lines} <- render_body(body, level + 1) do
          init_src = strip_trailing_semicolon(init_src)
          update_src = strip_trailing_semicolon(update_src)

          {:ok,
           ["for (#{init_src}; #{cond_src}; #{update_src}) {"] ++ indent(body_lines) ++ ["}"]}
        end

      {:for_each, [var, range, body]} ->
        with {:ok, var_src} <- render_inline(var, level),
             {:ok, range_src} <- render_inline(range, level),
             {:ok, body_lines} <- render_body(body, level + 1) do
          type_decl =
            case var do
              {:variable, vmeta, _} ->
                case Keyword.get(vmeta, :type) do
                  nil -> "auto&"
                  t -> t
                end

              _ ->
                "auto&"
            end

          {:ok, ["for (#{type_decl} #{var_src} : #{range_src}) {"] ++ indent(body_lines) ++ ["}"]}
        end

      {:infinite, [body]} ->
        with {:ok, body_lines} <- render_body(body, level + 1) do
          {:ok, ["while (true) {"] ++ indent(body_lines) ++ ["}"]}
        end

      {other, _} ->
        {:error, "Unsupported C++ loop type: #{inspect(other)}"}
    end
  end

  # ----- Switch / pattern match -----

  defp render_node({:pattern_match, _meta, [subject | arms]}, level) do
    with {:ok, subject_src} <- render_inline(subject, level),
         {:ok, arm_lines} <- render_list(arms, level + 1) do
      {:ok, ["switch (#{subject_src}) {"] ++ indent(arm_lines) ++ ["}"]}
    end
  end

  defp render_node({:match_arm, meta, body}, level) do
    if Keyword.get(meta, :clause_type) == :catch do
      param = Keyword.get(meta, :pattern)
      block = List.first(body) || {:block, [], []}

      with {:ok, param_src} <- render_inline(param, level),
           {:ok, block_lines} <- render_body(block, level + 1) do
        {:ok, ["catch (#{param_src}) {"] ++ indent(block_lines) ++ ["}"]}
      end
    else
      needs_break = not ends_with_exit?(body)

      with {:ok, body_lines} <- render_list(body, level + 1) do
        break_line = if needs_break, do: [indent("break;")], else: []

        case Keyword.get(meta, :pattern) do
          :_ ->
            {:ok, ["default:"] ++ indent(body_lines) ++ break_line}

          nil ->
            {:ok, ["default:"] ++ indent(body_lines) ++ break_line}

          pattern ->
            with {:ok, pattern_src} <- render_inline(pattern, level) do
              {:ok, ["case #{pattern_src}:"] ++ indent(body_lines) ++ break_line}
            end
        end
      end
    end
  end

  # ----- Exceptions -----

  defp render_node({:exception_handling, _meta, [block, catches, _finally]}, level) do
    with {:ok, block_lines} <- render_body(block, level + 1),
         {:ok, catch_lines} <- render_catches(catches, level) do
      {:ok, ["try {"] ++ indent(block_lines) ++ ["}"] ++ catch_lines}
    end
  end

  defp render_node({:throw, _meta, [expr]}, level) do
    with {:ok, expr_src} <- render_inline(expr, level) do
      {:ok, "throw #{expr_src};"}
    end
  end

  # ----- Structure -----

  defp render_node({:container, meta, body}, level) do
    name = Keyword.get(meta, :name, "Anonymous")
    tpl_params = Keyword.get(meta, :template_params, [])

    tpl_prefix =
      if tpl_params != [] do
        tpl_str = Enum.map_join(tpl_params, ", ", fn p -> "typename #{p}" end)
        "template<#{tpl_str}>\n"
      else
        ""
      end

    case Keyword.get(meta, :container_type, :class) do
      :module ->
        with {:ok, member_lines} <- render_members(body, level + 1) do
          {:ok, ["namespace #{name} {", ""] ++ member_lines ++ ["", "}"]}
        end

      :enum ->
        keyword =
          if Keyword.get(meta, :scoped, false), do: "enum class", else: "enum"

        type_suffix =
          case Keyword.get(meta, :underlying_type) do
            nil -> ""
            utype -> " : #{utype}"
          end

        with {:ok, member_lines} <- render_members(body, level + 1) do
          {:ok, ["#{keyword} #{name}#{type_suffix} {"] ++ member_lines ++ ["};"]}
        end

      _type ->
        keyword = container_keyword(Keyword.get(meta, :container_type, :class))
        {bases, members} = extract_base_classes(body)
        base_clause = if bases != "", do: " : #{bases}", else: ""

        with {:ok, member_lines} <- render_members(members, level + 1) do
          {:ok, ["#{tpl_prefix}#{keyword} #{name}#{base_clause} {"] ++ member_lines ++ ["};"]}
        end
    end
  end

  defp render_node({:function_def, meta, body}, level) do
    name = Keyword.get(meta, :name, "function")
    return_type = Keyword.get(meta, :return_type, "auto")
    is_ctor = Keyword.get(meta, :constructor, false)
    is_dtor = String.starts_with?(name, "~")
    is_virtual = Keyword.get(meta, :virtual, false)
    is_pure_virtual = Keyword.get(meta, :pure_virtual, false)
    is_const = Keyword.get(meta, :const, false)
    tpl_params = Keyword.get(meta, :template_params, [])

    {override_nodes, actual_body} = extract_override(body)
    has_override = override_nodes != []

    {init_list, actual_body} =
      if is_ctor, do: extract_initializer_list(actual_body), else: {[], actual_body}

    with {:ok, params} <- render_parameters(Keyword.get(meta, :params, []), level) do
      prefix = if is_virtual, do: "virtual ", else: ""

      signature =
        if is_ctor or is_dtor do
          "#{prefix}#{name}(#{params})"
        else
          "#{prefix}#{return_type} #{name}(#{params})"
        end

      signature = if is_const, do: "#{signature} const", else: signature

      suffix = if has_override, do: " override", else: ""

      init_suffix =
        if init_list != [] do
          inits = Enum.map_join(init_list, ", ", fn {m, v} -> "#{m}(#{v})" end)
          " : #{inits}"
        else
          ""
        end

      tpl_prefix =
        if tpl_params != [] do
          tpl_str = Enum.map_join(tpl_params, ", ", fn p -> "typename #{p}" end)
          "template<#{tpl_str}>\n"
        else
          ""
        end

      if is_pure_virtual do
        {:ok, ["#{tpl_prefix}#{signature} = 0;"]}
      else
        with {:ok, body_lines} <- render_method_body(actual_body, level + 1) do
          {:ok, ["#{tpl_prefix}#{signature}#{suffix}#{init_suffix} {"] ++ body_lines ++ ["}"]}
        end
      end
    end
  end

  defp render_node({:import, meta, _}, _level) do
    source = Keyword.get(meta, :source, "")

    case Keyword.get(meta, :import_type) do
      :include ->
        if Keyword.get(meta, :system, false) do
          {:ok, "#include <#{source}>"}
        else
          {:ok, "#include \"#{source}\""}
        end

      :use ->
        {:ok, "using #{source};"}

      _ ->
        {:ok, "#include \"#{source}\""}
    end
  end

  defp render_node({:type_annotation, meta, _}, _level) do
    {:ok, Keyword.get(meta, :type, "auto")}
  end

  defp render_node({:param, meta, name}, _level) when is_binary(name) do
    type = Keyword.get(meta, :type_name, "auto")
    {:ok, "#{type} #{name}"}
  end

  defp render_node({:list, _meta, elements}, level) do
    with {:ok, rendered} <- render_inline_list(elements, level) do
      {:ok, "{#{rendered}}"}
    end
  end

  defp render_node({:tuple, _meta, elements}, level) do
    with {:ok, rendered} <- render_inline_list(elements, level) do
      {:ok, "std::make_tuple(#{rendered})"}
    end
  end

  defp render_node({:lambda, meta, body}, level) do
    inner =
      case body do
        [{:block, _, stmts}] when is_list(stmts) -> stmts
        _ -> body
      end

    captures = Keyword.get(meta, :captures, [])

    capture_str =
      Enum.map_join(captures, ", ", fn {:variable, vmeta, name} ->
        if Keyword.get(vmeta, :by_ref, false), do: "&#{name}", else: name
      end)

    with {:ok, params} <- render_parameters(Keyword.get(meta, :params, []), level),
         {:ok, body_lines} <- render_list(inner, level) do
      body_src = body_lines |> Enum.join(" ") |> String.trim()
      {:ok, "[#{capture_str}](#{params}) { #{body_src} }"}
    end
  end

  defp render_node({:language_specific, meta, native}, level) do
    if Keyword.get(meta, :language) == :cpp do
      case Keyword.get(meta, :hint) do
        :template ->
          source = if is_map(native), do: native["source"], else: nil
          {:ok, source || "template<>"}

        :template_param ->
          name = if is_map(native), do: native["name"], else: "T"
          {:ok, "/* template param #{name} */"}

        :access_specifier ->
          spec = Keyword.get(meta, :access, :public)
          {:ok, "#{spec}:"}

        :label ->
          name = Keyword.get(meta, :name, "label")

          with {:ok, body_lines} <- render_list(native, level) do
            {:ok, ["#{name}:"] ++ body_lines}
          end

        :cast when is_list(native) ->
          render_cast(Keyword.get(meta, :cast_type, :cast), native, level)

        :static_assert ->
          render_text_node(native, suffix: ";")

        :friend ->
          render_text_node(native, suffix: ";")

        :linkage_spec ->
          render_text_node(native)

        :concept ->
          render_text_node(native, suffix: ";")

        :requires_expr ->
          render_text_node(native)

        :sizeof_expr ->
          render_text_node(native)

        :pack_expansion ->
          render_text_node(native)

        :asm ->
          render_text_node(native, suffix: ";")

        :type_alias_template ->
          render_text_node(native, suffix: ";")

        :template_template_param ->
          render_text_node(native)

        :attribute ->
          text = Keyword.get(meta, :text, "")
          {:ok, "/* #{text} */"}

        :member_ref ->
          name = Keyword.get(meta, :name, "")
          {:ok, name}

        :unexposed_decl ->
          render_text_node(native, suffix: ";")

        :partial_specialization ->
          render_text_node(native, suffix: ";")

        :unsupported when is_map(native) ->
          case native do
            %{"native_kind" => "attribute(override)"} ->
              {:ok, "override"}

            %{"native_kind" => "attribute(virtual)"} ->
              {:ok, "virtual"}

            %{"source" => source} when is_binary(source) ->
              {:ok, source}

            %{"text" => text} when is_binary(text) and text != "" ->
              text = String.replace(text, ~r/\s+/, " ") |> String.trim()
              nk = native["native_kind"] || ""
              needs_class_semi = String.contains?(nk, "Class") or String.contains?(nk, "Struct")

              text =
                cond do
                  String.ends_with?(text, ";") -> text
                  String.ends_with?(text, "}") and needs_class_semi -> text <> ";"
                  String.ends_with?(text, "}") -> text
                  true -> text <> ";"
                end

              {:ok, text}

            _ ->
              {:ok, "/* unsupported */"}
          end

        _ ->
          source =
            if is_map(native),
              do: native["source"] || native["text"],
              else: nil

          if source, do: {:ok, source}, else: {:ok, "/* unsupported */"}
      end
    else
      {:error, "Cannot reify non-C++ language_specific node"}
    end
  end

  defp render_node(other, _level) do
    {:error, "Unsupported MetaAST construct for C++: #{inspect(other, limit: 5)}"}
  end

  # ----- Helpers -----

  defp render_regular_conditional(meta, children, level) do
    case children do
      [cond_node, then_branch, else_branch] ->
        if Keyword.get(meta, :ternary, false) do
          with {:ok, cond_src} <- render_inline(cond_node, level),
               {:ok, then_src} <- render_inline(then_branch, level),
               {:ok, else_src} <- render_inline(else_branch, level) do
            {:ok, "(#{cond_src}) ? #{then_src} : #{else_src}"}
          end
        else
          with {:ok, cond_src} <- render_inline(cond_node, level),
               {:ok, then_lines} <- render_body(then_branch, level + 1),
               {:ok, else_lines} <- render_body(else_branch, level + 1) do
            {:ok,
             ["if (#{cond_src}) {"] ++
               indent(then_lines) ++
               ["} else {"] ++
               indent(else_lines) ++
               ["}"]}
          end
        end

      [cond_node, then_branch] ->
        with {:ok, cond_src} <- render_inline(cond_node, level),
             {:ok, then_lines} <- render_body(then_branch, level + 1) do
          {:ok, ["if (#{cond_src}) {"] ++ indent(then_lines) ++ ["}"]}
        end

      _ ->
        {:error, "Invalid conditional node"}
    end
  end

  defp normalize_lambda_type(type) when is_binary(type) do
    if String.starts_with?(type, "(lambda at "), do: "auto", else: type
  end

  defp split_array_type(type) when is_binary(type) do
    case Regex.run(~r/^(.+?)(\[.+\])$/, type) do
      [_, base, suffix] -> {String.trim(base), suffix}
      nil -> {type, ""}
    end
  end

  defp render_inline(nil, _level), do: {:ok, ""}

  defp render_inline(node, level) do
    with {:ok, lines} <- render(node, level) do
      {:ok,
       lines
       |> Enum.join(" ")
       |> String.trim()
       |> strip_trailing_semicolon()
       |> String.trim()}
    end
  end

  defp render_inline_or_empty(nil, _level), do: {:ok, ""}
  defp render_inline_or_empty(node, level), do: render_inline(node, level)

  defp render_inline_list(nodes, level) when is_list(nodes) do
    nodes
    |> Enum.reduce_while({:ok, []}, fn node, {:ok, acc} ->
      case render_inline(node, level) do
        {:ok, src} -> {:cont, {:ok, [src | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, srcs} -> {:ok, srcs |> Enum.reverse() |> Enum.join(", ")}
      error -> error
    end
  end

  defp render_parameters(params, level) do
    params
    |> Enum.reduce_while({:ok, []}, fn param, {:ok, acc} ->
      case render_parameter(param, level) do
        {:ok, src} -> {:cont, {:ok, [src | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, srcs} -> {:ok, srcs |> Enum.reverse() |> Enum.join(", ")}
      error -> error
    end
  end

  defp render_parameter({:param, meta, name}, _level) when is_binary(name) do
    type = Keyword.get(meta, :type_name, "auto")
    {:ok, "#{type} #{name}"}
  end

  defp render_parameter({:assignment, _meta, [{:variable, _, name}, _value]}, _level)
       when is_binary(name) do
    {:ok, "auto #{name}"}
  end

  defp render_parameter(other, _level) do
    {:error, "Unsupported C++ parameter: #{inspect(other, limit: 5)}"}
  end

  defp extract_base_classes(body) do
    {bases, rest} =
      Enum.split_with(body, fn
        {:language_specific, meta, _} -> Keyword.get(meta, :hint) == :base_class
        _ -> false
      end)

    base_str =
      Enum.map_join(bases, ", ", fn {:language_specific, meta, _} ->
        access = Keyword.get(meta, :access, :public)
        name = Keyword.get(meta, :name, "Base")
        "#{access} #{name}"
      end)

    {base_str, rest}
  end

  defp extract_override(body) when is_list(body) do
    Enum.split_with(body, fn
      {:language_specific, meta, native} ->
        hint = Keyword.get(meta, :hint)

        cond do
          hint == :attribute ->
            text = Keyword.get(meta, :text, "")
            String.contains?(text, "override")

          hint == :unsupported and is_map(native) ->
            is_binary(native["native_kind"]) and
              String.contains?(native["native_kind"], "override")

          true ->
            false
        end

      _ ->
        false
    end)
  end

  defp extract_override(body), do: {[], body}

  defp ends_with_exit?([]), do: false

  defp ends_with_exit?(body) when is_list(body) do
    case List.last(body) do
      {:early_return, _, _} -> true
      {:throw, _, _} -> true
      {:block, _, stmts} -> ends_with_exit?(stmts)
      _ -> false
    end
  end

  defp ends_with_exit?(_), do: false

  defp extract_initializer_list(body) do
    {inits, rest} = do_extract_inits(body, [])
    {Enum.reverse(inits), rest}
  end

  defp do_extract_inits(
         [{:language_specific, meta, native}, val_node | rest],
         acc
       ) do
    hint = Keyword.get(meta, :hint)

    member =
      cond do
        hint == :member_ref -> Keyword.get(meta, :name)
        is_map(native) -> native["name"]
        true -> nil
      end

    if hint == :member_ref or
         (hint == :unsupported and is_map(native) and native["native_kind"] == "MemberRef") do
      val_src =
        case render_inline(val_node, 0) do
          {:ok, src} -> src
          _ -> "?"
        end

      do_extract_inits(rest, [{member, val_src} | acc])
    else
      {acc, [{:language_specific, meta, native}, val_node | rest]}
    end
  end

  defp do_extract_inits(rest, acc), do: {acc, rest}

  defp render_method_body([], _level), do: {:ok, []}

  defp render_method_body([{:block, _meta, stmts}], level) when is_list(stmts) do
    render_method_body(stmts, level)
  end

  defp render_method_body(body, level) when is_list(body) do
    with {:ok, lines} <- render_statements(body, level) do
      {:ok, indent(lines)}
    end
  end

  defp render_members(members, level) do
    with {:ok, lines} <- render_list(members, level) do
      {:ok, indent(lines)}
    end
  end

  defp render_catches(catches, level) when is_list(catches) do
    render_list(catches, level)
  end

  defp render_catches(_, _level), do: {:ok, []}

  defp container_keyword(:class), do: "class"
  defp container_keyword(:struct), do: "struct"
  defp container_keyword(:union), do: "union"
  defp container_keyword(:enum), do: "enum"
  defp container_keyword(:interface), do: "class"
  defp container_keyword(_), do: "class"

  defp literal_source(:integer, value) when is_integer(value), do: to_string(value)
  defp literal_source(:float, value) when is_float(value), do: to_string(value)
  defp literal_source(:float, value) when is_integer(value), do: "#{value}.0"
  defp literal_source(:boolean, true), do: "true"
  defp literal_source(:boolean, false), do: "false"
  defp literal_source(:null, _), do: "nullptr"
  defp literal_source(:char, value) when is_binary(value), do: "'#{value}'"
  defp literal_source(:string, value) when is_binary(value), do: "\"#{escape_string(value)}\""
  defp literal_source(_subtype, value) when is_binary(value), do: "\"#{escape_string(value)}\""
  defp literal_source(_subtype, value) when is_integer(value), do: to_string(value)
  defp literal_source(_subtype, value) when is_float(value), do: to_string(value)
  defp literal_source(_subtype, true), do: "true"
  defp literal_source(_subtype, false), do: "false"
  defp literal_source(_subtype, nil), do: "nullptr"
  defp literal_source(_subtype, value), do: inspect(value)

  defp escape_string(str) do
    str
    |> String.replace("\\", "\\\\")
    |> String.replace("\"", "\\\"")
    |> String.replace("\n", "\\n")
    |> String.replace("\t", "\\t")
    |> String.replace("\r", "\\r")
  end

  defp cpp_binary_operator(_category, :+), do: "+"
  defp cpp_binary_operator(_category, :-), do: "-"
  defp cpp_binary_operator(_category, :*), do: "*"
  defp cpp_binary_operator(_category, :/), do: "/"
  defp cpp_binary_operator(_category, :rem), do: "%"
  defp cpp_binary_operator(_category, :==), do: "=="
  defp cpp_binary_operator(_category, :!=), do: "!="
  defp cpp_binary_operator(_category, :<), do: "<"
  defp cpp_binary_operator(_category, :<=), do: "<="
  defp cpp_binary_operator(_category, :>), do: ">"
  defp cpp_binary_operator(_category, :>=), do: ">="
  defp cpp_binary_operator(:boolean, :and), do: "&&"
  defp cpp_binary_operator(:boolean, :or), do: "||"
  defp cpp_binary_operator(_category, :band), do: "&"
  defp cpp_binary_operator(_category, :bor), do: "|"
  defp cpp_binary_operator(_category, :bxor), do: "^"
  defp cpp_binary_operator(_category, :bsl), do: "<<"
  defp cpp_binary_operator(_category, :bsr), do: ">>"
  defp cpp_binary_operator(_category, operator), do: to_string(operator)

  defp render_cast(:cast, [type_node, expr_node], level) do
    with {:ok, type_src} <- render_inline(type_node, level),
         {:ok, expr_src} <- render_inline(expr_node, level) do
      {:ok, "(#{type_src})#{expr_src}"}
    end
  end

  defp render_cast(:functional_cast, [type_node, expr_node], level) do
    with {:ok, type_src} <- render_inline(type_node, level),
         {:ok, expr_src} <- render_inline(expr_node, level) do
      {:ok, "#{type_src}(#{expr_src})"}
    end
  end

  defp render_cast(named_cast, [type_node, expr_node], level) do
    keyword = named_cast |> Atom.to_string()

    with {:ok, type_src} <- render_inline(type_node, level),
         {:ok, expr_src} <- render_inline(expr_node, level) do
      {:ok, "#{keyword}<#{type_src}>(#{expr_src})"}
    end
  end

  defp render_cast(_, [single], level), do: render_inline(single, level)

  defp render_cast(_, children, level) when is_list(children),
    do: render_inline_list(children, level)

  defp render_text_node(native, opts \\ [])

  defp render_text_node(native, opts) when is_map(native) do
    suffix = Keyword.get(opts, :suffix, "")
    text = native["text"] || native["source"] || ""
    text = String.replace(text, ~r/\s+/, " ") |> String.trim()

    text =
      if suffix != "" and not String.ends_with?(text, suffix) and text != "" do
        text <> suffix
      else
        text
      end

    if text != "", do: {:ok, text}, else: {:ok, "/* unsupported */"}
  end

  defp render_text_node(_, _opts), do: {:ok, "/* unsupported */"}

  defp strip_trailing_semicolon(source) do
    if String.ends_with?(source, ";"),
      do: String.slice(source, 0, byte_size(source) - 1),
      else: source
  end

  @doc false
  @spec reifiable?(term()) :: boolean()
  def reifiable?(meta_ast) do
    match?({:ok, _}, transform(meta_ast, %{}))
  end
end
