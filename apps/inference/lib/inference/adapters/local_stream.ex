defmodule Inference.Adapters.LocalStream do
  @moduledoc false

  alias Inference.Adapters.Shared
  alias Inference.{Error, StreamEvent}

  @spec normalize(
          Enumerable.t(),
          term(),
          module(),
          (term(), term() -> {[StreamEvent.t()], term()} | {:error, Error.t()}),
          (term() -> {:ok, [StreamEvent.t()]} | {:error, Error.t()})
        ) :: Enumerable.t()
  def normalize(raw_stream, initial_acc, adapter, handle_chunk, finalize) do
    Stream.resource(
      fn ->
        %{
          cont: init_continuation(raw_stream),
          acc: initial_acc,
          terminal?: false
        }
      end,
      fn
        %{terminal?: true} = state ->
          {:halt, state}

        %{cont: cont, acc: acc} = state ->
          step_stream(cont, acc, state, adapter, handle_chunk, finalize)
      end,
      fn state ->
        halt_continuation(state.cont)
      end
    )
  end

  @spec validate_tool_call(term(), map()) :: {:ok, StreamEvent.t()} | {:error, term()}
  def validate_tool_call(raw_call, extra_metadata \\ %{}) when is_map(extra_metadata) do
    with true <- is_map(raw_call) or {:error, :malformed_tool_call},
         function when is_map(function) <-
           fetch(raw_call, :function) || {:error, :missing_function},
         {:ok, name} <- validate_name(fetch(function, :name)),
         {:ok, arguments, raw_arguments} <- validate_arguments(fetch(function, :arguments)) do
      normalized =
        %{
          "id" => fetch(raw_call, :id),
          "type" => normalize_type(fetch(raw_call, :type)),
          "function" => %{
            "name" => name,
            "arguments" => arguments
          }
        }
        |> maybe_put_index(fetch(raw_call, :index) || Map.get(extra_metadata, :tool_index))

      metadata =
        extra_metadata
        |> maybe_put_raw_arguments(raw_arguments)

      {:ok, %StreamEvent{type: :tool_call, data: normalized, metadata: metadata}}
    end
  end

  @spec invalid_tool_call_error(module(), String.t(), keyword()) :: Error.t()
  def invalid_tool_call_error(adapter, message, metadata \\ []) do
    Error.new(:invalid_response, :invalid_tool_call, message, [{:adapter, adapter} | metadata])
  end

  @spec incomplete_stream_error(module(), String.t(), keyword()) :: Error.t()
  def incomplete_stream_error(adapter, message, metadata \\ []) do
    Error.new(:invalid_response, :incomplete_stream, message, [{:adapter, adapter} | metadata])
  end

  defp step_stream(cont, acc, state, adapter, handle_chunk, finalize) do
    case next_chunk(cont) do
      {:chunk, chunk, next_cont} ->
        case handle_chunk.(chunk, acc) do
          {:error, %Error{} = error} ->
            halt_continuation(next_cont)
            {[%StreamEvent{type: :error, data: error}], %{state | cont: nil, terminal?: true}}

          {events, next_acc} when is_list(events) ->
            {events, %{state | cont: next_cont, acc: next_acc}}
        end

      :done ->
        finalize_stream(acc, state, finalize)

      {:error, exception} ->
        error = Shared.normalize_error(exception, adapter: adapter)
        {[%StreamEvent{type: :error, data: error}], %{state | cont: nil, terminal?: true}}
    end
  end

  defp finalize_stream(acc, state, finalize) do
    case finalize.(acc) do
      {:ok, events} ->
        {events, %{state | cont: nil, terminal?: true}}

      {:error, %Error{} = error} ->
        {[%StreamEvent{type: :error, data: error}], %{state | cont: nil, terminal?: true}}
    end
  end

  defp init_continuation(raw_stream) do
    fn cmd ->
      Enumerable.reduce(raw_stream, cmd, fn elem, _acc -> {:suspend, elem} end)
    end
  end

  defp next_chunk(cont) when is_function(cont, 1) do
    case cont.({:cont, nil}) do
      {:suspended, elem, next_cont} -> {:chunk, elem, next_cont}
      {:done, _acc} -> :done
      {:halted, _acc} -> :done
    end
  rescue
    exception -> {:error, exception}
  end

  defp halt_continuation(cont) when is_function(cont, 1) do
    cont.({:halt, nil})
    :ok
  rescue
    _ -> :ok
  end

  defp halt_continuation(_), do: :ok

  defp validate_name(name) when is_binary(name) do
    trimmed = String.trim(name)
    if trimmed != "", do: {:ok, trimmed}, else: {:error, :missing_function_name}
  end

  defp validate_name(_other), do: {:error, :missing_function_name}

  defp validate_arguments(args) when is_map(args), do: {:ok, args, nil}

  defp validate_arguments(args) when is_binary(args) do
    case decode_json_object(args) do
      {:ok, decoded} -> {:ok, decoded, args}
      :error -> {:error, :invalid_arguments}
    end
  end

  defp validate_arguments(_other), do: {:error, :invalid_arguments}

  defp decode_json_object(text) do
    case :json.decode(text) do
      decoded when is_map(decoded) -> {:ok, decoded}
      _other -> :error
    end
  rescue
    _ -> :error
  end

  defp normalize_type(type) when is_binary(type) and type != "", do: type
  defp normalize_type(_other), do: "function"

  defp maybe_put_index(map, index) when is_integer(index) and index >= 0,
    do: Map.put(map, "index", index)

  defp maybe_put_index(map, _index), do: map

  defp maybe_put_raw_arguments(meta, raw) when is_binary(raw),
    do: Map.put(meta, :raw_arguments, raw)

  defp maybe_put_raw_arguments(meta, _raw), do: meta

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, val} -> val
      :error -> Map.get(map, Atom.to_string(key))
    end
  end
end
