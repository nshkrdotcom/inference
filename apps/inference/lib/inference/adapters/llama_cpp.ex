defmodule Inference.Adapters.LlamaCpp do
  @moduledoc """
  Optional adapter for local or remote `llama-server` instances via `LlamaCppSdk`.

  This adapter requires the consuming application to include
  `{:llama_cpp_sdk, "~> 0.2.0"}`. It operates in client-only HTTP/SSE mode via
  `LlamaCppSdk.Client` without spawning subprocesses, making it safe for both
  Linux and Windows deployments.

  Locality is derived from the resolved endpoint URL (defaulting to explicit
  `"http://127.0.0.1:8080"` when no `:client`, `:base_url`, or `:host` is
  supplied), never from the adapter name alone.

  ## Adapter Options (`client.adapter_opts`)

  - `:base_url` / `:host` - `llama-server` URL (default: `"http://127.0.0.1:8080"`).
  - `:api_key` - Optional bearer token.
  - `:client` - Pre-built `LlamaCppSdk.Client` struct (overrides `:base_url`).
  - `:client_opts` - Extra options forwarded to `LlamaCppSdk.Client.new/1`.
  - `:llama_cpp_module` - Injectable module for tests (default: `LlamaCppSdk.Client`).
  """

  @behaviour Inference.Adapter

  alias Inference.Adapters.{LocalStream, Shared}
  alias Inference.{Capability, Client, Error, Locality, Message, Request, StreamEvent}

  @default_base_url "http://127.0.0.1:8080"
  @passthrough_keys [
    :temperature,
    :top_p,
    :top_k,
    :min_p,
    :max_tokens,
    :seed,
    :stop,
    :grammar,
    :json_schema,
    :tools,
    :tool_choice,
    :parallel_tool_calls,
    :reasoning_format,
    :reasoning_effort,
    :chat_template_kwargs,
    :cache_prompt,
    :stream_options
  ]

  @impl true
  def provider_kind, do: :local_model_endpoint

  @impl true
  def locality(%Client{} = client) do
    module = llama_cpp_module(client)

    case Keyword.get(client.adapter_opts, :client) do
      nil ->
        client
        |> configured_base_url()
        |> Locality.locality()

      llama_client ->
        client_locality(module, llama_client)
    end
  end

  @impl true
  def capabilities(%Client{} = client) do
    module = llama_cpp_module(client)
    support = if Code.ensure_loaded?(module), do: :supported, else: :unknown

    [
      Capability.new(:response_format_text, support),
      Capability.new(:response_format_json_object, support),
      Capability.new(:response_format_json_schema, support),
      Capability.new(:tools, support),
      Capability.new(:streaming, support),
      Capability.new(:grammar, support),
      Capability.new(:health, support)
    ]
  end

  @impl true
  def health(%Client{} = client) do
    module = llama_cpp_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, llama_client} <- build_client(module, client),
         {:ok, body} <- call_health(module, llama_client) do
      {:ok,
       %{
         status: :ok,
         adapter: __MODULE__,
         locality: locality(client),
         base_url: resolve_base_url(module, client, llama_client),
         details: body
       }}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  @impl true
  def complete(%Client{} = client, %Request{} = request) do
    module = llama_cpp_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, llama_client} <- build_client(module, client),
         payload <- build_chat_payload(client, request, false),
         {:ok, result} <- call_chat(module, llama_client, payload) do
      {:ok, build_response(result, client, request, module, llama_client)}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  @impl true
  def stream(%Client{} = client, %Request{} = request) do
    module = llama_cpp_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, llama_client} <- build_client(module, client),
         payload <- build_chat_payload(client, request, true),
         {:ok, raw_stream} <- call_chat(module, llama_client, payload) do
      {:ok, normalize_stream(raw_stream)}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  defp llama_cpp_module(%Client{adapter_opts: opts}) do
    Keyword.get(opts, :llama_cpp_module, LlamaCppSdk.Client)
  end

  defp configured_base_url(%Client{adapter_opts: opts}) do
    Keyword.get(opts, :base_url) || Keyword.get(opts, :host) || @default_base_url
  end

  defp client_locality(module, llama_client) do
    cond do
      exported?(module, :locality, 1) ->
        normalize_locality(module.locality(llama_client))

      exported?(module, :base_url, 1) ->
        llama_client |> module.base_url() |> Locality.locality()

      true ->
        map_base_url_locality(llama_client)
    end
  end

  defp exported?(module, fun, arity) do
    Code.ensure_loaded?(module) and function_exported?(module, fun, arity)
  end

  defp normalize_locality(:local), do: :local
  defp normalize_locality(_other), do: :remote

  defp map_base_url_locality(%{base_url: url}) when is_binary(url), do: Locality.locality(url)
  defp map_base_url_locality(_other), do: :remote

  defp build_client(module, %Client{adapter_opts: opts} = client) do
    case Keyword.get(opts, :client) do
      nil ->
        init_opts =
          opts
          |> Keyword.get(:client_opts, [])
          |> Keyword.put_new(:base_url, configured_base_url(client))
          |> maybe_put_kw(:api_key, Keyword.get(opts, :api_key))

        if function_exported?(module, :new, 1) do
          # credo:disable-for-next-line Credo.Check.Refactor.Apply
          {:ok, apply(module, :new, [init_opts])}
        else
          {:error, Error.missing_dependency(module, function: :new)}
        end

      existing ->
        {:ok, existing}
    end
  end

  defp call_health(module, llama_client) do
    if function_exported?(module, :health, 1) do
      # credo:disable-for-next-line Credo.Check.Refactor.Apply
      apply(module, :health, [llama_client])
    else
      {:error, Error.unsupported_capability(:health, adapter: __MODULE__)}
    end
  end

  defp call_chat(module, llama_client, payload) do
    cond do
      function_exported?(module, :chat, 2) ->
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        apply(module, :chat, [llama_client, payload])

      function_exported?(module, :chat_completions, 2) ->
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        apply(module, :chat_completions, [llama_client, payload])

      true ->
        {:error, Error.missing_dependency(module, function: :chat)}
    end
  end

  defp build_chat_payload(%Client{} = client, %Request{} = request, stream?) do
    merged = Shared.request_opts(client, request)
    messages = Enum.map(request.messages, &encode_message/1)
    model = request.model || client.model
    response_format = map_response_format(request.response_format)

    %{"messages" => messages, "stream" => stream?}
    |> maybe_put_map("model", model)
    |> maybe_put_map("response_format", response_format)
    |> put_passthrough_options(merged)
  end

  defp put_passthrough_options(payload, merged) do
    Enum.reduce(@passthrough_keys, payload, fn key, acc ->
      maybe_put_map(acc, Atom.to_string(key), Keyword.get(merged, key))
    end)
  end

  defp map_response_format(nil), do: nil
  defp map_response_format(:text), do: nil
  defp map_response_format({:json, :object}), do: %{"type" => "json_object"}

  defp map_response_format({:json_schema, %{name: name, schema: schema, strict: strict}}) do
    normalized_schema = if is_list(schema), do: Map.new(schema), else: schema

    %{
      "type" => "json_schema",
      "json_schema" => %{
        "name" => name,
        "strict" => strict,
        "schema" => normalized_schema
      }
    }
  end

  defp encode_message(%Message{role: role, content: content}) do
    %{"role" => Atom.to_string(role), "content" => content}
  end

  defp build_response(result, client, request, module, llama_client) do
    choice = first_choice(result)
    message = fetch(choice, :message) || %{}
    text = fetch(message, :content) || ""
    tool_calls = fetch(message, :tool_calls) || []
    finish_reason = fetch(choice, :finish_reason)
    usage = extract_usage(result)
    object = maybe_decode_json_object(request.response_format, text)

    Shared.response_from_result(result, client, request,
      id: fetch(result, :id),
      model: fetch(result, :model) || request.model || client.model,
      text: text,
      object: object,
      usage: usage,
      finish_reason: finish_reason,
      metadata:
        %{
          locality: locality(client),
          base_url: resolve_base_url(module, client, llama_client)
        }
        |> maybe_put_map(:timings, fetch(result, :timings))
        |> maybe_put_map(:reasoning_content, fetch(message, :reasoning_content))
    )
    |> Map.put(:tool_calls, tool_calls)
  end

  defp normalize_stream(raw_stream) do
    initial_acc = %{
      tool_calls: %{},
      malformed_tool_call?: false,
      truncated_by_length?: false,
      finish_reason: nil,
      usage: nil,
      last_raw: nil
    }

    LocalStream.normalize(
      raw_stream,
      initial_acc,
      __MODULE__,
      &handle_stream_chunk/2,
      &finalize_stream/1
    )
  end

  defp handle_stream_chunk(chunk, acc) do
    choices = extract_choices(chunk)
    usage = extract_usage(chunk)

    {events, next_acc} =
      Enum.reduce(choices, {[], acc}, fn choice, {ev_acc, state_acc} ->
        process_stream_choice(choice, chunk, ev_acc, state_acc)
      end)

    updated_acc = %{
      next_acc
      | usage: usage || next_acc.usage,
        last_raw: chunk
    }

    {Enum.reverse(events), updated_acc}
  end

  defp process_stream_choice(choice, chunk, ev_acc, state_acc) do
    choice_index = normalize_index(fetch(choice, :index))
    delta = fetch(choice, :delta) || %{}
    content = fetch(delta, :content)
    delta_tool_calls = fetch(delta, :tool_calls)
    finish_reason = fetch(choice, :finish_reason)

    next_events =
      if is_binary(content) and content != "" do
        event = %StreamEvent{
          type: :delta,
          data: content,
          metadata: %{raw: chunk, choice_index: choice_index}
        }

        [event | ev_acc]
      else
        ev_acc
      end

    next_state =
      state_acc
      |> merge_delta_tool_calls(choice_index, delta_tool_calls)
      |> maybe_record_finish_reason(finish_reason)

    {next_events, next_state}
  end

  defp merge_delta_tool_calls(state, _choice_index, nil), do: state
  defp merge_delta_tool_calls(state, _choice_index, []), do: state

  defp merge_delta_tool_calls(state, choice_index, calls) when is_list(calls) do
    Enum.reduce(calls, state, fn delta_call, acc ->
      merge_single_tool_call(acc, choice_index, delta_call)
    end)
  end

  defp merge_delta_tool_calls(state, _choice_index, _invalid) do
    %{state | malformed_tool_call?: true}
  end

  defp merge_single_tool_call(state, choice_index, delta_call) when is_map(delta_call) do
    raw_tool_index = fetch(delta_call, :index)

    if is_nil(raw_tool_index) or (is_integer(raw_tool_index) and raw_tool_index >= 0) do
      tool_index = raw_tool_index || 0
      key = {choice_index, tool_index}
      existing = Map.get(state.tool_calls, key, new_tool_call_entry(tool_index))

      case apply_tool_call_delta(existing, delta_call) do
        {:ok, updated} ->
          %{state | tool_calls: Map.put(state.tool_calls, key, updated)}

        :error ->
          %{state | malformed_tool_call?: true}
      end
    else
      %{state | malformed_tool_call?: true}
    end
  end

  defp merge_single_tool_call(state, _choice_index, _invalid) do
    %{state | malformed_tool_call?: true}
  end

  defp new_tool_call_entry(tool_index) do
    %{
      "index" => tool_index,
      "id" => nil,
      "type" => "function",
      "function" => %{"name" => "", "arguments" => ""}
    }
  end

  defp apply_tool_call_delta(entry, delta_call) do
    id = fetch(delta_call, :id)
    type = fetch(delta_call, :type)
    delta_fn = fetch(delta_call, :function)

    updated =
      entry
      |> maybe_put_nonempty_string("id", id)
      |> maybe_put_nonempty_string("type", type)

    case delta_fn do
      nil ->
        {:ok, updated}

      fn_map when is_map(fn_map) ->
        merge_function_delta(updated, fn_map)

      _invalid ->
        :error
    end
  end

  defp merge_function_delta(%{"function" => current_fn} = entry, fn_map) do
    name_delta = fetch(fn_map, :name)
    args_delta = fetch(fn_map, :arguments)

    with {:ok, next_name} <- merge_name(current_fn["name"], name_delta),
         {:ok, next_args} <- merge_arguments(current_fn["arguments"], args_delta) do
      {:ok, Map.put(entry, "function", %{"name" => next_name, "arguments" => next_args})}
    end
  end

  defp merge_name(current, nil), do: {:ok, current}
  defp merge_name(current, delta) when is_binary(delta), do: {:ok, current <> delta}
  defp merge_name(_current, _invalid), do: :error

  defp merge_arguments(current, nil), do: {:ok, current}

  defp merge_arguments(current, delta) when is_binary(current) and is_binary(delta),
    do: {:ok, current <> delta}

  defp merge_arguments("", delta) when is_map(delta), do: {:ok, delta}
  defp merge_arguments(_current, _invalid), do: :error

  defp finalize_stream(%{finish_reason: nil}) do
    {:error,
     LocalStream.incomplete_stream_error(
       __MODULE__,
       "llama.cpp stream ended without a finish_reason"
     )}
  end

  defp finalize_stream(%{malformed_tool_call?: true}) do
    {:error,
     LocalStream.invalid_tool_call_error(
       __MODULE__,
       "llama.cpp stream emitted a malformed tool call delta"
     )}
  end

  defp finalize_stream(%{truncated_by_length?: true, tool_calls: calls})
       when map_size(calls) > 0 do
    {:error,
     LocalStream.invalid_tool_call_error(
       __MODULE__,
       "llama.cpp stream reached token length limit before completing tool calls",
       finish_reason: "length"
     )}
  end

  defp finalize_stream(acc) do
    case build_assembled_tool_calls(acc.tool_calls) do
      {:ok, tool_events} ->
        done_event = %StreamEvent{
          type: :done,
          data: %{finish_reason: acc.finish_reason, usage: acc.usage},
          metadata: %{raw: acc.last_raw}
        }

        {:ok, tool_events ++ [done_event]}

      {:error, reason} ->
        {:error,
         LocalStream.invalid_tool_call_error(
           __MODULE__,
           "llama.cpp stream assembled an invalid or incomplete tool call (#{inspect(reason)})",
           reason: reason
         )}
    end
  end

  defp build_assembled_tool_calls(tool_calls) do
    tool_calls
    |> Enum.sort_by(fn {key, _entry} -> key end)
    |> Enum.reduce_while({:ok, []}, fn {{choice_index, tool_index}, entry}, {:ok, acc} ->
      meta = %{choice_index: choice_index, tool_index: tool_index}

      case LocalStream.validate_tool_call(entry, meta) do
        {:ok, event} -> {:cont, {:ok, [event | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, events} -> {:ok, Enum.reverse(events)}
      error -> error
    end
  end

  defp extract_choices(chunk) when is_map(chunk) do
    case fetch(chunk, :choices) do
      choices when is_list(choices) -> Enum.filter(choices, &is_map/1)
      _other -> []
    end
  end

  defp extract_choices(_other), do: []

  defp normalize_index(idx) when is_integer(idx) and idx >= 0, do: idx
  defp normalize_index(_other), do: 0

  defp maybe_record_finish_reason(state, nil), do: state

  defp maybe_record_finish_reason(%{finish_reason: nil} = state, finish_reason) do
    %{
      state
      | finish_reason: finish_reason,
        truncated_by_length?: state.truncated_by_length? or finish_reason == "length"
    }
  end

  defp maybe_record_finish_reason(state, finish_reason) do
    %{state | truncated_by_length?: state.truncated_by_length? or finish_reason == "length"}
  end

  defp maybe_put_nonempty_string(map, key, value) when is_binary(value) and value != "",
    do: Map.put(map, key, value)

  defp maybe_put_nonempty_string(map, _key, _value), do: map

  defp first_choice(result) when is_map(result) do
    case fetch(result, :choices) do
      [first | _] when is_map(first) -> first
      _other -> %{}
    end
  end

  defp first_choice(_other), do: %{}

  defp extract_usage(result) do
    case fetch(result, :usage) do
      usage when is_map(usage) ->
        %{
          prompt_tokens: fetch(usage, :prompt_tokens) || 0,
          completion_tokens: fetch(usage, :completion_tokens) || 0,
          total_tokens: fetch(usage, :total_tokens) || 0
        }

      _other ->
        nil
    end
  end

  defp maybe_decode_json_object({:json, :object}, text), do: decode_json_map(text)
  defp maybe_decode_json_object({:json_schema, _spec}, text), do: decode_json_map(text)
  defp maybe_decode_json_object(_format, _text), do: nil

  defp decode_json_map(text) when is_binary(text) do
    case :json.decode(text) do
      decoded when is_map(decoded) -> decoded
      _other -> nil
    end
  rescue
    _ -> nil
  end

  defp resolve_base_url(module, client, llama_client) do
    if Code.ensure_loaded?(module) and function_exported?(module, :base_url, 1) do
      module.base_url(llama_client)
    else
      configured_base_url(client)
    end
  end

  defp fetch(map, key) when is_map(map) do
    case Map.fetch(map, key) do
      {:ok, val} -> val
      :error -> Map.get(map, Atom.to_string(key))
    end
  end

  defp fetch(_other, _key), do: nil

  defp maybe_put_kw(kw, _key, nil), do: kw
  defp maybe_put_kw(kw, key, value), do: Keyword.put(kw, key, value)

  defp maybe_put_map(map, _key, nil), do: map
  defp maybe_put_map(map, key, value), do: Map.put(map, key, value)
end
