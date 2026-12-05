defmodule Inference.ExecutionStream do
  @moduledoc false

  alias Inference.StreamEvent

  def enumerable(adapter, ref) do
    Stream.resource(
      fn -> subscribe(adapter, ref) end,
      &next/1,
      &unsubscribe(adapter, &1)
    )
  end

  defp subscribe(adapter, ref) do
    case adapter.subscribe(ref, self(), delivery: :pull) do
      {:ok, %{ref: sub_ref, delivery_pid: pid} = subscription}
      when is_reference(sub_ref) and is_pid(pid) ->
        {:active, subscription, Process.monitor(pid), 1}

      {:error, reason} ->
        {:failed, reason}

      _invalid_reply ->
        {:failed, :invalid_reply}
    end
  end

  defp next({:failed, reason}), do: {[%StreamEvent{type: :error, data: reason}], :done}
  defp next(:done), do: {:halt, :done}
  defp next({:terminal, _, _} = state), do: {:halt, state}

  defp next({:active, %{ref: ref, delivery_pid: pid} = subscription, monitor, expected}) do
    send(pid, {:inference_stream_demand, ref, self(), 1})

    receive do
      {:inference_stream, ^ref, sequence, %StreamEvent{} = event} ->
        receive_event(event, sequence, expected, subscription, monitor)

      {:inference_stream, ^ref, _sequence, _invalid_event} ->
        terminal_error(:invalid_reply, subscription, monitor)

      {:DOWN, ^monitor, :process, ^pid, _reason} ->
        terminal_error(:runtime_unavailable, subscription, monitor)
    end
  end

  defp receive_event(%StreamEvent{type: type} = event, sequence, sequence, sub, monitor)
       when type in [:done, :error],
       do: {[event], {:terminal, sub, monitor}}

  defp receive_event(
         %StreamEvent{type: :error, metadata: %{truncated?: true}} = event,
         sequence,
         expected,
         sub,
         monitor
       )
       when is_integer(sequence) and sequence > expected,
       do: {[event], {:terminal, sub, monitor}}

  defp receive_event(event, sequence, sequence, sub, monitor),
    do: {[event], {:active, sub, monitor, sequence + 1}}

  defp receive_event(_event, _sequence, _expected, sub, monitor),
    do: terminal_error(:invalid_stream_sequence, sub, monitor)

  defp terminal_error(reason, sub, monitor),
    do: {[%StreamEvent{type: :error, data: reason}], {:terminal, sub, monitor}}

  defp unsubscribe(adapter, {:active, subscription, monitor, _expected}),
    do: unsubscribe(adapter, {:terminal, subscription, monitor})

  defp unsubscribe(adapter, {:terminal, %{ref: ref} = subscription, monitor}) do
    Process.demonitor(monitor, [:flush])
    _result = adapter.unsubscribe(subscription)
    flush(ref)
  end

  defp unsubscribe(_adapter, _state), do: :ok

  defp flush(ref) do
    receive do
      {:inference_stream, ^ref, _sequence, _event} -> flush(ref)
    after
      0 -> :ok
    end
  end
end
