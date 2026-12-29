defmodule Metastatic.Adapters.Dart.Flutter do
  @moduledoc """
  Flutter-specific classification helpers for the Dart adapter.

  Flutter is a UI framework built on Dart, so Flutter source *is* Dart source:
  widgets are ordinary constructor invocations (`Container(...)`,
  `Scaffold(...)`) and `build/2` methods are ordinary methods. The Dart
  adapter therefore parses, abstracts and round-trips Flutter code with no
  special handling.

  What this module adds is *classification*: given a MetaAST (or a parsed
  Dart M1 tree), it can tell a Flutter widget class from a plain class, and
  identify the widget base type a class extends. That is what lets analysis
  distinguish `class MyApp extends StatelessWidget` from an arbitrary class.

  ## Widget base types

  A class is classified as a widget when its `:parent` is one of the Flutter
  widget base classes:

    * `StatelessWidget`
    * `StatefulWidget`
    * `State` (the paired state object)
    * `InheritedWidget`, `InheritedModel`
    * `RenderObjectWidget`
    * `SingleChildStatefulWidget`, `SingleChildStatelessWidget`

  ## Usage

      iex> ast = {:container, [container_type: :class, name: "MyApp", parent: "StatelessWidget"], []}
      iex> Metastatic.Adapters.Dart.Flutter.widget_kind(ast)
      {:ok, :stateless_widget}

      iex> ast = {:container, [container_type: :class, name: "Point", parent: nil], []}
      iex> Metastatic.Adapters.Dart.Flutter.widget_kind(ast)
      :not_a_widget
  """

  @stateless ~w(StatelessWidget SingleChildStatelessWidget)
  @stateful ~w(StatefulWidget SingleChildStatefulWidget)
  @state ~w(State)
  @inherited ~w(InheritedWidget InheritedModel InheritedNotifier)
  @render_object ~w(RenderObjectWidget LeafRenderObjectWidget SingleChildRenderObjectWidget MultiChildRenderObjectWidget)

  @doc """
  Classifies a MetaAST `:container` node as a Flutter widget kind.

  Returns `{:ok, kind}` when the container extends a known Flutter widget base
  class, `:not_a_widget` when it is a plain class, and `:not_a_container` when
  the node is not a `:container` at all.

  ## Examples

      iex> ast = {:container, [container_type: :class, name: "MyApp", parent: "StatelessWidget"], []}
      iex> Metastatic.Adapters.Dart.Flutter.widget_kind(ast)
      {:ok, :stateless_widget}

      iex> Metastatic.Adapters.Dart.Flutter.widget_kind({:literal, [], 1})
      :not_a_container
  """
  @spec widget_kind(term()) :: {:ok, atom()} | :not_a_widget | :not_a_container
  def widget_kind({:container, meta, _children}) when is_list(meta) do
    case Keyword.get(meta, :parent) do
      nil -> :not_a_widget
      parent -> classify_parent(parent)
    end
  end

  def widget_kind(_), do: :not_a_container

  @doc """
  Returns `true` when the MetaAST node is a Flutter widget class.

  ## Examples

      iex> ast = {:container, [container_type: :class, name: "MyApp", parent: "StatefulWidget"], []}
      iex> Metastatic.Adapters.Dart.Flutter.widget?(ast)
      true

      iex> ast = {:container, [container_type: :class, name: "Point", parent: nil], []}
      iex> Metastatic.Adapters.Dart.Flutter.widget?(ast)
      false
  """
  @spec widget?(term()) :: boolean()
  def widget?(node), do: match?({:ok, _}, widget_kind(node))

  @doc """
  Walks a MetaAST tree and returns every Flutter widget class container found.

  ## Examples

      iex> ast =
      ...>   {:container, [container_type: :module, name: "app"], [
      ...>     {:container, [container_type: :class, name: "MyApp", parent: "StatelessWidget"], []}
      ...>   ]}
      iex> Metastatic.Adapters.Dart.Flutter.widgets(ast) |> Enum.map(&elem(&1, 1)[:name])
      ["MyApp"]
  """
  @spec widgets(term()) :: [{:container, keyword(), list()}]
  def widgets(ast) do
    {_ast, found} =
      Metastatic.AST.traverse(
        ast,
        [],
        fn
          {:container, _meta, _children} = node, acc -> {node, [node | acc]}
          node, acc -> {node, acc}
        end,
        fn node, acc -> {node, acc} end
      )

    Enum.reverse(found) |> Enum.filter(&widget?/1)
  end

  @doc """
  Returns the widget kind atom for a known Flutter base class name, or `nil`.

  ## Examples

      iex> Metastatic.Adapters.Dart.Flutter.classify_parent("StatelessWidget")
      {:ok, :stateless_widget}

      iex> Metastatic.Adapters.Dart.Flutter.classify_parent("Object")
      :not_a_widget
  """
  @spec classify_parent(String.t()) :: {:ok, atom()} | :not_a_widget
  def classify_parent(parent) when is_binary(parent) do
    cond do
      parent in @stateless -> {:ok, :stateless_widget}
      parent in @stateful -> {:ok, :stateful_widget}
      parent in @state -> {:ok, :state}
      parent in @inherited -> {:ok, :inherited_widget}
      parent in @render_object -> {:ok, :render_object_widget}
      true -> :not_a_widget
    end
  end

  def classify_parent(_), do: :not_a_widget
end
