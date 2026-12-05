defmodule Inference.ExecutionTest do
  use ExUnit.Case, async: true

  alias Inference.{Error, StreamEvent}

  defmodule Adapter do
    @behaviour Inference.ExecutionAdapter

    def provider_kind, do: :model_endpoint

    @impl true
    def capabilities(_client, _operation), do: %{local_worker_exit: :unknown}

    @impl true
    def start(_client, request, control) do
      send(control.owner, {:admitted, request, control})

      ref =
        case request.options[:settlement_id] do
          nil -> control.owner
          id -> {:settle, id}
        end

      {:ok, %{ref: ref, execution_id: "public-execution"}}
    end

    @impl true
    def cancel(owner, reason, budget) do
      send(owner, {:cancel, reason, budget})
      {:ok, :accepted}
    end

    @impl true
    def await({:settle, id}, _budget), do: {:ok, %{execution_id: id}}

    def await(owner, budget) do
      send(owner, {:await, budget})
      {:error, :wait_timeout}
    end

    @impl true
    def subscribe(_owner, consumer, delivery: :pull) do
      ref = make_ref()
      delivery = spawn(fn -> deliver(consumer, ref, 1) end)
      {:ok, %{ref: ref, delivery_pid: delivery}}
    end

    @impl true
    def unsubscribe(%{delivery_pid: pid}) do
      send(pid, :stop)
      :ok
    end

    defp deliver(consumer, ref, sequence) do
      receive do
        {:inference_stream_demand, ^ref, ^consumer, 1} when sequence == 1 ->
          send(
            consumer,
            {:inference_stream, ref, sequence, %StreamEvent{type: :delta, data: "a"}}
          )

          deliver(consumer, ref, 2)

        {:inference_stream_demand, ^ref, ^consumer, 1} ->
          send(consumer, {:inference_stream, ref, sequence, %StreamEvent{type: :done}})
          deliver(consumer, ref, 3)

        :stop ->
          :ok
      end
    end
  end

  test "execution controls never become generation options and zero wait sends no request" do
    client = Inference.client!(adapter: Adapter)

    assert {:ok, handle} =
             Inference.start(client, "input", execution_timeout_ms: 75, temperature: 0.3)

    assert_receive {:admitted, request, %{execution_timeout_ms: 75, operation: :complete}}
    assert request.temperature == 0.3
    refute Keyword.has_key?(request.options, :execution_timeout_ms)
    refute inspect(handle) =~ inspect(self())
    assert {:error, :wait_timeout} = Inference.close(handle, :user_requested, 0)
    refute_received {:cancel, _, _}
  end

  test "strict unsupported evidence prevents dispatch" do
    client = Inference.client!(adapter: Adapter)

    assert {:error, %Error{category: :unsupported_capability}} =
             Inference.start(client, "input", required_stop_evidence: [:local_worker_exit])

    refute_received {:admitted, _, _}
  end

  test "stream starts in stream mode and consumes one event per demand" do
    client = Inference.client!(adapter: Adapter)
    assert {:ok, _handle, stream} = Inference.start_stream(client, "input", [])
    assert_receive {:admitted, %{stream?: true}, %{operation: :stream}}
    assert [%StreamEvent{type: :delta}, %StreamEvent{type: :done}] = Enum.to_list(stream)
    refute_received {:inference_stream, _, _, _}
  end

  test "close passes the remaining caller budget to settlement" do
    client = Inference.client!(adapter: Adapter)
    assert {:ok, handle} = Inference.start(client, "input", [])
    assert {:error, :wait_timeout} = Inference.close(handle, :user_requested, 1_000)
    assert_receive {:cancel, :user_requested, cancel_budget}
    assert_receive {:await, await_budget}
    assert await_budget <= cancel_budget
    assert cancel_budget <= 1_000
  end

  test "settlement must belong to the admitted execution" do
    client = Inference.client!(adapter: Adapter)

    assert {:ok, handle} =
             Inference.start(client, "input", options: [settlement_id: "other-execution"])

    assert {:error, :invalid_reply} = Inference.await(handle, 100)
  end

  test "the synchronous mock settles without implying physical stop capability" do
    client = Inference.client!(adapter: Inference.Adapters.Mock)
    assert {:ok, handle} = Inference.start(client, "request", [])

    assert {:ok, %{decision: :completed, result: %Inference.Response{}}} =
             Inference.await(handle, 100)

    assert {:ok, {:already_decided, :completed}} = Inference.cancel(handle, :user_requested)
    assert {:ok, _handle, stream} = Inference.start_stream(client, "request", [])
    assert [%StreamEvent{type: :delta}, %StreamEvent{type: :done}] = Enum.to_list(stream)
  end

  test "managed settlement rejects malformed fields and constrains nested usage" do
    terminal = %{
      execution_id: "safe-execution",
      decision: :revoked,
      reason: :revoked,
      result: Error.new(:cancelled, :revoked, "private provider message"),
      cleanup: %{status: :partial, evidence: [], unresolved: ["attempt-1"]},
      usage: %{confidence: :unknown, input_tokens: nil, output_tokens: nil, debug: "private"}
    }

    assert {:ok, managed} =
             Inference.ManagedResult.sanitize_execution_terminal({:ok, terminal}, true)

    assert %Error{category: :cancelled, reason: :revoked} = managed.result
    refute inspect(managed) =~ "private"

    malformed = put_in(terminal.cleanup.evidence, :not_a_list)

    assert {:error, :invalid_reply} =
             Inference.ManagedResult.sanitize_execution_terminal({:ok, malformed}, true)

    assert {:error, :invalid_reply} =
             Inference.ManagedResult.sanitize_execution_terminal(
               {:ok, %{terminal | execution_id: self()}},
               true
             )
  end
end
