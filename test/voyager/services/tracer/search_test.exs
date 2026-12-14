defmodule Voyager.Services.Tracer.SearchTest do
  use ExUnit.Case, async: true

  alias Voyager.Services.Tracer.Search

  @entry %{kind: :trace, seq: 0, pid: nil, process: nil, mfa: {Date, :leap_year?, 1}}

  describe "text/1" do
    test "joins the pid, process, mfa, args and value in Elixir and Erlang syntax" do
      entry = %{@entry | pid: :c.pid(0, 1, 0), process: :my_server}

      assert Search.text(Map.put(entry, :args, [2024])) ==
               "#PID<0.1.0> :my_server Date.leap_year?/1 (2024)\n" <>
                 "<0.1.0> my_server 'Elixir.Date':'leap_year?'/1 (2024)"

      assert Search.text(Map.put(entry, :value, true)) ==
               "#PID<0.1.0> :my_server Date.leap_year?/1 true\n" <>
                 "<0.1.0> my_server 'Elixir.Date':'leap_year?'/1 true"
    end

    test "holds a call's match spec message" do
      text = Search.text(Map.put(@entry, :message, {:data, 1}))

      assert text =~ "{:data, 1}"
      assert text =~ "{data, 1}"
    end

    test "matches a term copied from a row in Erlang syntax" do
      text = Search.text(Map.put(@entry, :args, [{:ok, "voyager", %{a: 1}}]))

      assert text =~ ~S({ok, <<"voyager">>, #{a => 1}})
    end

    test "writes a struct as its row shows it, and as a map in Erlang syntax" do
      text = Search.text(Map.put(@entry, :args, [~D[2024-01-01]]))

      assert text =~ "(~D[2024-01-01])"
      assert text =~ "year => 2024"
    end

    test "writes a call's arguments one by one, as its row does" do
      text = Search.text(Map.put(@entry, :args, [65, ~c"hi"]))

      assert text =~ ~S|(65, ~c"hi")|
      assert text =~ ~S|(65, "hi")|
      refute text =~ ~S|~c"A|
    end

    test "keeps each syntax on one line, whatever newlines the terms hold" do
      text = Search.text(Map.put(@entry, :args, ["a\nb", ~c"c\nd", :"e\nf"]))

      assert [_elixir, _erlang] = String.split(text, "\n")
    end

    test "writes every pid as <0.X.Y> whatever its node, however deep" do
      text =
        Search.text(%{@entry | pid: remote_pid(1)} |> Map.put(:args, [%{from: remote_pid(2)}]))

      assert text ==
               "#PID<0.1.0> nil Date.leap_year?/1 (%{from: #PID<0.2.0>})\n" <>
                 ~S"<0.1.0> nil 'Elixir.Date':'leap_year?'/1 (#{from => <0.2.0>})"
    end

    test "does not truncate long terms" do
      assert Search.text(Map.put(@entry, :args, [Enum.to_list(1..100)])) =~ "100]"
    end
  end

  describe "query/1" do
    test "folds the pids a user may paste to <0.X.Y> whatever their node" do
      assert Search.query("from #PID<7.1.0> to <8.2.0>, not <7.3") ==
               "from #PID<0.1.0> to <0.2.0>, not <7.3"
    end

    test "leaves other text alone" do
      assert Search.query("a_b %") == "a_b %"
    end
  end

  describe "filter/4" do
    setup do
      entries =
        for {args, seq} <- Enum.with_index(["HeLLo c", "other", "hello b", "hello a"]) do
          @entry
          |> Map.put(:seq, 3 - seq)
          |> Map.put(:args, [args])
        end

      %{entries: entries ++ [%{kind: :started, seq: 4, origin: :ui}]}
    end

    test "folds ASCII case only and skips non-trace entries", %{entries: entries} do
      assert %{entries: [%{seq: 3}, %{seq: 1}, %{seq: 0}], total: 3} =
               Search.filter(entries, "hello", :elixir, limit: 10)

      assert %{entries: [], total: 0} = Search.filter(entries, "started", :elixir, limit: 10)

      assert %{entries: [%{seq: 3}], total: 1} =
               Search.filter(entries, "LO C", :elixir, limit: 10)
    end

    test "matches only the line in the given syntax", %{entries: entries} do
      assert %{total: 0} = Search.filter(entries, ~S|(<<"hello|, :elixir, limit: 10)
      assert %{total: 3} = Search.filter(entries, ~S|(<<"hello|, :erlang, limit: 10)
      assert %{total: 0} = Search.filter(entries, "Elixir.Date", :elixir, limit: 10)
    end

    test "pages below :before, counting every match on the first page", %{entries: entries} do
      assert %{entries: [%{seq: 3}, %{seq: 1}], total: 3} =
               Search.filter(entries, "hello", :elixir, limit: 2)

      assert %{entries: [%{seq: 1}, %{seq: 0}], total: nil} =
               Search.filter(entries, "hello", :elixir, before: 3, limit: 2)

      assert %{entries: [], total: nil} =
               Search.filter(entries, "hello", :elixir, before: 0, limit: 2)
    end
  end

  defp remote_pid(id),
    do: :erlang.binary_to_term(<<131, 88, 100, 0, 8, "far@host", id::32, 0::32, 0::32>>)
end
