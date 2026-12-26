defmodule Inference.Adapters.ASM.Delivery do
  @moduledoc false
  use GenServer
  alias Inference.StreamEvent

  def start(module, h, control, producer) do
    ref = %{module: module, handle: h}

    with {:ok, pid} <- GenServer.start(__MODULE__, {ref, control, producer}) do
      {:ok, %{ref: Map.put(ref, :pid, pid), execution_id: h.execution_id}}
    end
  end

  def await(%{pid: pid, module: module, handle: h}, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    with {:ok, r} <- module.await_attempt(h, timeout),
         {:ok, result} <- result(pid, r.decision, deadline) do
      cleanup = %{
        status: r.cleanup.status,
        evidence: r.cleanup.achieved,
        unresolved: r.cleanup.unresolved
      }

      {:ok,
       %{
         execution_id: r.execution_id,
         decision: r.decision,
         reason: reason(r.reason),
         result: result,
         cleanup: cleanup,
         usage: r.usage
       }}
    end
  end

  defp reason("consumer_closed"), do: :consumer_closed
  defp reason("user_requested"), do: :user_requested
  defp reason("execution_deadline"), do: :execution_deadline
  defp reason("owner_died"), do: :owner_died
  defp reason("revoked"), do: :revoked
  defp reason(_), do: nil

  defp result(pid, d, deadline) when d in [:completed, :failed] do
    case call(pid, :result, max(0, deadline - System.monotonic_time(:millisecond))) do
      :pending ->
        Process.sleep(5)
        result(pid, d, deadline)

      reply ->
        reply
    end
  end

  defp result(_, _, _), do: {:ok, nil}

  def subscribe(%{pid: pid}, consumer, delivery: :pull),
    do: call(pid, {:subscribe, consumer}, 5000)

  def subscribe(_, _, _), do: {:error, :unsupported_delivery}
  def unsubscribe(%{delivery_pid: pid, ref: ref}), do: call(pid, {:unsubscribe, ref}, 5000)

  defp call(_, _, 0), do: {:error, :wait_timeout}

  defp call(pid, msg, timeout) do
    GenServer.call(pid, msg, timeout)
  catch
    :exit, {:timeout, _} -> {:error, :wait_timeout}
    :exit, _ -> {:error, :runtime_unavailable}
  end

  @impl true
  def init({ref, control, producer}) do
    server = self()

    {pid, monitor} =
      spawn_monitor(fn ->
        reply = produce(producer, control.operation, server)
        GenServer.call(server, {:finished, reply})
      end)

    Process.send_after(
      self(),
      :limit,
      min(control.execution_timeout_ms + control.cleanup_timeout_ms, 4_294_967_295)
    )

    {:ok,
     %{
       ref: ref,
       producer: pid,
       monitor: monitor,
       stream: control.operation == :stream,
       sub: nil,
       overflow: false,
       queue: :queue.new(),
       demand: false,
       sequence: 1,
       result: :pending
     }}
  end

  defp produce(producer, op, server) do
    emit =
      if op == :stream, do: fn e -> GenServer.call(server, {:event, e}) end, else: fn _ -> :ok end

    producer.(emit)
  catch
    _, _ -> {:error, nil}
  end

  @impl true
  def handle_call({:finished, reply}, {pid, _}, %{producer: pid, result: :pending} = s),
    do: {:reply, :ok, finish(s, reply)}

  def handle_call(:result, _, s), do: {:reply, s.result, s}

  def handle_call({:subscribe, pid}, _, %{sub: nil, stream: true} = s) do
    ref = make_ref()

    {:reply, {:ok, %{delivery_pid: self(), ref: ref}},
     %{s | sub: {pid, ref, Process.monitor(pid)}}}
  end

  def handle_call({:subscribe, _}, _, s), do: {:reply, {:error, :unavailable}, s}

  def handle_call({:unsubscribe, ref}, _, %{sub: {_, ref, monitor}} = s) do
    Process.demonitor(monitor, [:flush])
    {:reply, :ok, detach(s)}
  end

  def handle_call({:unsubscribe, _}, _, s), do: {:reply, :ok, s}

  def handle_call({:event, e}, {pid, _}, %{producer: pid} = s) do
    {:reply, :ok, enqueue(e, s)}
  end

  @impl true
  def handle_info({:inference_stream_demand, ref, pid, 1}, %{sub: {pid, ref, _}} = s),
    do: {:noreply, deliver(%{s | demand: true})}

  def handle_info({:DOWN, m, _, _, _}, %{sub: {_, _, m}} = s), do: {:noreply, detach(s)}

  def handle_info({:DOWN, m, _, _, _}, %{monitor: m, result: :pending} = s),
    do: {:noreply, finish(s, {:error, nil})}

  def handle_info(:limit, %{result: :pending} = s) do
    Process.exit(s.producer, :kill)
    {:noreply, finish(s, {:error, nil})}
  end

  def handle_info(:expire, s), do: {:stop, :normal, s}
  def handle_info(_, s), do: {:noreply, s}

  defp finish(s, {status, result}) do
    Process.send_after(self(), :expire, 30_000)

    e =
      if status == :ok,
        do: %StreamEvent{type: :done, data: nil},
        else: %StreamEvent{type: :error, data: :execution_failed}

    enqueue(e, %{s | result: {:ok, result}})
  end

  defp detach(s) do
    if s.result == :pending, do: s.ref.module.cancel_attempt(s.ref.handle, :consumer_closed, 1000)
    %{s | stream: false, sub: nil, queue: :queue.new()}
  end

  defp enqueue(_e, %{overflow: true} = s), do: s
  defp enqueue(_e, %{stream: false} = s), do: s

  defp enqueue(e, s) do
    if :queue.len(s.queue) >= 256 do
      s.ref.module.cancel_attempt(s.ref.handle, :output_overflow, 1000)
      error = %StreamEvent{type: :error, data: :output_overflow, metadata: %{truncated?: true}}
      deliver(%{s | queue: :queue.from_list([error]), overflow: true})
    else
      deliver(%{s | queue: :queue.in(e, s.queue)})
    end
  end

  defp deliver(%{sub: {pid, ref, _}, demand: true} = s) do
    case :queue.out(s.queue) do
      {:empty, _} ->
        s

      {{:value, event}, queue} ->
        send(pid, {:inference_stream, ref, s.sequence, event})
        %{s | demand: false, queue: queue, sequence: s.sequence + 1}
    end
  end

  defp deliver(s), do: s
end
