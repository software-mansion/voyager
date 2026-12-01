defmodule Voyager.Services.Kubectl do
  @moduledoc false

  alias Voyager.Services.Kubectl.PortForward

  @timeout 15_000
  @max_output 2_000_000
  @max_message 300
  @name_re ~r/\A[a-z0-9]([-a-z0-9.]{0,251}[a-z0-9])?\z/

  @type context :: %{name: String.t(), namespace: String.t()}

  @spec available?() :: boolean()
  def available?, do: match?({:ok, _}, executable())

  @spec contexts() :: {:ok, [context()], String.t() | nil} | {:error, term()}
  def contexts do
    with {:ok, config} <- run_json(["config", "view", "-o", "json"]) do
      contexts =
        for %{"name" => name} = entry <- List.wrap(config["contexts"]), is_binary(name) do
          %{name: name, namespace: context_namespace(entry)}
        end

      {:ok, contexts, config["current-context"]}
    end
  end

  @spec namespaces(String.t()) :: {:ok, [String.t()]} | {:error, term()}
  def namespaces(context) do
    with {:ok, output} <- run(["get", "namespaces", "-o", "name", "--context=" <> context]) do
      {:ok, for("namespace/" <> name <- String.split(output, "\n", trim: true), do: name)}
    end
  end

  @spec pods(String.t(), String.t()) ::
          {:ok, [%{name: String.t(), phase: String.t()}]} | {:error, term()}
  def pods(context, namespace) do
    with :ok <- validate_name(namespace),
         {:ok, list} <-
           run_json([
             "get",
             "pods",
             "-o",
             "json",
             "--context=" <> context,
             "--namespace=" <> namespace
           ]) do
      pods =
        for %{"metadata" => %{"name" => name}} = item <- List.wrap(list["items"]) do
          %{name: name, phase: pod_phase(item)}
        end

      {:ok, pods}
    end
  end

  @spec port_forward(String.t(), String.t(), String.t(), :inet.port_number()) ::
          {:ok, pid(), :inet.port_number()} | {:error, term()}
  def port_forward(context, namespace, pod, remote_port) do
    with :ok <- validate_name(namespace),
         :ok <- validate_name(pod),
         {:ok, kubectl} <- executable() do
      args = [
        "port-forward",
        "--context=" <> context,
        "--namespace=" <> namespace,
        "--address=127.0.0.1",
        "pod/" <> pod,
        ":#{remote_port}"
      ]

      PortForward.start(kubectl, args, self())
    end
  end

  @spec truncate(String.t()) :: String.t()
  def truncate(output), do: output |> String.trim() |> String.slice(0, @max_message)

  defp run(args) do
    with {:ok, kubectl} <- executable() do
      task = Task.async(fn -> System.cmd(kubectl, args, stderr_to_stdout: true) end)

      case Task.yield(task, @timeout) || Task.shutdown(task, :brutal_kill) do
        {:ok, {output, 0}} when byte_size(output) <= @max_output -> {:ok, output}
        {:ok, {_output, 0}} -> {:error, :kubectl_output_too_large}
        {:ok, {output, _status}} -> {:error, kubectl_error(output)}
        _ -> {:error, :kubectl_timeout}
      end
    end
  end

  defp run_json(args) do
    with {:ok, output} <- run(args) do
      case Jason.decode(output) do
        {:ok, %{} = json} -> {:ok, json}
        _ -> {:error, {:kubectl, truncate(output)}}
      end
    end
  end

  defp kubectl_error(output) do
    message = truncate(output)
    if message =~ ~r/forbidden/i, do: {:kubectl_forbidden, message}, else: {:kubectl, message}
  end

  defp executable do
    case System.find_executable("kubectl") do
      nil -> {:error, :kubectl_not_found}
      path -> {:ok, path}
    end
  end

  defp validate_name(name) do
    if Regex.match?(@name_re, name), do: :ok, else: {:error, {:invalid_kubernetes_name, name}}
  end

  defp context_namespace(%{"context" => %{"namespace" => namespace}})
       when is_binary(namespace) and namespace != "",
       do: namespace

  defp context_namespace(_entry), do: "default"

  defp pod_phase(%{"status" => %{"phase" => phase}}) when is_binary(phase), do: phase
  defp pod_phase(_item), do: "Unknown"
end
