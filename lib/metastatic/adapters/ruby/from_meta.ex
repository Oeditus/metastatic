defmodule Metastatic.Adapters.Ruby.FromMeta do
  @moduledoc """
  Transform MetaAST (M2) back to Ruby AST (M1).

  This module implements the reification function ρ_Ruby that converts
  meta-level representations back to Ruby-specific AST structures.

  ## Coverage

  M2.1 Core Layer: Fully supported
  M2.2 Extended Layer: Partial support (loops, basic iterators)
  M2.3 Native Layer: Direct passthrough (preserves original AST)
  """

  @doc """
  Transform MetaAST back to Ruby AST.

  Returns `{:ok, ruby_ast}` on success or `{:error, reason}` on failure.
  """
  @spec transform(term(), map()) :: {:ok, term()} | {:error, String.t()}

  # Range node (M2.1 Core Layer)
  def transform({:range, meta, [start_val, end_val]}, _metadata) when is_list(meta) do
    inclusive = Keyword.get(meta, :inclusive, true)

    with {:ok, start_ast} <- transform(start_val, %{}),
         {:ok, end_ast} <- transform(end_val, %{}) do
      type = if inclusive, do: "irange", else: "erange"
      {:ok, %{"type" => type, "children" => [start_ast, end_ast]}}
    end
  end

  # String interpolation (M2.1 Core Layer)
  def transform({:string_interpolation, _meta, parts}, _metadata) do
    children =
      Enum.map(parts, fn
        {:literal, [subtype: :string], str} ->
          {:ok, %{"type" => "str", "children" => [str]}}

        expr ->
          case transform(expr, %{}) do
            {:ok, ast} -> {:ok, %{"type" => "begin", "children" => [ast]}}
            error -> error
          end
      end)

    if Enum.all?(children, &match?({:ok, _}, &1)) do
      parts_ast = Enum.map(children, fn {:ok, ast} -> ast end)
      {:ok, %{"type" => "dstr", "children" => parts_ast}}
    else
      {:error, "Failed to transform string interpolation parts"}
    end
  end

  # M2.1 Core Layer - Literals (New 3-tuple format)

  def transform({:literal, meta, value}, _metadata) when is_list(meta) do
    subtype = Keyword.get(meta, :subtype)

    case subtype do
      :integer -> {:ok, %{"type" => "int", "children" => [value]}}
      :float -> {:ok, %{"type" => "float", "children" => [value]}}
      :string -> {:ok, %{"type" => "str", "children" => [value]}}
      :symbol -> {:ok, %{"type" => "sym", "children" => [value]}}
      :boolean when value == true -> {:ok, %{"type" => "true", "children" => []}}
      :boolean when value == false -> {:ok, %{"type" => "false", "children" => []}}
      :null -> {:ok, %{"type" => "nil", "children" => []}}
      :constant -> {:ok, %{"type" => "const", "children" => [nil, value]}}
      _ -> {:error, "Unknown literal subtype: #{subtype}"}
    end
  end

  # Lists (New 3-tuple format)
  def transform({:list, meta, elements}, _metadata) when is_list(meta) do
    with {:ok, elements_ast} <- transform_list(elements) do
      {:ok, %{"type" => "array", "children" => elements_ast}}
    end
  end

  # Maps (New 3-tuple format)
  def transform({:map, meta, pairs}, _metadata) when is_list(meta) do
    with {:ok, pairs_ast} <- transform_hash_pairs(pairs) do
      {:ok, %{"type" => "hash", "children" => pairs_ast}}
    end
  end

  # Pairs (New 3-tuple format)
  def transform({:pair, meta, [key, value]}, _metadata) when is_list(meta) do
    with {:ok, key_ast} <- transform(key, %{}),
         {:ok, value_ast} <- transform(value, %{}) do
      {:ok, %{"type" => "pair", "children" => [key_ast, value_ast]}}
    end
  end

  # M2.1 Core Layer - Variables (New 3-tuple format)

  def transform({:variable, meta, name}, _metadata) when is_list(meta) do
    scope = Keyword.get(meta, :scope, :local)

    case scope do
      :local -> {:ok, %{"type" => "lvar", "children" => [name]}}
      :instance -> {:ok, %{"type" => "ivar", "children" => [name]}}
      :class -> {:ok, %{"type" => "cvar", "children" => [name]}}
      :global -> {:ok, %{"type" => "gvar", "children" => [name]}}
      :special when name == "self" -> {:ok, %{"type" => "self", "children" => []}}
      _ -> {:ok, %{"type" => "lvar", "children" => [name]}}
    end
  end

  # M2.1 Core Layer - Binary Operations (New 3-tuple format)

  def transform({:binary_op, meta, [left, right]}, _metadata) when is_list(meta) do
    category = Keyword.get(meta, :category)
    op = Keyword.get(meta, :operator)

    with {:ok, left_ast} <- transform(left, %{}),
         {:ok, right_ast} <- transform(right, %{}) do
      case category do
        :arithmetic -> {:ok, %{"type" => "send", "children" => [left_ast, op, right_ast]}}
        :comparison -> {:ok, %{"type" => "send", "children" => [left_ast, op, right_ast]}}
        :boolean when op == :and -> {:ok, %{"type" => "and", "children" => [left_ast, right_ast]}}
        :boolean when op == :or -> {:ok, %{"type" => "or", "children" => [left_ast, right_ast]}}
      end
    end
  end

  # M2.1 Core Layer - Unary Operations (New 3-tuple format)

  def transform({:unary_op, meta, [operand]}, _metadata) when is_list(meta) do
    category = Keyword.get(meta, :category)
    op = Keyword.get(meta, :operator)

    with {:ok, operand_ast} <- transform(operand, %{}) do
      case {category, op} do
        {:arithmetic, _} -> {:ok, %{"type" => "send", "children" => [operand_ast, op, nil]}}
        {:boolean, :not} -> {:ok, %{"type" => "send", "children" => [operand_ast, :!, nil]}}
      end
    end
  end

  # M2.1 Core Layer - Function Calls (New 3-tuple format)

  def transform({:function_call, meta, args}, _metadata) when is_list(meta) do
    name = Keyword.get(meta, :name)
    null_safe = Keyword.get(meta, :null_safe, false)
    receiver = Keyword.get(meta, :receiver)
    # Choose send type: csend for safe navigation (&.), send otherwise
    send_type = if null_safe, do: "csend", else: "send"

    with {:ok, args_ast} <- transform_list(args),
         {:ok, receiver_ast} <- transform_receiver(receiver, name) do
      {:ok, %{"type" => send_type, "children" => [receiver_ast, send_method(name) | args_ast]}}
    end
  end

  # M2.1 Core Layer - Conditionals (New 3-tuple format)

  def transform({:conditional, meta, [condition, then_branch, else_branch]}, _metadata)
      when is_list(meta) do
    with {:ok, cond_ast} <- transform(condition, %{}),
         {:ok, then_ast} <- transform_or_nil(then_branch),
         {:ok, else_ast} <- transform_or_nil(else_branch) do
      {:ok, %{"type" => "if", "children" => [cond_ast, then_ast, else_ast]}}
    end
  end

  # M2.1 Core Layer - Assignment (New 3-tuple format)

  def transform({:assignment, meta, [target, value]}, _metadata) when is_list(meta) do
    # Extract variable name and scope from target, falling back to assignment meta
    {name, target_scope} =
      case target do
        {:variable, var_meta, n} when is_list(var_meta) -> {n, Keyword.get(var_meta, :scope)}
        {:variable, _, n} -> {n, nil}
        n when is_binary(n) -> {n, nil}
      end

    scope = target_scope || Keyword.get(meta, :scope, :local)

    with {:ok, value_ast} <- transform(value, %{}) do
      case scope do
        :local -> {:ok, %{"type" => "lvasgn", "children" => [name, value_ast]}}
        :instance -> {:ok, %{"type" => "ivasgn", "children" => [name, value_ast]}}
        :class -> {:ok, %{"type" => "cvasgn", "children" => [name, value_ast]}}
        :global -> {:ok, %{"type" => "gvasgn", "children" => [name, value_ast]}}
        _ -> {:ok, %{"type" => "lvasgn", "children" => [name, value_ast]}}
      end
    end
  end

  # M2.1 Core Layer - Blocks (New 3-tuple format)

  def transform({:block, meta, statements}, _metadata) when is_list(meta) do
    with {:ok, statements_ast} <- transform_list(statements) do
      {:ok, %{"type" => "begin", "children" => statements_ast}}
    end
  end

  # M2.2 Extended Layer - Loops (New 3-tuple format)

  def transform({:loop, meta, children}, _metadata) when is_list(meta) do
    loop_type = Keyword.get(meta, :loop_type)

    case {loop_type, children} do
      {:while, [condition, body]} ->
        with {:ok, cond_ast} <- transform(condition, %{}),
             {:ok, body_ast} <- transform_or_nil(body) do
          {:ok, %{"type" => "while", "children" => [cond_ast, body_ast]}}
        end

      {:for_each, [var, collection, body]} ->
        with {:ok, collection_ast} <- transform(collection, %{}),
             {:ok, body_ast} <- transform_or_nil(body) do
          var_ast = %{"type" => "lvasgn", "children" => [var]}
          {:ok, %{"type" => "for", "children" => [var_ast, collection_ast, body_ast]}}
        end
    end
  end

  # M2.2 Extended Layer - Case/when (New 3-tuple format)
  #
  # `ToMeta` emits `{:pattern_match, meta, [scrutinee, branches, else]}` where
  # each branch is a `{pattern, body}` tuple. Ruby's `case` node is
  # `[scrutinee, when..., else]`, and each `when` is `[pattern..., body]`.
  def transform({:pattern_match, meta, [scrutinee, branches, else_branch]}, _metadata)
      when is_list(meta) do
    with {:ok, scrutinee_ast} <- transform(scrutinee, %{}),
         {:ok, when_asts} <- transform_when_branches(branches),
         {:ok, else_ast} <- transform_or_nil(else_branch) do
      children = [scrutinee_ast | when_asts] ++ if(is_nil(else_ast), do: [], else: [else_ast])
      {:ok, %{"type" => "case", "children" => children}}
    end
  end

  # M2.2 Extended Layer - Exception handling (New 3-tuple format)
  #
  # `ToMeta` emits `{:exception_handling, meta, [try_body, handlers, else]}`
  # where each handler is `{types, var, body}`. Ruby represents this as a
  # `rescue` node: `[try_body, resbody..., else]`, with each `resbody` being
  # `[exception_array, var_binding, body]`. An `ensure` body, when present,
  # arrives in the `:ensure` metadata key and wraps the result.
  def transform({:exception_handling, meta, [try_body, handlers, else_branch]}, _metadata)
      when is_list(meta) do
    ensure_body = Keyword.get(meta, :ensure)

    with {:ok, try_ast} <- transform_or_nil(try_body),
         {:ok, resbody_asts} <- transform_rescue_handlers(handlers),
         {:ok, else_ast} <- transform_or_nil(else_branch),
         {:ok, ensure_ast} <- transform_or_nil(ensure_body) do
      # `rescue` is `[body, resbody..., else]` — the else slot is always
      # present, even when it is `nil`. Omitting it made `Unparser` treat the
      # last `resbody` as the else branch and fail on it.
      children = [try_ast | resbody_asts] ++ [else_ast]
      rescue_ast = %{"type" => "rescue", "children" => children}

      # A bare `rescue` at statement level needs no explicit `begin`; the
      # `kwbegin` wrapper is required whenever an `ensure` clause is present,
      # because `ensure` is only valid directly inside `begin ... end`.
      if is_nil(ensure_ast) do
        {:ok, rescue_ast}
      else
        ensure_node = %{"type" => "ensure", "children" => [rescue_ast, ensure_ast]}
        {:ok, %{"type" => "kwbegin", "children" => [ensure_node]}}
      end
    end
  end

  # M2.2s Structural Layer - Module mixins
  #
  # `ToMeta` maps Ruby's `include`, `prepend` and `extend` to `:import` nodes
  # because they bring in module behaviour rather than calling a method. They
  # must be rebuilt as `send(nil, <mixin>, const)` for the round-trip.
  def transform({:import, meta, _children}, _metadata) when is_list(meta) do
    case Keyword.get(meta, :import_type) do
      mixin when mixin in [:include, :prepend, :extend] ->
        source = Keyword.get(meta, :source)

        with {:ok, const_ast} <- build_const_ast(source) do
          {:ok, %{"type" => "send", "children" => [nil, mixin, const_ast]}}
        end

      _ ->
        {:error, "Unsupported Ruby import type: #{inspect(Keyword.get(meta, :import_type))}"}
    end
  end

  # M2.2s Structural Layer - Container support (New 3-tuple format)

  def transform({:container, meta, [body]}, _metadata) when is_list(meta) do
    container_type = Keyword.get(meta, :container_type)
    name = Keyword.get(meta, :name)
    parent = Keyword.get(meta, :parent)

    with {:ok, name_ast} <- build_const_ast(name),
         {:ok, body_ast} <- transform_or_nil(body) do
      case container_type do
        :class ->
          {:ok, parent_ast} = build_const_ast_or_nil(parent)
          {:ok, %{"type" => "class", "children" => [name_ast, parent_ast, body_ast]}}

        :module ->
          {:ok, %{"type" => "module", "children" => [name_ast, body_ast]}}
      end
    end
  end

  # Handle container with location (4-tuple)
  def transform({:container, meta, [body], _loc}, metadata) when is_list(meta) do
    transform({:container, meta, [body]}, metadata)
  end

  # M2.2s Structural Layer - Function definition support (New 3-tuple format)

  def transform({:function_def, meta, [body]}, _metadata) when is_list(meta) do
    name = Keyword.get(meta, :name)
    params = Keyword.get(meta, :params, [])
    receiver = Keyword.get(meta, :receiver)

    args_ast = build_args_ast(params)

    with {:ok, body_ast} <- transform_or_nil(body) do
      # `defs` covers `def self.m` and every other singleton receiver
      # (`def Foo.m`). The receiver node is carried in `:receiver` so any
      # receiver shape survives; the name-prefix check is the fallback for
      # MetaAST produced before that key existed.
      case receiver do
        nil ->
          if String.starts_with?(name, "self.") do
            method_name = String.replace_prefix(name, "self.", "")
            self_ast = %{"type" => "self", "children" => []}
            {:ok, %{"type" => "defs", "children" => [self_ast, method_name, args_ast, body_ast]}}
          else
            {:ok, %{"type" => "def", "children" => [name, args_ast, body_ast]}}
          end

        receiver_node ->
          with {:ok, receiver_ast} <- transform(receiver_node, %{}) do
            method_name = singleton_method_name(name)

            {:ok,
             %{"type" => "defs", "children" => [receiver_ast, method_name, args_ast, body_ast]}}
          end
      end
    end
  end

  # Handle function_def with location (4-tuple)
  def transform({:function_def, meta, [body], _loc}, metadata) when is_list(meta) do
    transform({:function_def, meta, [body]}, metadata)
  end

  # M2.2s Structural Layer - Attribute access (New 3-tuple format)

  def transform({:attribute_access, meta, [receiver]}, _metadata) when is_list(meta) do
    attribute = Keyword.get(meta, :attribute)
    null_safe = Keyword.get(meta, :null_safe, false)
    send_type = if null_safe, do: "csend", else: "send"

    with {:ok, receiver_ast} <- transform(receiver, %{}) do
      {:ok, %{"type" => send_type, "children" => [receiver_ast, String.to_atom(attribute)]}}
    end
  end

  # M2.2s Structural Layer - Augmented assignment (New 3-tuple format)

  def transform({:augmented_assignment, meta, [target, value]}, _metadata) when is_list(meta) do
    op = Keyword.get(meta, :operator)

    with {:ok, target_ast} <- transform(target, %{}),
         {:ok, value_ast} <- transform(value, %{}) do
      case op do
        # ||= reconstructs to or_asgn; target must be *asgn binding form
        :"||=" ->
          target_asgn = to_binding_asgn(target_ast)
          {:ok, %{"type" => "or_asgn", "children" => [target_asgn, value_ast]}}

        # &&= reconstructs to and_asgn
        :"&&=" ->
          target_asgn = to_binding_asgn(target_ast)
          {:ok, %{"type" => "and_asgn", "children" => [target_asgn, value_ast]}}

        # Regular op_asgn (+= -= *= etc.)
        _ ->
          {:ok, %{"type" => "op_asgn", "children" => [target_ast, op, value_ast]}}
      end
    end
  end

  # M2.1 Core Layer - Early return (New 3-tuple format)

  def transform({:early_return, meta, [value]}, _metadata) when is_list(meta) do
    kind = Keyword.get(meta, :kind, :return)

    with {:ok, value_ast} <- transform_or_nil(value) do
      type =
        case kind do
          :break -> "break"
          :continue -> "next"
          _ -> "return"
        end

      if is_nil(value_ast) do
        {:ok, %{"type" => type, "children" => []}}
      else
        {:ok, %{"type" => type, "children" => [value_ast]}}
      end
    end
  end

  # M2.1 Core Layer - Tuple (for multiple return values)

  def transform({:tuple, meta, elements}, _metadata) when is_list(meta) do
    with {:ok, elements_ast} <- transform_list(elements) do
      {:ok, %{"type" => "array", "children" => elements_ast}}
    end
  end

  # M2.2 Extended Layer - Lambda with proc kind

  def transform({:lambda, meta, [body]}, _metadata) when is_list(meta) do
    params = Keyword.get(meta, :params, [])
    kind = Keyword.get(meta, :kind, :lambda)

    args_ast = build_args_ast(params)

    with {:ok, body_ast} <- transform_or_nil(body) do
      case kind do
        :proc ->
          # Rebuild as proc { |params| body }
          {:ok,
           %{
             "type" => "block",
             "children" => [
               %{"type" => "send", "children" => [nil, "proc"]},
               args_ast,
               body_ast
             ]
           }}

        _ ->
          # Regular lambda
          {:ok,
           %{
             "type" => "block",
             "children" => [
               %{"type" => "send", "children" => [nil, "lambda"]},
               args_ast,
               body_ast
             ]
           }}
      end
    end
  end

  # M2.2 Extended Layer - Collection operations

  def transform({:collection_op, meta, [lambda, collection | rest]}, _metadata)
      when is_list(meta) do
    op_type = Keyword.get(meta, :op_type)

    with {:ok, lambda_ast} <- transform(lambda, %{}),
         {:ok, collection_ast} <- transform_or_nil(collection) do
      # Extract args and body from the lambda AST safely
      {args_ast, body_ast} = extract_block_parts(lambda_ast)

      case op_type do
        :times ->
          # N.times { |i| body }
          {:ok,
           %{
             "type" => "block",
             "children" => [
               %{"type" => "send", "children" => [collection_ast, :times]},
               args_ast,
               body_ast
             ]
           }}

        :reduce when rest != [] ->
          [initial | _] = rest
          {:ok, initial_ast} = transform_or_nil(initial)

          {:ok,
           %{
             "type" => "block",
             "children" => [
               %{"type" => "send", "children" => [collection_ast, :reduce, initial_ast]},
               args_ast,
               body_ast
             ]
           }}

        op ->
          {:ok,
           %{
             "type" => "block",
             "children" => [
               %{"type" => "send", "children" => [collection_ast, op]},
               args_ast,
               body_ast
             ]
           }}
      end
    end
  end

  # Yield - M2.2 Extended Layer
  def transform({:yield, meta, args}, _metadata) when is_list(meta) and is_list(args) do
    with {:ok, args_ast} <- transform_list(args) do
      {:ok, %{"type" => "yield", "children" => args_ast}}
    end
  end

  # Spread (*splat / **kwsplat) - M2.2 Extended Layer
  def transform({:spread, meta, [value]}, metadata) when is_list(meta) do
    with {:ok, value_ast} <- transform(value, metadata) do
      node_type = if Keyword.get(meta, :kind) == :kwsplat, do: "kwsplat", else: "splat"
      {:ok, %{"type" => node_type, "children" => [value_ast]}}
    end
  end

  # M2.3 Native Layer
  #
  # Most `:language_specific` nodes carry the original M1 node as their
  # payload, which reifies to itself. A few hints carry *transformed* MetaAST
  # instead (so the node stays analysable); those are rebuilt here so the
  # payload never leaks a MetaAST node into M1.
  def transform({:language_specific, meta, payload}, metadata) when is_list(meta) do
    case Keyword.get(meta, :hint) do
      :kwsplat -> rebuild_kwsplat(payload, metadata)
      _ -> {:ok, payload}
    end
  end

  # Nil passthrough
  def transform(nil, _metadata), do: {:ok, nil}

  # Catch-all
  def transform(unsupported, _metadata) do
    {:error, "Unsupported MetaAST construct for Ruby reification: #{inspect(unsupported)}"}
  end

  # Helper Functions

  defp transform_list(items) when is_list(items) do
    items
    |> Enum.reduce_while({:ok, []}, fn item, {:ok, acc} ->
      case transform(item, %{}) do
        {:ok, ast} -> {:cont, {:ok, [ast | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, items_ast} -> {:ok, Enum.reverse(items_ast)}
      error -> error
    end
  end

  defp transform_or_nil(nil), do: {:ok, nil}
  defp transform_or_nil(value), do: transform(value, %{})

  defp transform_hash_pairs(pairs) when is_list(pairs) do
    pairs
    |> Enum.reduce_while({:ok, []}, fn pair, {:ok, acc} ->
      case transform(pair, %{}) do
        {:ok, ast} -> {:cont, {:ok, [ast | acc]}}
        {:error, _} = err -> {:halt, err}
      end
    end)
    |> case do
      {:ok, pairs_ast} -> {:ok, Enum.reverse(pairs_ast)}
      error -> error
    end
  end

  # Helper to build constant AST node
  defp build_const_ast(name) when is_binary(name) do
    {:ok, %{"type" => "const", "children" => [nil, name]}}
  end

  defp build_const_ast_or_nil(nil), do: {:ok, nil}
  defp build_const_ast_or_nil(name), do: build_const_ast(name)

  # Helper to build args AST for method definitions
  defp build_args_ast(params) when is_list(params) do
    children =
      Enum.map(params, fn
        {:param, meta, name} when is_binary(name) and is_list(meta) ->
          build_single_param_ast(meta, name)

        param when is_binary(param) ->
          %{"type" => "arg", "children" => [param]}

        {:pattern, _meta} ->
          %{"type" => "arg", "children" => ["_pattern"]}

        {:default, name, _default_val} ->
          %{"type" => "arg", "children" => [name]}
      end)

    %{"type" => "args", "children" => children}
  end

  # Build a single parameter AST node from param metadata
  defp build_single_param_ast(meta, name) do
    cond do
      # Block parameter: &block
      Keyword.get(meta, :block) == true ->
        %{"type" => "blockarg", "children" => [name]}

      # Keyword rest parameter: **opts
      Keyword.get(meta, :keyword_rest) == true ->
        %{"type" => "kwrestarg", "children" => [name]}

      # Rest parameter: *args
      Keyword.get(meta, :rest) == true ->
        %{"type" => "restarg", "children" => [name]}

      # Forward arguments: ...
      Keyword.get(meta, :forward) == true ->
        %{"type" => "forward_arg", "children" => []}

      # Keyword parameter with default: name: "default"
      Keyword.get(meta, :keyword) == true && Keyword.has_key?(meta, :default) ->
        default = Keyword.get(meta, :default)

        case transform_or_nil(default) do
          {:ok, default_ast} ->
            %{"type" => "kwoptarg", "children" => [name, default_ast]}

          _ ->
            %{"type" => "kwoptarg", "children" => [name]}
        end

      # Required keyword parameter: name:
      Keyword.get(meta, :keyword) == true ->
        %{"type" => "kwarg", "children" => [name]}

      # Optional positional parameter with default: x = 1
      Keyword.has_key?(meta, :default) ->
        default = Keyword.get(meta, :default)

        case transform_or_nil(default) do
          {:ok, default_ast} ->
            %{"type" => "optarg", "children" => [name, default_ast]}

          _ ->
            %{"type" => "optarg", "children" => [name]}
        end

      # Pattern parameter
      Keyword.get(meta, :pattern) != nil ->
        %{"type" => "arg", "children" => ["_pattern"]}

      # Regular required positional parameter
      true ->
        %{"type" => "arg", "children" => [name]}
    end
  end

  # Convert a variable AST node to its binding (assignment) form
  # Used for or_asgn/and_asgn targets: lvar -> lvasgn, ivar -> ivasgn, etc.
  defp to_binding_asgn(%{"type" => "lvar", "children" => [name]}),
    do: %{"type" => "lvasgn", "children" => [name]}

  defp to_binding_asgn(%{"type" => "ivar", "children" => [name]}),
    do: %{"type" => "ivasgn", "children" => [name]}

  defp to_binding_asgn(%{"type" => "cvar", "children" => [name]}),
    do: %{"type" => "cvasgn", "children" => [name]}

  defp to_binding_asgn(%{"type" => "gvar", "children" => [name]}),
    do: %{"type" => "gvasgn", "children" => [name]}

  # Fallback: use as-is (already in binding form or other node type)
  defp to_binding_asgn(ast), do: ast

  # Extract args and body from a lambda/block AST node safely
  # Handles both the "block" wrapper format and direct access
  defp extract_block_parts(%{"type" => "block", "children" => [_send, args, body]}) do
    {args, body}
  end

  defp extract_block_parts(other) do
    # Fallback: empty args and the whole thing as body
    {%{"type" => "args", "children" => []}, other}
  end

  # Rebuilds the receiver node of a `send` from the `:receiver` meta key.
  #
  # When the key is absent (MetaAST produced before it existed, or a
  # hand-built node) the previous behaviour is preserved: a `nil` receiver
  # for a plain name, or a `nil` receiver plus a literal method name for a
  # dotted name. That keeps old callers working while new MetaAST round-trips
  # without loss.
  defp transform_receiver(nil, _name), do: {:ok, nil}
  defp transform_receiver(receiver_node, _name), do: transform(receiver_node, %{})

  # Extracts the bare method name from a possibly-qualified `:name`.
  #
  # `:name` is a display string such as `"self.helper"` or `"User.find_by"`.
  # Ruby's `send`/`defs` nodes want only the trailing segment; the receiver
  # travels separately.
  defp send_method(name) when is_binary(name) do
    name |> String.split(".") |> List.last() |> String.to_atom()
  end

  defp send_method(name) when is_atom(name), do: name

  # `:name` for a singleton definition is `"self.m"` or `"Foo.m"`; the
  # `defs` node stores only `m`.
  defp singleton_method_name(name) when is_binary(name) do
    name |> String.split(".") |> List.last()
  end

  defp singleton_method_name(name), do: name

  # Rebuilds a `kwsplat` (`**expr`) M1 node.
  #
  # Two payload shapes reach here: a list containing one MetaAST node (the
  # hash-pair form) and a raw M1 map (the standalone form). Both are
  # normalised to a `kwsplat` node so the result is always valid M1.
  defp rebuild_kwsplat([value_meta], metadata) do
    with {:ok, value_ast} <- transform(value_meta, metadata) do
      {:ok, %{"type" => "kwsplat", "children" => [value_ast]}}
    end
  end

  defp rebuild_kwsplat(%{"type" => "kwsplat"} = ast, _metadata), do: {:ok, ast}

  defp rebuild_kwsplat(payload, metadata) when is_list(payload) do
    with {:ok, value_ast} <- transform(payload, metadata) do
      {:ok, %{"type" => "kwsplat", "children" => [value_ast]}}
    end
  end

  defp rebuild_kwsplat(payload, _metadata), do: {:ok, payload}

  # Rebuilds the `when` nodes of a `case` from `{pattern, body}` tuples.
  defp transform_when_branches(branches) when is_list(branches) do
    branches
    |> Enum.reduce_while({:ok, []}, fn
      {pattern, body}, {:ok, acc} ->
        with {:ok, pattern_ast} <- transform(pattern, %{}),
             {:ok, body_ast} <- transform_or_nil(body) do
          when_children = [pattern_ast] ++ if(is_nil(body_ast), do: [], else: [body_ast])
          {:cont, {:ok, [%{"type" => "when", "children" => when_children} | acc]}}
        else
          {:error, _} = err -> {:halt, err}
        end

      other, _acc ->
        {:halt, {:error, "Invalid case/when branch: #{inspect(other)}"}}
    end)
    |> case do
      {:ok, asts} -> {:ok, Enum.reverse(asts)}
      error -> error
    end
  end

  # Rebuilds the `resbody` nodes of a `rescue` from `{types, var, body}` tuples.
  defp transform_rescue_handlers(handlers) when is_list(handlers) do
    handlers
    |> Enum.reduce_while({:ok, []}, fn
      {types, var, body}, {:ok, acc} ->
        with {:ok, types_ast} <- transform_exception_types(types),
             {:ok, var_ast} <- transform_or_nil(var),
             {:ok, body_ast} <- transform_or_nil(body) do
          # The bound variable in a `resbody` is a *binding* (`lvasgn`), not a
          # reference (`lvar`). Emitting `lvar` here made the unparser reject
          # the whole `ensure` node with a bare exit code.
          #
          # `resbody` has exactly three children: `[types, var, body]`. The
          # else-branch slot belongs to the enclosing `rescue`, not here —
          # putting a fourth child on `resbody` made `Unparser` raise
          # `UnknownNodeError: Unknown node type: :resbody`.
          resbody = %{
            "type" => "resbody",
            "children" => [types_ast, to_binding_asgn(var_ast), body_ast]
          }

          {:cont, {:ok, [resbody | acc]}}
        else
          {:error, _} = err -> {:halt, err}
        end

      other, _acc ->
        {:halt, {:error, "Invalid rescue handler: #{inspect(other)}"}}
    end)
    |> case do
      {:ok, asts} -> {:ok, Enum.reverse(asts)}
      error -> error
    end
  end

  # Ruby's `resbody` holds the exception classes as an `array` node; an empty
  # list means "rescue StandardError" and is represented as an empty array.
  defp transform_exception_types(types) when is_list(types) do
    with {:ok, type_asts} <- transform_list(types) do
      {:ok, %{"type" => "array", "children" => type_asts}}
    end
  end

  defp transform_exception_types(nil), do: {:ok, %{"type" => "array", "children" => []}}
end
