defmodule Voyager.MCP.Tools.EtsList do
  @moduledoc """
  Lists ETS tables on the connected node, ranked by one attribute.

  Only metadata is read -- never table contents -- so payload size is bounded by
  `limit`. Private tables are included, the ones holding the node's cookies are not.
  `total` is the count of listable tables before `search` and `limit`. `memory` is in
  bytes, `size` is row count.

  Pass the `id` string (never the `name`) to other ETS tools (`ets_read_table_chunk`,
  `ets_search_table`). Unnamed tables (`named_table: false`) can only be accessed
  via their `#Reference<...>` handle; referencing them by name fails.
  """

  use Anubis.Server.Component, type: :tool

  alias Voyager.MCP.Tools.HiddenProcesses
  alias Voyager.MCP.Tools.Remote
  alias Voyager.Services.Ets
  alias Voyager.Services.Ets.TableId

  @sortable ~w(memory size name)

  schema do
    field :limit, :integer,
      default: 25,
      min: 1,
      max: 200,
      description: "How many tables to return."

    field :sort_by, :enum,
      values: @sortable,
      default: "memory",
      description: "Attribute to rank on."

    field :direction, :enum,
      values: ~w(desc asc),
      default: "desc",
      description: "`desc` ranks largest first, `asc` smallest first."

    field :search, :string, description: "Case-insensitive filter on the table name or id."
  end

  @impl true
  def execute(params, frame) do
    Remote.reply(&list(&1, params), frame)
  end

  defp list(node, params) do
    with {:ok, hidden} <- HiddenProcesses.pids(node),
         {:ok, tables} <- Ets.Remote.list(node) do
      tables = Enum.reject(tables, &(&1.owner in hidden))
      direction = if params.direction == "asc", do: :asc, else: :desc

      ranked =
        tables
        |> filter(Map.get(params, :search))
        |> Enum.sort_by(&sort_key(&1, params.sort_by), direction)
        |> Enum.take(params.limit)

      {:ok, %{total: length(tables), tables: ranked}}
    end
  end

  defp sort_key(table, "name"), do: table.name
  defp sort_key(table, "memory"), do: table.memory
  defp sort_key(table, "size"), do: table.size

  defp filter(tables, search) when search in [nil, ""], do: tables

  defp filter(tables, search) do
    needle = String.downcase(search)

    Enum.filter(tables, fn table ->
      String.contains?(String.downcase(TableId.display(table.id)), needle) or
        String.contains?(String.downcase(Atom.to_string(table.name)), needle)
    end)
  end
end
