defmodule Metastatic.Adapters.CppFixtureTest do
  @moduledoc """
  Fixture corpus for the C++ adapter.

  Every `.cpp` file under `test/fixtures/cpp/` is parsed, abstracted to MetaAST,
  and checked for conformance. Fixtures that survive the full round-trip
  (from_meta → unparse → re-parse → to_meta) must produce structurally
  identical MetaAST (canonicalized, spans stripped).
  """
  use ExUnit.Case, async: true

  @moduletag :cpp

  alias Metastatic.AST
  alias Metastatic.Adapters.Cpp

  @fixtures_dir Path.expand("../../fixtures/cpp", __DIR__)
  @fixtures Path.wildcard(Path.join(@fixtures_dir, "*.cpp"))

  setup_all do
    unless Cpp.available?() do
      flunk("""
      The C++ bridge is not available, so the fixture corpus cannot run.

      Build it with:

          cd priv/parsers/cpp && make

      or install `metastatic-cpp-parser` on PATH.
      Requires LLVM/Clang development headers.
      """)
    end

    :ok
  end

  describe "parse" do
    for fixture <- @fixtures do
      @external_resource fixture
      name = Path.basename(fixture, ".cpp")

      test "#{name}.cpp parses without error" do
        source = File.read!(unquote(fixture))
        assert {:ok, native} = Cpp.parse(source), "#{unquote(name)}.cpp failed to parse"
        assert %{"kind" => "File"} = native
      end
    end
  end

  describe "to_meta conformance" do
    for fixture <- @fixtures do
      name = Path.basename(fixture, ".cpp")

      test "#{name}.cpp produces conforming MetaAST" do
        source = File.read!(unquote(fixture))
        assert {:ok, native} = Cpp.parse(source)
        assert {:ok, meta_ast, _metadata} = Cpp.to_meta(native)

        assert AST.conforms?(meta_ast),
               "#{unquote(name)}.cpp produced a non-conforming MetaAST:\n#{inspect(meta_ast, pretty: true, limit: 20)}"
      end
    end
  end

  describe "from_meta reification" do
    for fixture <- @fixtures do
      name = Path.basename(fixture, ".cpp")

      test "#{name}.cpp reifies back to source" do
        source = File.read!(unquote(fixture))
        assert {:ok, native} = Cpp.parse(source)
        assert {:ok, meta_ast, metadata} = Cpp.to_meta(native)
        assert {:ok, reified} = Cpp.from_meta(meta_ast, metadata)
        assert {:ok, printed} = Cpp.unparse(reified)
        assert is_binary(printed), "unparse should return a string"
        assert String.length(printed) > 0, "unparse produced empty output"
      end
    end
  end

  describe "round-trip equivalence" do
    for fixture <- @fixtures do
      name = Path.basename(fixture, ".cpp")

      test "#{name}.cpp round-trips through MetaAST" do
        source = File.read!(unquote(fixture))

        assert {:ok, native} = Cpp.parse(source)
        assert {:ok, meta_ast, metadata} = Cpp.to_meta(native)
        assert {:ok, reified} = Cpp.from_meta(meta_ast, metadata)
        assert {:ok, printed} = Cpp.unparse(reified)

        assert {:ok, reparsed} = Cpp.parse(printed),
               "#{unquote(name)}.cpp printed unparseable C++:\n#{printed}"

        assert {:ok, meta2, _} = Cpp.to_meta(reparsed)

        assert AST.canonicalize(meta2) == AST.canonicalize(meta_ast), """
        #{unquote(name)}.cpp changed structurally across the round-trip.

        --- printed ---
        #{printed}
        """
      end
    end
  end

  describe "corpus coverage" do
    test "has at least 15 fixtures" do
      count = length(@fixtures)

      assert count >= 15, "expected at least 15 C++ fixtures, found #{count}"
    end
  end
end
