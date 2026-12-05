defmodule Inference.ManagedResult do
  @moduledoc false

  alias Inference.{Client, Error, GovernedAuthority, Redaction, Response, StreamEvent}

  @decisions [:completed, :failed, :cancelled, :timed_out, :owner_died, :revoked]
  @cleanup_states [:clean, :partial, :failed, :timed_out, :unsupported]
  @confidence_levels [:exact, :estimated, :partial, :unknown]

  @error_categories [
    :invalid,
    :missing_dependency,
    :missing_credentials,
    :timeout,
    :cancelled,
    :rate_limited,
    :invalid_response,
    :unsupported_capability,
    :adapter_exception,
    :provider_error
  ]

  @spec sanitize(term(), Client.t()) :: term()
  def sanitize(result, %Client{} = client) do
    if GovernedAuthority.governed?(client) do
      sanitize_managed(result)
    else
      result
    end
  end

  @spec sanitize_stream(term(), Client.t()) :: term()
  def sanitize_stream({:ok, stream}, %Client{} = client) do
    if GovernedAuthority.governed?(client) do
      case Enumerable.impl_for(stream) do
        nil -> {:error, invalid_managed_result(:stream)}
        _implementation -> {:ok, managed_stream(stream)}
      end
    else
      {:ok, stream}
    end
  end

  def sanitize_stream(result, %Client{} = client), do: sanitize(result, client)

  @doc false
  def sanitize_execution_stream(stream, true), do: managed_stream(stream)
  def sanitize_execution_stream(stream, false), do: stream

  @doc false
  def sanitize_execution_reply(reply, false), do: reply

  def sanitize_execution_reply({:error, %Error{} = error}, true),
    do: {:error, sanitize_error(error)}

  def sanitize_execution_reply({:error, reason}, true)
      when reason in [
             :unknown_handle,
             :expired_handle,
             :runtime_unavailable,
             :wait_timeout,
             :unauthorized,
             :acceptance_unknown,
             :invalid_reply
           ],
      do: {:error, reason}

  def sanitize_execution_reply({:error, {:unsupported_capability, key}}, true) when is_atom(key),
    do: {:error, {:unsupported_capability, key}}

  def sanitize_execution_reply({:ok, acceptance}, true)
      when acceptance in [:accepted, :already_requested],
      do: {:ok, acceptance}

  def sanitize_execution_reply({:ok, {:already_decided, decision}} = reply, true)
      when decision in @decisions,
      do: reply

  def sanitize_execution_reply(_reply, true), do: {:error, :managed_adapter_error}

  @doc false
  def sanitize_execution_terminal(reply, false), do: reply

  def sanitize_execution_terminal(
        {:ok,
         %{
           execution_id: id,
           decision: decision,
           reason: reason,
           result: result,
           cleanup: cleanup,
           usage: usage
         }},
        true
      )
      when is_binary(id) and byte_size(id) in 1..256 and decision in @decisions and
             is_atom(reason) do
    with {:ok, cleanup} <- managed_cleanup(cleanup),
         {:ok, usage} <- managed_usage(usage) do
      {:ok,
       %{
         execution_id: id,
         decision: decision,
         reason: reason,
         result: sanitize_execution_result(result),
         cleanup: cleanup,
         usage: usage
       }}
    end
  end

  def sanitize_execution_terminal({:ok, _invalid}, true), do: {:error, :invalid_reply}
  def sanitize_execution_terminal(reply, true), do: sanitize_execution_reply(reply, true)

  defp managed_cleanup(%{status: status, evidence: evidence, unresolved: unresolved})
       when status in @cleanup_states and is_list(evidence) and is_list(unresolved) do
    if Enum.all?(unresolved, &safe_receipt_id?/1) do
      {:ok,
       %{
         status: status,
         evidence: Enum.flat_map(evidence, &managed_evidence/1),
         unresolved: unresolved
       }}
    else
      {:error, :invalid_reply}
    end
  end

  defp managed_cleanup(_invalid), do: {:error, :invalid_reply}

  defp managed_usage(%{confidence: confidence, input_tokens: input, output_tokens: output})
       when confidence in @confidence_levels and
              (is_nil(input) or (is_integer(input) and input >= 0)) and
              (is_nil(output) or (is_integer(output) and output >= 0)) do
    {:ok, %{confidence: confidence, input_tokens: input, output_tokens: output}}
  end

  defp managed_usage(_invalid), do: {:error, :invalid_reply}

  defp managed_evidence(
         %{
           kind: kind,
           attempt_id: attempt,
           resource_id: resource,
           observer: observer,
           observed_at_ms: observed
         } = evidence
       )
       when is_atom(kind) and is_integer(observed) and observed >= 0 do
    if Enum.all?([attempt, resource, observer], &safe_receipt_id?/1) do
      [Map.take(evidence, [:kind, :attempt_id, :resource_id, :observer, :observed_at_ms])]
    else
      []
    end
  end

  defp managed_evidence(_evidence), do: []

  defp safe_receipt_id?(value), do: is_binary(value) and byte_size(value) in 1..256

  defp sanitize_execution_result(%Response{} = result), do: sanitize_response(result)
  defp sanitize_execution_result(%Error{} = error), do: sanitize_error(error)
  defp sanitize_execution_result(_result), do: nil

  defp sanitize_managed({:ok, %Response{} = response}),
    do: {:ok, sanitize_response(response)}

  defp sanitize_managed({:error, %Error{} = error}),
    do: {:error, sanitize_error(error)}

  defp sanitize_managed({:ok, _result}), do: {:error, invalid_managed_result(:completion)}

  defp sanitize_managed({:error, _reason}),
    do: {:error, invalid_managed_error()}

  defp sanitize_managed(_result), do: {:error, invalid_managed_result(:completion)}

  defp sanitize_response(%Response{} = response) do
    attrs = response |> Map.from_struct() |> Redaction.redact()
    struct(Response, Map.put(attrs, :raw, nil))
  end

  defp sanitize_error(%Error{} = error) do
    Error.new(
      safe_error_category(error.category),
      safe_error_reason(error.reason),
      safe_error_message(error),
      %{details_redacted?: true}
    )
  end

  defp safe_error_category(category) when category in @error_categories, do: category
  defp safe_error_category(_category), do: :provider_error

  defp safe_error_reason(reason) when is_atom(reason), do: reason
  defp safe_error_reason(_reason), do: :managed_adapter_error

  defp safe_error_message(%Error{reason: :adapter_exception}),
    do: "managed adapter raised; exception details were redacted"

  defp safe_error_message(%Error{}),
    do: "managed adapter error; provider details were redacted"

  defp managed_stream(stream) do
    Stream.resource(
      fn -> {:enumerable, stream} end,
      &managed_stream_next/1,
      &managed_stream_after/1
    )
  end

  defp managed_stream_next(:done), do: {:halt, :done}

  defp managed_stream_next(state) do
    case safe_reduce_one(state) do
      {:ok, {:suspended, event, continuation}} ->
        case safe_sanitize_event(event) do
          {:ok, sanitized} ->
            {[sanitized], {:continuation, continuation}}

          :error ->
            halt_continuation(continuation)
            {[stream_failure_event(:invalid_stream_event)], :done}
        end

      {:ok, {:done, _acc}} ->
        {:halt, :done}

      {:ok, {:halted, _acc}} ->
        {:halt, :done}

      {:ok, _invalid_result} ->
        {[stream_failure_event(:invalid_stream_result)], :done}

      :error ->
        {[stream_failure_event(:stream_exception)], :done}
    end
  end

  defp managed_stream_after({:continuation, continuation}) do
    halt_continuation(continuation)
  end

  defp managed_stream_after(_state), do: :ok

  defp safe_reduce_one(state) do
    {:ok, reduce_one(state)}
  rescue
    _exception -> :error
  catch
    _kind, _reason -> :error
  end

  defp reduce_one({:enumerable, enumerable}) do
    Enumerable.reduce(enumerable, {:cont, nil}, fn event, _acc -> {:suspend, event} end)
  end

  defp reduce_one({:continuation, continuation}), do: continuation.({:cont, nil})

  defp safe_sanitize_event(event) do
    {:ok, sanitize_event(event)}
  rescue
    _exception -> :error
  catch
    _kind, _reason -> :error
  end

  defp halt_continuation(continuation) do
    continuation.({:halt, nil})
    :ok
  rescue
    _exception -> :ok
  catch
    _kind, _reason -> :ok
  end

  defp stream_failure_event(reason) do
    %StreamEvent{
      type: :error,
      data:
        Error.new(
          :adapter_exception,
          reason,
          "managed stream failed; provider details were redacted",
          %{details_redacted?: true}
        ),
      metadata: %{}
    }
  end

  defp sanitize_event(%StreamEvent{} = event) do
    attrs =
      event
      |> Map.from_struct()
      |> Redaction.redact()

    attrs =
      case event.data do
        %Error{} = error -> Map.put(attrs, :data, sanitize_error(error))
        _other -> attrs
      end

    struct(StreamEvent, attrs)
  end

  defp sanitize_event(%Error{} = error), do: sanitize_error(error)

  defp sanitize_event(_event) do
    %StreamEvent{type: :error, data: invalid_managed_result(:stream_event), metadata: %{}}
  end

  defp invalid_managed_result(kind) do
    Error.new(
      :invalid_response,
      :invalid_managed_result,
      "managed adapter returned an invalid #{kind} result",
      %{result_redacted?: true}
    )
  end

  defp invalid_managed_error do
    Error.new(
      :provider_error,
      :managed_adapter_error,
      "managed adapter returned an untyped provider error",
      %{cause_redacted?: true}
    )
  end
end
