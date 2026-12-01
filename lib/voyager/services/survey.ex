defmodule Voyager.Services.Survey do
  @moduledoc """
  The in-app user survey: its questions and answer labels, and submission
  through the Voyager website's `POST /api/survey`, the same endpoint the
  website's own survey form uses. The website owns the Google Form behind it.

  Answer labels must match the website's (`src/lib/survey.ts`), which drops
  any label it does not know.

  A successful `submit/1` stores `@version` under the `:survey_completed`
  setting; bump it when the questions change to ask everyone again.
  """

  alias Voyager.Settings
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  require Logger

  @version 1
  @completed_key :survey_completed
  @feedback_max_length 2_000
  @other_max_length 500
  @website_url Application.compile_env!(:voyager, :website_url)
  @page_url @website_url <> "/survey"
  @submit_url @website_url <> "/api/survey"
  @connect_timeout_ms 5_000
  # The website gives up on Google after 8 s.
  @receive_timeout_ms 10_000

  @questions [
    %{
      key: :rating,
      number: 1,
      type: :scale,
      required?: true,
      label: "How would you rate Voyager?",
      options: ~w(1 2 3 4 5),
      scale_labels: %{min: "Very poor", max: "Excellent"}
    },
    %{
      type: :heading,
      number: 2,
      label: "What keeps you from using Voyager more?",
      description: "Select all that apply."
    },
    %{
      key: :connection,
      type: :multiple,
      label: "Couldn't connect",
      options: [
        "I use my platform's CLI instead of SSH (Fly.io / Gigalixir)",
        "I use cloud CLI tools instead of SSH (AWS / GCP / Azure)",
        "I cannot connect to Kubernetes",
        "Connection setup didn't work (SSH / node name / cookie)",
        "My nodes run on OTP older than 27"
      ]
    },
    %{
      key: :features,
      type: :multiple,
      label: "Missing features",
      options: [
        "No cluster / multi-node view",
        "No logs",
        "No runtime charts",
        "No sockets / ports view",
        "No memory allocators view"
      ]
    },
    %{
      key: :reasons,
      other: :reasons_other,
      type: :multiple,
      label: "Other reasons",
      options: [
        "I rarely need to inspect a live node",
        "I'm happy with observer / LiveDashboard / recon",
        "Slow performance on large nodes",
        "Voyager license / pricing",
        "I use Windows"
      ]
    },
    %{
      key: :feedback,
      number: 3,
      type: :text,
      label: "Anything else you'd like to tell us?"
    }
  ]

  @typedoc """
  A question, or a `:heading` that only titles the questions after it. A
  `:multiple` question's `other`, when set, is the key of its free-text Other
  answer; it shares its heading's `number`.
  """
  @type question :: %{
          required(:type) => :heading | :scale | :multiple | :text,
          required(:label) => String.t(),
          optional(:key) => atom(),
          optional(:number) => pos_integer(),
          optional(:required?) => boolean(),
          optional(:options) => [String.t()],
          optional(:scale_labels) => %{min: String.t(), max: String.t()},
          optional(:other) => atom(),
          optional(:description) => String.t()
        }

  @typedoc "Answers by question key: a label, a list of labels, or free text."
  @type answers :: %{optional(atom()) => String.t() | [String.t()] | nil}

  @doc "Whether this version of the survey was sent; an older or unreadable stored value is not."
  @spec completed?() :: boolean()
  def completed?, do: Settings.get(@completed_key) == @version

  @spec questions() :: [question()]
  def questions, do: @questions

  @spec feedback_max_length() :: pos_integer()
  def feedback_max_length, do: @feedback_max_length

  @spec other_max_length() :: pos_integer()
  def other_max_length, do: @other_max_length

  @doc "The website's survey page, for opening in a browser."
  @spec page_url() :: String.t()
  def page_url, do: @page_url

  @doc """
  Posts `answers` to the website as JSON, with the app's `version`, `os`, and
  `install_id` only while telemetry is enabled. The website replies 200 with
  `{"ok": true}` only once Google recorded the response.

  On success, marks this version completed. A failed save is logged and still
  returns `:ok`, since the answers were recorded.
  """
  @spec submit(answers()) :: :ok | {:error, {:http_status, pos_integer()} | Exception.t()}
  def submit(answers) do
    opts =
      [
        json: payload(answers),
        connect_options: [timeout: @connect_timeout_ms],
        receive_timeout: @receive_timeout_ms
      ] ++ req_options()

    case Req.post(@submit_url, opts) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true}}} -> mark_completed()
      {:ok, %Req.Response{status: status}} -> failed({:http_status, status})
      {:error, exception} -> failed(exception)
    end
  end

  defp failed(reason) do
    Logger.warning("[survey] send failed: #{inspect(reason)}")
    {:error, reason}
  end

  defp mark_completed do
    case Settings.put(@completed_key, @version) do
      {:ok, _setting} ->
        :ok

      {:error, reason} ->
        Logger.warning("[survey] sent, but failed to save #{@completed_key}: #{inspect(reason)}")
        :ok
    end
  end

  defp payload(answers) do
    choices =
      for %{type: type, key: key} <- @questions,
          type in [:scale, :multiple],
          into: %{} do
        {key, List.wrap(answers[key])}
      end

    other =
      for %{other: other, key: key} <- @questions, into: %{}, do: {key, answers[other] || ""}

    %{choices: choices, other: other, feedback: answers[:feedback] || "", app: app_info()}
  end

  defp app_info do
    install_id = if Telemetry.enabled?(), do: InstallId.get(), else: ""
    %{version: Voyager.version(), os: os(), install_id: install_id}
  end

  defp os do
    case :os.type() do
      {:unix, :darwin} -> "macos"
      {_family, name} -> Atom.to_string(name)
    end
  end

  defp req_options, do: Application.get_env(:voyager, :survey_req_options, [])
end
