defmodule Voyager.Schemas.TraceEvent do
  @moduledoc """
  Ecto schema for a traced call, return or exception of a `Voyager.Schemas.TraceSession`.
  `pid`, `process`, `args`, `value` and a call's match spec `message` are
  `Voyager.StoredTerm.encode/1` binaries, so they load back as the traced terms; `search_text`
  holds them and the MFA inspected, for search.
  `returns` is `false` on a call that traces no return in a session that traces them.
  Shares `seq` with `Voyager.Schemas.TraceSessionEvent`.
  """

  use Ecto.Schema

  @term_fields [:args, :value, :message]

  @type t :: %__MODULE__{
          __meta__: Ecto.Schema.Metadata.t(),
          id: pos_integer() | nil,
          session_id: pos_integer() | nil,
          seq: non_neg_integer() | nil,
          at: DateTime.t() | nil,
          type: :call | :return | :exception | nil,
          pid: binary() | nil,
          process: binary() | nil,
          module: String.t() | nil,
          function: String.t() | nil,
          arity: non_neg_integer() | nil,
          args: binary() | nil,
          value: binary() | nil,
          message: binary() | nil,
          truncated: boolean() | nil,
          duration_us: non_neg_integer() | nil,
          returns: boolean() | nil,
          search_text: String.t() | nil
        }

  schema "trace_events" do
    belongs_to :session, Voyager.Schemas.TraceSession
    field :seq, :integer
    field :at, :utc_datetime_usec
    field :type, Ecto.Enum, values: [:call, :return, :exception]
    field :pid, :binary
    field :process, :binary
    field :module, :string
    field :function, :string
    field :arity, :integer
    field :args, :binary
    field :value, :binary
    field :message, :binary
    field :truncated, :boolean
    field :duration_us, :integer
    field :returns, :boolean
    field :search_text, :string
  end

  @spec term_fields() :: [:args | :value | :message]
  def term_fields, do: @term_fields
end
