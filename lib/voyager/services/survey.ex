defmodule Voyager.Services.Survey do
  @moduledoc """
  The in-app user survey. The Voyager website owns its questions and answer
  labels: `fetch/0` reads them from its `GET /api/survey`, and `submit/2`
  posts the answers to `POST /api/survey`, the endpoint its own survey form uses.

  A successful `submit/2` stores the survey's `version` under the
  `:survey_completed` setting; the website bumps it to ask everyone again.
  """

  alias Voyager.Settings
  alias Voyager.Telemetry
  alias Voyager.Telemetry.InstallId

  require Logger

  @completed_key :survey_completed
  @cache_key {__MODULE__, :survey}
  @survey_url Application.compile_env!(:voyager, :survey_url)
  @connect_timeout_ms 5_000
  @types %{"scale" => :scale, "multiple" => :multiple, "text" => :text}

  @typedoc """
  A question, or a `:heading` that only titles the `:multiple` questions after
  it. Top-level items have a `number`. A `:multiple` question with an
  `other_max_length` also takes a free-text Other answer.
  """
  @type question :: %{
          required(:type) => :heading | :scale | :multiple | :text,
          required(:label) => String.t(),
          optional(:id) => String.t(),
          optional(:number) => pos_integer() | nil,
          optional(:options) => [String.t()],
          optional(:scale_labels) => %{min: String.t(), max: String.t()},
          optional(:required?) => boolean(),
          optional(:other_max_length) => pos_integer() | nil,
          optional(:max_length) => pos_integer(),
          optional(:description) => String.t()
        }

  @type survey :: %{version: pos_integer(), questions: [question()]}

  @typedoc """
  Form params: `"choices"` maps a question id to a label or a list of labels,
  `"other"` maps one to Other text, and a `:text` question's id maps to text.
  """
  @type answers :: %{optional(String.t()) => term()}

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
    opts = [retry: false, connect_options: [timeout: @connect_timeout_ms]] ++ req_options()

    with {:ok, %Req.Response{status: 200, body: body}} <- Req.get(@survey_url, opts),
         {:ok, survey} <- parse(body) do
      :persistent_term.put(@cache_key, survey)
      {:ok, survey}
    else
      {:ok, %Req.Response{status: status}} -> forget({:http_status, status})
      {:error, reason} -> forget(reason)
    end
  end

  @doc "Whether this version of the survey was sent; an older or unreadable stored value is not."
  @spec completed?(pos_integer()) :: boolean()
  def completed?(version), do: Settings.get(@completed_key) == version

  @doc "The labels picked for a `:scale` or `:multiple` question, or the text of a `:text` one."
  @spec answer(answers(), question()) :: [String.t()] | String.t()
  def answer(answers, %{type: type, id: id}) when type in [:scale, :multiple],
    do: answers |> dig(["choices", id]) |> List.wrap() |> Enum.filter(&is_binary/1)

  def answer(answers, %{type: :text, id: id}), do: text(dig(answers, [id]))

  @doc "The Other text of a `:multiple` question."
  @spec other_answer(answers(), question()) :: String.t()
  def other_answer(answers, %{id: id}), do: text(dig(answers, ["other", id]))

  @doc """
  Posts the answers to `survey`'s questions to the website as JSON, with the
  app's `version`, `os`, and `install_id` only while telemetry is enabled. The
  website replies 200 with `{"ok": true}` only once the response is recorded.

  On success, marks `survey`'s version completed. A failed save is logged and
  still returns `:ok`, since the answers were recorded.
  """
  @spec submit(survey(), answers()) ::
          :ok | {:error, {:http_status, pos_integer()} | Exception.t()}
  def submit(survey, answers) do
    opts =
      [json: payload(survey.questions, answers), connect_options: [timeout: @connect_timeout_ms]] ++
        req_options()

    case Req.post(@survey_url, opts) do
      {:ok, %Req.Response{status: 200, body: %{"ok" => true}}} -> mark_completed(survey.version)
      {:ok, %Req.Response{status: status}} -> failed("send", {:http_status, status})
      {:error, exception} -> failed("send", exception)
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

  defp mark_completed(version) do
    with {:error, reason} <- Settings.put(@completed_key, version) do
      Logger.warning("[survey] sent, but failed to save #{@completed_key}: #{inspect(reason)}")
    end

    :ok
  end

  defp parse(%{"version" => version, "questions" => [_ | _] = items})
       when is_integer(version) and version > 0 do
    parsed = items |> Enum.with_index(1) |> Enum.map(fn {item, number} -> item(item, number) end)

    if Enum.all?(parsed),
      do: {:ok, %{version: version, questions: List.flatten(parsed)}},
      else: {:error, :invalid_survey}
  end

  defp parse(_body), do: {:error, :invalid_survey}

  defp item(
         %{"type" => "group", "label" => label, "hint" => hint, "questions" => [_ | _] = items},
         number
       )
       when is_binary(label) and is_binary(hint) do
    questions = Enum.map(items, &(match?(%{"type" => "multiple"}, &1) && question(&1, nil)))

    if Enum.all?(questions),
      do: [%{type: :heading, number: number, label: label, description: hint} | questions]
  end

  defp item(%{"type" => "multiple"}, _number), do: nil

  defp item(item, number) do
    question = question(item, number)
    question && [question]
  end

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
    other_max_length = item["otherMaxLength"]

    if strings?(options) and (other_max_length == nil or pos_integer?(other_max_length)),
      do: Map.merge(question, %{options: options, other_max_length: other_max_length})
  end

  defp fields(:text, %{"maxLength" => max_length}, question) do
    if pos_integer?(max_length), do: Map.put(question, :max_length, max_length)
  end

  defp fields(_type, _item, _question), do: nil

  defp strings?(list), do: is_list(list) and list != [] and Enum.all?(list, &is_binary/1)
  defp pos_integer?(value), do: is_integer(value) and value > 0

  defp payload(questions, answers) do
    choices =
      for %{type: type} = question <- questions,
          type in [:scale, :multiple],
          into: %{},
          do: {question.id, answer(answers, question)}

    other =
      for %{other_max_length: max_length} = question <- questions,
          max_length != nil,
          into: %{},
          do: {question.id, other_answer(answers, question)}

    texts =
      for %{type: :text} = question <- questions,
          into: %{},
          do: {question.id, answer(answers, question)}

    Map.merge(texts, %{"choices" => choices, "other" => other, "app" => app_info()})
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
