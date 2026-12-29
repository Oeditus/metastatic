defmodule Metastatic.Adapters.Dart.Subprocess do
  @moduledoc """
  Runs the Dart parser bridge.

  The bridge is a Dart program under `priv/parsers/dart/` that uses
  `package:analyzer` to parse Dart source into the M1 JSON tree and
  `package:dart_style` to print reified trees back to source.

  Resolution prefers `metastatic-dart-bridge` on `PATH`, then the bundled
  script compiled to a kernel snapshot in the user's cache directory. The
  snapshot is built once and keyed by a digest of the Dart SDK path and the
  bridge's source contents, so source edits invalidate it automatically.

  Compiling to a snapshot matters: `dart run bin/bridge.dart` recompiles
  `package:analyzer` on *every* invocation (about seven seconds each), while
  running the snapshot is roughly forty times faster. A missing SDK or an
  unresolvable package set degrades to `{:error, reason}` — never a raise or
  a hang.
  """

  @behaviour Metastatic.Adapter.Bridge

  alias Metastatic.Adapter.Bridge
  alias Metastatic.Adapter.Bridge.Cache
  alias Metastatic.{Priv, Subprocess}

  @binary "metastatic-dart-bridge"
  @source_dir "parsers/dart"
  @entry "bin/bridge.dart"
  @snapshot "metastatic-dart-bridge.dill"

  @doc """
  Parses Dart source into an M1 map.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.Subprocess.parse("42")
      iex> ast["kind"]
      "IntegerLiteral"
  """
  @impl true
  @spec parse(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse(source) when is_binary(source), do: run("parse", source, ".dart")

  @doc """
  Prints a native Dart AST.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.Subprocess.parse("42")
      iex> Metastatic.Adapters.Dart.Subprocess.unparse(ast)
      {:ok, "42"}
  """
  @impl true
  @spec unparse(term()) :: {:ok, String.t()} | {:error, String.t()}
  def unparse(ast) do
    with {:ok, json} <- Bridge.encode(ast), do: run("unparse", json, ".json")
  end

  @doc """
  Runs the bridge's native parse/print self-test.

  ## Examples

      iex> {:ok, ast} = Metastatic.Adapters.Dart.Subprocess.selftest()
      iex> ast["kind"]
      "CompilationUnit"
  """
  @spec selftest() :: {:ok, map()} | {:error, String.t()}
  def selftest, do: run("selftest", "", ".txt")

  @doc """
  Checks whether the bridge script and the Dart SDK are present.

  Does not resolve packages or guarantee the toolchain works.

  ## Examples

      iex> is_boolean(Metastatic.Adapters.Dart.Subprocess.available?())
      true
  """
  @spec available?() :: boolean()
  def available?, do: prebuilt() != nil or (dart_executable() != nil and sources_present?())

  defp run(mode, input, extension) do
    with {:ok, executable, args} <- invocation(),
         {:ok, output} <-
           Subprocess.run(executable, args ++ [mode], input,
             ext: extension,
             prefix: "metastatic_dart"
           ) do
      Bridge.decode(output)
    end
  rescue
    error -> {:error, "Dart parser unavailable: #{Exception.message(error)}"}
  end

  # Returns `{:ok, executable, args}` where the mode is appended by the caller.
  defp invocation do
    case prebuilt() do
      nil -> snapshot_invocation()
      path -> {:ok, path, []}
    end
  end

  defp prebuilt do
    bundled = Priv.parser_path("#{@source_dir}/#{@binary}")
    if Cache.executable_file?(bundled), do: bundled, else: Priv.find_executable(@binary)
  end

  # Runs the bridge from a kernel snapshot compiled once into the user cache.
  #
  # `dart run bin/bridge.dart` recompiles the whole `package:analyzer`
  # dependency graph on every invocation, which costs roughly seven seconds
  # per parse. A kernel snapshot is compiled once (about three seconds) and
  # then runs in about 0.2 seconds.
  defp snapshot_invocation do
    cond do
      dart_executable() == nil ->
        {:error, "Dart parser unavailable: install the Dart SDK, or put #{@binary} on PATH"}

      not sources_present?() ->
        {:error, "Dart parser sources are missing from #{source_dir()}; reinstall Metastatic"}

      true ->
        with {:ok, snapshot} <- snapshot(dart_executable(), source_dir()) do
          {:ok, dart_executable(), [snapshot]}
        end
    end
  end

  # Compiles the bridge to a kernel snapshot in the user cache, keyed by the
  # Dart SDK path and the bridge's source contents so that either changing
  # invalidates the snapshot.
  #
  # `fetch_or_build_file/4` is used rather than `fetch_or_build/4`: a kernel
  # snapshot is a data file the `dart` VM reads, not an executable, and
  # `dart compile kernel` writes it without an execute bit. Checking for one
  # made every call a cache miss and recompiled on each parse.
  defp snapshot(dart, directory) do
    Cache.fetch_or_build_file(:dart, @snapshot, [dart, source_digest(directory)], fn temporary ->
      case System.cmd(dart, ["compile", "kernel", @entry, "-o", temporary],
             cd: directory,
             env: Priv.subprocess_env([]),
             stderr_to_stdout: true
           ) do
        {_, 0} ->
          :ok

        {output, code} ->
          {:error, "Dart parser build failed (exit #{code}): #{String.trim(output)}"}
      end
    end)
  end

  # The contents of every Dart source the bridge is built from, in a stable
  # order, so the cache key changes when any of them does.
  defp source_digest(directory) do
    [
      "pubspec.yaml",
      @entry
      | Path.wildcard(Path.join(directory, "lib/*.dart"))
        |> Enum.map(&Path.relative_to(&1, directory))
    ]
    |> Enum.uniq()
    |> Enum.map(fn name -> Path.join(directory, name) end)
    |> Enum.flat_map(fn path ->
      case File.read(path) do
        {:ok, contents} -> [[Path.basename(path), 0, contents, 0]]
        {:error, _} -> []
      end
    end)
  end

  defp dart_executable, do: Priv.find_executable("dart")
  defp source_dir, do: Priv.parser_path(@source_dir)

  defp sources_present? do
    Enum.all?(["pubspec.yaml", @entry], fn name ->
      File.regular?(Path.join(source_dir(), name))
    end)
  end
end
