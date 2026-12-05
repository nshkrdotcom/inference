defmodule Inference.Execution do
  @moduledoc """
  Opaque reference returned when an adapter admits a logical execution.

  The adapter retains ownership and any settlement state.
  """

  alias Inference.{
    Client,
    Error,
    ExecutionAdapter,
    ExecutionStream,
    GovernedAuthority,
    Locality,
    ManagedResult,
    Request
  }

  @callback_requirements ExecutionAdapter.behaviour_info(:callbacks)
  @control_keys [
    :execution_timeout_ms,
    :cleanup_timeout_ms,
    :parent_scope,
    :required_stop_evidence
  ]
  @default_timeout_ms 30_000
  @default_cleanup_timeout_ms 5_000

  @derive {Inspect, only: [:id]}
  @enforce_keys [:adapter, :ref, :id]
  defstruct [:adapter, :ref, :id, managed?: false]
  @opaque t :: %__MODULE__{adapter: module(), ref: term(), id: binary(), managed?: boolean()}

  @doc false
  def start(%Client{} = client, input, opts, operation) do
    managed? = GovernedAuthority.governed?(client)

    with {:ok, control} <- control(opts, operation),
         {:ok, request} <- Request.new(input, Keyword.drop(opts, @control_keys)),
         :ok <- ensure_no_request_controls(request),
         :ok <- GovernedAuthority.reject_direct_request_options(client, request),
         :ok <- Locality.enforce(client, request, opts),
         :ok <- Client.validate_adapter_kind(client),
         :ok <- ensure_lifecycle(client.adapter),
         :ok <- ensure_stop_capabilities(client, control),
         {:ok, %{ref: ref, execution_id: id}} when is_binary(id) and byte_size(id) > 0 <-
           client.adapter.start(client, %{request | stream?: operation == :stream}, control) do
      {:ok, %__MODULE__{adapter: client.adapter, ref: ref, id: id, managed?: managed?}}
    else
      {:error, %Error{}} = error -> ManagedResult.sanitize(error, client)
      {:error, _reason} when managed? -> {:error, :managed_adapter_error}
      {:error, _reason} = error -> error
      _invalid -> {:error, :invalid_reply}
    end
  rescue
    exception ->
      {:error, Error.adapter_exception(exception, adapter: client.adapter)}
      |> ManagedResult.sanitize(client)
  end

  @doc "Requests stop and waits for the adapter's acknowledgment."
  def cancel(%__MODULE__{} = execution, reason) when is_atom(reason) do
    cancel(execution, reason, @default_cleanup_timeout_ms)
  end

  @doc "Waits for settlement without changing the execution."
  def await(%__MODULE__{}, 0), do: {:error, :wait_timeout}

  def await(%__MODULE__{} = execution, timeout_ms)
      when is_integer(timeout_ms) and timeout_ms > 0 do
    case execution.adapter.await(execution.ref, timeout_ms) do
      {:ok, %{execution_id: id}} = reply when id == execution.id ->
        ManagedResult.sanitize_execution_terminal(reply, execution.managed?)

      {:error, _reason} = error ->
        ManagedResult.sanitize_execution_terminal(error, execution.managed?)

      _invalid_reply ->
        {:error, :invalid_reply}
    end
  end

  @doc "Requests stop and awaits settlement within one caller deadline."
  def close(%__MODULE__{} = execution, reason, timeout_ms)
      when is_atom(reason) and is_integer(timeout_ms) and timeout_ms >= 0 do
    deadline = System.monotonic_time(:millisecond) + timeout_ms

    with {:ok, _acceptance} <- cancel(execution, reason, remaining_ms(deadline)) do
      await(execution, remaining_ms(deadline))
    end
  end

  @doc "Enumerates bounded events from the adapter's execution subscription."
  def stream_events(%__MODULE__{} = execution) do
    ExecutionStream.enumerable(execution.adapter, execution.ref)
    |> ManagedResult.sanitize_execution_stream(execution.managed?)
  end

  defp cancel(_execution, _reason, 0), do: {:error, :wait_timeout}

  defp cancel(execution, reason, timeout_ms) do
    execution.adapter.cancel(execution.ref, reason, timeout_ms)
    |> ManagedResult.sanitize_execution_reply(execution.managed?)
  end

  defp control(opts, operation) do
    execution_timeout_ms = Keyword.get(opts, :execution_timeout_ms, @default_timeout_ms)
    cleanup_timeout_ms = Keyword.get(opts, :cleanup_timeout_ms, @default_cleanup_timeout_ms)
    required_stop_evidence = Keyword.get(opts, :required_stop_evidence, [])

    if positive_integer?(execution_timeout_ms) and positive_integer?(cleanup_timeout_ms) and
         is_list(required_stop_evidence) and Enum.all?(required_stop_evidence, &is_atom/1) do
      {:ok,
       %{
         operation: operation,
         execution_timeout_ms: execution_timeout_ms,
         cleanup_timeout_ms: cleanup_timeout_ms,
         required_stop_evidence: required_stop_evidence,
         parent_scope: Keyword.get(opts, :parent_scope),
         owner: self()
       }}
    else
      {:error, Error.invalid(:execution_control, "invalid execution controls")}
    end
  end

  defp ensure_no_request_controls(request) do
    if Enum.any?(@control_keys, &Keyword.has_key?(request.options, &1)) do
      {:error, Error.invalid(:execution_control, "put execution controls in start options")}
    else
      :ok
    end
  end

  defp ensure_lifecycle(adapter) do
    if Enum.all?(@callback_requirements, fn {name, arity} ->
         function_exported?(adapter, name, arity)
       end) do
      :ok
    else
      {:error, Error.unsupported_capability(:execution_lifecycle, adapter: adapter)}
    end
  end

  defp ensure_stop_capabilities(client, control) do
    capabilities = client.adapter.capabilities(client, control.operation)

    case Enum.find(control.required_stop_evidence, &(Map.get(capabilities, &1) != :supported)) do
      nil -> :ok
      unsupported -> {:error, Error.unsupported_capability(unsupported, adapter: client.adapter)}
    end
  end

  defp positive_integer?(value), do: is_integer(value) and value > 0
  defp remaining_ms(deadline), do: max(0, deadline - System.monotonic_time(:millisecond))
end
