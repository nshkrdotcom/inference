defmodule Inference.Adapters.Mock do
  @moduledoc """
  Deterministic adapter for tests and examples.
  """

  @behaviour Inference.Adapter
  @behaviour Inference.ExecutionAdapter

  alias Inference.{Client, Error, Request, Response, StreamEvent, Trace}

  @impl true
  def provider_kind, do: :model_endpoint

  @impl true
  def complete(%Client{} = client, %Request{} = request) do
    with :ok <- honors_response_format(client, request) do
      case Keyword.get(client.adapter_opts, :error) do
        nil -> {:ok, response(client, request)}
        %Error{} = error -> {:error, error}
        reason -> {:error, Error.provider_error(reason, adapter: __MODULE__)}
      end
    end
  end

  @impl true
  def stream(%Client{} = client, %Request{} = request) do
    {:ok,
     [
       %StreamEvent{type: :delta, data: Response.text(response(client, request))},
       %StreamEvent{type: :done, data: nil}
     ]}
  end

  @impl Inference.ExecutionAdapter
  def capabilities(_client, _operation), do: %{}

  @impl Inference.ExecutionAdapter
  def start(client, request, control) do
    id = request.id || "mock-#{System.unique_integer([:positive, :monotonic])}"

    case control.operation do
      :complete -> {:ok, completed_execution(id, complete(client, request), [])}
      :stream -> start_stream_execution(client, request, id)
    end
  end

  defp start_stream_execution(client, request, id) do
    with {:ok, events} <- stream(client, request) do
      {:ok, completed_execution(id, {:ok, nil}, events)}
    end
  end

  @impl Inference.ExecutionAdapter
  def cancel(%{terminal: terminal}, _reason, _timeout_ms),
    do: {:ok, {:already_decided, terminal.decision}}

  @impl Inference.ExecutionAdapter
  def await(%{terminal: terminal}, _timeout_ms), do: {:ok, terminal}

  @impl Inference.ExecutionAdapter
  def subscribe(%{events: [_ | _] = events}, consumer, delivery: :pull) do
    ref = make_ref()
    pid = spawn(fn -> deliver(events, consumer, Process.monitor(consumer), ref, 1) end)
    {:ok, %{ref: ref, delivery_pid: pid}}
  end

  def subscribe(_execution, _consumer, _opts),
    do: {:error, {:unsupported_capability, :stream}}

  @impl Inference.ExecutionAdapter
  def unsubscribe(%{ref: ref, delivery_pid: pid}) do
    send(pid, {:unsubscribe, ref})
    :ok
  end

  defp completed_execution(id, {status, result}, events) do
    decision = if status == :ok, do: :completed, else: :failed

    terminal = %{
      execution_id: id,
      decision: decision,
      reason: nil,
      result: result,
      cleanup: %{status: :clean, evidence: [], unresolved: []},
      usage: %{confidence: :unknown, input_tokens: nil, output_tokens: nil}
    }

    %{ref: %{terminal: terminal, events: events}, execution_id: id}
  end

  defp deliver([], _consumer, _monitor, _ref, _sequence), do: :ok

  defp deliver([event | rest], consumer, monitor, ref, sequence) do
    receive do
      {:inference_stream_demand, ^ref, ^consumer, 1} ->
        send(consumer, {:inference_stream, ref, sequence, event})
        deliver(rest, consumer, monitor, ref, sequence + 1)

      {:unsubscribe, ^ref} ->
        :ok

      {:DOWN, ^monitor, :process, ^consumer, _reason} ->
        :ok
    end
  end

  # The mock honors a declared JSON format only when the test explicitly
  # configured an object to return. It never fabricates structured output to
  # make a declared format look satisfied.
  defp honors_response_format(%Client{} = client, %Request{} = request) do
    cond do
      request.response_format in [nil, :text] ->
        :ok

      Keyword.has_key?(client.adapter_opts, :response_object) ->
        :ok

      true ->
        {:error,
         Error.response_format_unsupported(request.response_format,
           adapter: __MODULE__,
           message: "configure :response_object to exercise a JSON response format"
         )}
    end
  end

  defp mock_object(%Client{} = client, %Request{} = request) do
    if request.response_format in [nil, :text] do
      nil
    else
      Keyword.get(client.adapter_opts, :response_object)
    end
  end

  defp response(%Client{} = client, %Request{} = request) do
    text =
      Keyword.get_lazy(client.adapter_opts, :response_text, fn ->
        "mock response for: #{Request.user_prompt(request)}"
      end)

    usage = %{
      input_tokens: String.length(Request.to_prompt(request)),
      output_tokens: String.length(text)
    }

    metadata = Map.merge(client.metadata, request.metadata)

    Response.new(
      id: request.id || "mock-response",
      provider: client.provider || :mock,
      model: request.model || client.model || "mock",
      text: text,
      object: mock_object(client, request),
      usage: usage,
      finish_reason: :stop,
      metadata: metadata,
      trace:
        Trace.new(
          adapter: __MODULE__,
          provider: client.provider || :mock,
          model: request.model || client.model || "mock",
          backend: client.backend || :mock,
          usage: usage,
          finish_reason: :stop,
          metadata: metadata
        )
    )
  end
end
