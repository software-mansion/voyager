defmodule Voyager.Services.Survey do
  @moduledoc """
  The in-app user survey. The Voyager website owns its questions and answer
  labels: `fetch/0` reads them from its `GET /api/survey`, and `submit/2`
  posts the answers to `POST /api/survey`, the endpoint its own survey form uses.

  The `:survey` setting holds the survey's `version` and its `state/1`, which
  only moves forward through `advance/2`. The website bumps the version to ask
  everyone again.
  """

  alias Voyager.Settings
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  require Logger

  @state_key :survey
  @states ~w(new nudged prompted dismissed completed)
  @cache_key {__MODULE__, :survey}
  @offer_key {__MODULE__, :offered}
  @survey_url Application.compile_env!(:voyager, :survey_url)
  @connect_timeout_ms 5_000
  @types %{"scale" => :scale, "multiple" => :multiple, "text" => :text}

  @typedoc "A question. A `:multiple` question's `max` caps its picks."
  @type question :: %{
          required(:type) => :scale | :multiple | :text,
          required(:id) => String.t(),
          required(:number) => pos_integer(),
          required(:label) => String.t(),
          optional(:options) => [String.t()],
          optional(:scale_labels) => %{min: String.t(), max: String.t()},
          optional(:required?) => boolean(),
          optional(:max) => pos_integer() | nil,
          optional(:max_length) => pos_integer()
        }

  @type survey :: %{version: pos_integer(), questions: [question()]}

  @typedoc """
  Form params: `"choices"` maps a question id to a label or a list of labels,
  and a `:text` question's id maps to text.
  """
  @type answers :: %{optional(String.t()) => term()}

  @typedoc "One of, in order: new, nudged, prompted, dismissed, completed."
  @type state :: String.t()

  @doc "The survey from the last `fetch/0` of this run, nil when that one failed."
  @spec cached() :: survey() | nil
  def cached do
    survey = :persistent_term.get(@cache_key, nil)
    if is_map(survey), do: survey
  end

  @doc "Whether `fetch/0` has returned this run, successfully or not."
  @spec fetched?() :: boolean()
  def fetched?, do: :persistent_term.get(@cache_key, nil) != nil

  @doc "Fetches the survey from the website and caches it for `cached/0`, which returns nil after a failure."
  @spec fetch() ::
          {:ok, survey()}
          | {:error, {:http_status, pos_integer()} | :invalid_survey | Exception.t()}
  def fetch do
    opts = [connect_options: [timeout: @connect_timeout_ms]] ++ req_options()

    with {:ok, %Req.Response{status: 200, body: body}} <- Req.get(@survey_url, opts),
         {:ok, survey} <- parse(body) do
      :persistent_term.put(@cache_key, survey)
      {:ok, survey}
    else
      {:ok, %Req.Response{status: status}} -> forget({:http_status, status})
      {:error, reason} -> forget(reason)
    end
  end

  @doc "The stored state of this survey version; nothing stored, or another version's, is `\"new\"`."
  @spec state(pos_integer()) :: state()
  def state(version) do
    case Settings.get(@state_key) do
      %{version: ^version, state: state} when state in @states -> state
      _other -> "new"
    end
  end

  @doc """
  Moves the state of `version` forward to `state`, keeping a later stored one,
  and returns the state in effect. A failed save is logged and keeps the stored one.
  """
  @spec advance(pos_integer(), state()) :: state()
  def advance(version, state) when state in @states do
    current = state(version)

    with true <- rank(state) > rank(current),
         {:ok, _setting} <- Settings.put(@state_key, %{version: version, state: state}) do
      state
    else
      false ->
        current

      {:error, reason} ->
        Logger.warning("[survey] failed to save #{@state_key}: #{inspect(reason)}")
        current
    end
  end

  @doc "What the survey button shows in `state`: it bumps while nudged, until the survey is first opened."
  @spec nudge(state()) :: :none | :dot | :bump
  def nudge("nudged"), do: :bump
  def nudge("completed"), do: :none
  def nudge(_state), do: :dot

  @doc "Whether the popup still opens by itself for `version`: it hasn't been shown yet."
  @spec prompt?(pos_integer()) :: boolean()
  def prompt?(version), do: state(version) in ~w(new nudged)

  @doc """
  Whether the connect page opens `version`'s survey: it is `"nudged"` or
  `"prompted"`, and the connect page hasn't shown it this app run (`mark_offered/0`).
  """
  @spec offer?(pos_integer()) :: boolean()
  def offer?(version),
    do: state(version) in ~w(nudged prompted) and not :persistent_term.get(@offer_key, false)

  @doc "Records that the connect page showed the survey, so `offer?/1` is false for the rest of the run."
  @spec mark_offered() :: :ok
  def mark_offered, do: :persistent_term.put(@offer_key, true)

  @doc """
  `answers` with each `:multiple` question's picks cut to its `max`, keeping
  those already in `previous` first, so the extra picks are the ones dropped.
  """
  @spec cap_picks(survey(), answers(), answers()) :: answers()
  def cap_picks(survey, answers, previous) do
    for %{type: :multiple, max: max} = question <- survey.questions,
        picks <- [answer(answers, question)],
        max != nil and length(picks) > max,
        reduce: answers do
      capped ->
        {kept, added} = Enum.split_with(picks, &(&1 in answer(previous, question)))
        put_in(capped, ["choices", question.id], Enum.take(kept ++ added, max))
    end
  end

  @doc "The labels picked for a choice question, or the text of a `:text` one."
  @spec answer(answers(), question()) :: [String.t()] | String.t()
  def answer(answers, %{type: type, id: id}) when type in [:scale, :multiple],
    do: answers |> dig(["choices", id]) |> List.wrap() |> Enum.filter(&is_binary/1)

  def answer(answers, %{type: :text, id: id}), do: text(dig(answers, [id]))

  @doc """
  Posts the answers to `survey`'s questions to the website as JSON, with the
  app's `version`, `os`, and `install_id` only while telemetry is enabled. The
  website replies 200 with `{"ok": true}` only once the response is recorded.

  On success, advances `survey`'s version to `"completed"`, which still returns
  `:ok` when that save fails, since the answers were recorded.
  """
  @spec submit(survey(), answers()) ::
          :ok | {:error, {:http_status, pos_integer()} | Exception.t()}
  def submit(survey, answers) do
    opts =
      [json: payload(survey.questions, answers), connect_options: [timeout: @connect_timeout_ms]] ++
        req_options()

    case Req.post(@survey_url, opts) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true}}} ->
        advance(survey.version, "completed")
        :ok

      {:ok, %Req.Response{status: status}} ->
        failed("send", {:http_status, status})

      {:error, exception} ->
        failed("send", exception)
    end
  end

  defp failed(action, reason) do
    Logger.warning("[survey] #{action} failed: #{inspect(reason)}")
    {:error, reason}
  end

  defp forget(reason) do
    :persistent_term.put(@cache_key, :failed)
    failed("fetch", reason)
  end

  defp rank(state), do: Enum.find_index(@states, &(&1 == state))

  defp parse(%{"version" => version, "questions" => [_ | _] = items})
       when is_integer(version) and version > 0 do
    questions =
      items |> Enum.with_index(1) |> Enum.map(fn {item, number} -> question(item, number) end)

    if Enum.all?(questions),
      do: {:ok, %{version: version, questions: questions}},
      else: {:error, :invalid_survey}
  end

  defp parse(_body), do: {:error, :invalid_survey}

  defp question(%{"type" => type, "id" => id, "label" => label} = item, number)
       when is_map_key(@types, type) and is_binary(id) and is_binary(label) do
    if id =~ ~r/\A[a-z_]+\z/ do
      fields(@types[type], item, %{type: @types[type], id: id, number: number, label: label})
    end
  end

  defp question(_item, _number), do: nil

  defp fields(
         :scale,
         %{"options" => options, "lowLabel" => min, "highLabel" => max} = item,
         question
       )
       when is_binary(min) and is_binary(max) do
    if strings?(options) do
      Map.merge(question, %{
        options: options,
        scale_labels: %{min: min, max: max},
        required?: item["required"] == true
      })
    end
  end

  defp fields(:multiple, %{"options" => options} = item, question) do
    max = item["max"]

    if strings?(options) and optional_pos_integer?(max),
      do: Map.merge(question, %{options: options, max: max})
  end

  defp fields(:text, %{"maxLength" => max_length}, question) do
    if pos_integer?(max_length), do: Map.put(question, :max_length, max_length)
  end

  defp fields(_type, _item, _question), do: nil

  defp strings?(list), do: is_list(list) and list != [] and Enum.all?(list, &is_binary/1)
  defp pos_integer?(value), do: is_integer(value) and value > 0
  defp optional_pos_integer?(value), do: value == nil or pos_integer?(value)

  defp payload(questions, answers) do
    choices =
      for %{type: type} = question <- questions,
          type in [:scale, :multiple],
          into: %{},
          do: {question.id, answer(answers, question)}

    texts =
      for %{type: :text} = question <- questions,
          into: %{},
          do: {question.id, answer(answers, question)}

    Map.merge(texts, %{"choices" => choices, "app" => app_info()})
  end

  # Raw params reach here unchanged, so a tampered value may not be a map or a string.
  defp dig(%{} = map, [key | path]), do: dig(Map.get(map, key), path)
  defp dig(value, []), do: value
  defp dig(_value, _path), do: nil

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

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
