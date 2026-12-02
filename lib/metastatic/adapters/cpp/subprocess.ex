defmodule Metastatic.Adapters.Cpp.Subprocess do
  ## Copyright (c) 2026, Serge Aleynikov

  @moduledoc """
  Runs the libclang-based C++ parser bridge.

  Resolution prefers `priv/parsers/cpp/bin/metastatic-cpp-parser`, then
  `metastatic-cpp-parser` on PATH. Otherwise the bundled C++ sources are built
  once using Make and the system's LLVM/Clang development headers.
  """

  @behaviour Metastatic.Adapter.Bridge

  alias Metastatic.Adapter.Bridge
  alias Metastatic.{Priv, Subprocess}

  @binary "metastatic-cpp-parser"
  @source_dir "parsers/cpp"

  @impl true
  @spec parse(String.t()) :: {:ok, map()} | {:error, String.t()}
  def parse(source) when is_binary(source), do: run("parse", source, ".cpp")

  @impl true
  @spec unparse(map()) :: {:ok, String.t()} | {:error, String.t()}
  def unparse(ast) when is_map(ast) do
    with {:ok, json} <- Bridge.encode(ast), do: run("unparse", json, ".json")
  end

  @spec format(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def format(source) when is_binary(source), do: run("fmt", source, ".cpp")

  @spec selftest() :: {:ok, map()} | {:error, String.t()}
  def selftest, do: run("selftest", "", ".txt")

  @spec available?() :: boolean()
  def available?, do: prebuilt() != nil or buildable?()

  defp buildable? do
    make_executable() != nil and sources_present?() and clang_headers?()
  end

  defp clang_headers? do
    match?(
      {_, 0},
      System.cmd("sh", [
        "-c",
        "echo '#include <clang-c/Index.h>' | ${CXX:-c++} -fsyntax-only -x c++ - 2>/dev/null"
      ])
    )
  end

  defp run(mode, input, extension) do
    with {:ok, executable} <- executable(),
         {:ok, output} <-
           Subprocess.run(executable, [mode | include_args()], input,
             ext: extension,
             prefix: "metastatic_cpp"
           ) do
      Bridge.decode(output)
    end
  rescue
    error -> {:error, "C++ parser unavailable: #{Exception.message(error)}"}
  end

  defp include_args do
    Application.get_env(:metastatic, :cpp_include_paths, [])
    |> Enum.flat_map(fn path -> ["-I", path] end)
  end

  defp executable do
    case prebuilt() do
      nil -> build_bridge()
      path -> {:ok, path}
    end
  end

  defp prebuilt do
    bundled = Priv.parser_path("#{@source_dir}/bin/#{@binary}")

    if executable_file?(bundled),
      do: bundled,
      else: Priv.find_executable(@binary)
  end

  defp make_executable, do: Priv.find_executable("make")
  defp source_dir, do: Priv.parser_path(@source_dir)

  defp sources_present? do
    Enum.all?(["Makefile", "main.cpp"], fn name ->
      File.regular?(Path.join(source_dir(), name))
    end)
  end

  defp build_bridge do
    cond do
      make_executable() == nil ->
        {:error,
         "C++ parser unavailable: install `make` and LLVM/Clang dev headers, or put #{@binary} on PATH"}

      not sources_present?() ->
        {:error, "C++ parser sources are missing from #{source_dir()}; reinstall Metastatic"}

      not clang_headers?() ->
        {:error,
         "C++ parser unavailable: install LLVM/Clang dev headers (clang-c/Index.h), or put #{@binary} on PATH"}

      true ->
        do_build(make_executable(), source_dir())
    end
  end

  defp do_build(make, directory) do
    case System.cmd(make, ["-j"],
           cd: directory,
           env: Priv.subprocess_env(),
           stderr_to_stdout: true
         ) do
      {_, 0} ->
        path = Path.join(directory, "bin/#{@binary}")

        if executable_file?(path),
          do: {:ok, path},
          else: {:error, "C++ parser build succeeded but binary not found at #{path}"}

      {output, code} ->
        {:error, "C++ parser build failed (exit #{code}): #{String.trim(output)}"}
    end
  end

  defp executable_file?(path) do
    case File.stat(path) do
      {:ok, %{type: :regular, access: access}} when access in [:read, :read_write] -> true
      _ -> false
    end
  end
end
