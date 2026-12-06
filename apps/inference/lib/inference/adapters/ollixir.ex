defmodule Inference.Adapters.Ollixir do
  @moduledoc """
  Optional adapter for local or remote Ollama servers via `Ollixir`.

  This adapter requires the consuming application to include `{:ollixir, "~> 0.2.1"}`.
  Locality is derived from the configured Ollama endpoint URL (defaulting to
  explicit `"http://127.0.0.1:11434"` when no `:client`, `:base_url`, or `:host`
  option is passed), never from the adapter name alone.

  ## Adapter Options (`client.adapter_opts`)

  - `:base_url` / `:host` - Ollama server URL (default: `"http://127.0.0.1:11434"`).
  - `:api_key` - Optional bearer token for remote/authenticated Ollama hosts.
  - `:client` - Pre-built `Ollixir` client struct (overrides `:base_url`).
  - `:client_opts` - Extra options forwarded to `Ollixir.init/1`.
  - `:ollixir_module` - Injectable module for tests (default: `Ollixir`).
  """

  @behaviour Inference.Adapter

  alias Inference.Adapters.{LocalStream, Shared}
  alias Inference.{Capability, Client, Error, Locality, Message, Request, StreamEvent}

  @default_base_url "http://127.0.0.1:11434"
  @option_keys [
    :temperature,
    :top_p,
    :top_k,
    :min_p,
    :seed,
    :stop,
    :num_ctx,
    :num_predict,
    :repeat_penalty,
    :presence_penalty,
    :frequency_penalty
  ]

  @impl true
  def provider_kind, do: :local_model_endpoint

  @impl true
  def locality(%Client{} = client) do
    module = ollixir_module(client)

    case Keyword.get(client.adapter_opts, :client) do
      nil ->
        client
        |> configured_base_url()
        |> Locality.locality()

      ollixir_client ->
        client_locality(module, ollixir_client)
    end
  end

  @impl true
  def capabilities(%Client{} = client) do
    module = ollixir_module(client)
    support = if Code.ensure_loaded?(module), do: :supported, else: :unknown

    [
      Capability.new(:response_format_text, support),
      Capability.new(:response_format_json_object, support),
      Capability.new(:response_format_json_schema, support),
      Capability.new(:tools, support),
      Capability.new(:streaming, support),
      Capability.new(:health, support)
    ]
  end

  @impl true
  def health(%Client{} = client) do
    module = ollixir_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, ollixir_client} <- build_client(module, client),
         {:ok, info} <- check_health(module, ollixir_client) do
      {:ok,
       Map.merge(info, %{
         status: :ok,
         adapter: __MODULE__,
         locality: locality(client),
         base_url: resolve_base_url(module, client, ollixir_client)
       })}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  @impl true
  def complete(%Client{} = client, %Request{} = request) do
    module = ollixir_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, model} <- resolve_model(client, request),
         {:ok, ollixir_client} <- build_client(module, client),
         params <- build_chat_params(client, request, model, false),
         {:ok, result} <- call_chat(module, ollixir_client, params) do
      {:ok, build_response(result, client, request, model, module, ollixir_client)}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  @impl true
  def stream(%Client{} = client, %Request{} = request) do
    module = ollixir_module(client)

    with :ok <- Shared.ensure_dependency(module),
         {:ok, model} <- resolve_model(client, request),
         {:ok, ollixir_client} <- build_client(module, client),
         params <- build_chat_params(client, request, model, true),
         {:ok, raw_stream} <- call_chat(module, ollixir_client, params) do
      {:ok, normalize_stream(raw_stream)}
    else
      {:error, reason} -> {:error, Shared.normalize_error(reason, adapter: __MODULE__)}
    end
  end

  defp ollixir_module(%Client{adapter_opts: opts}) do
    Keyword.get(opts, :ollixir_module, Ollixir)
  end

  defp configured_base_url(%Client{adapter_opts: opts}) do
    Keyword.get(opts, :base_url) || Keyword.get(opts, :host) || @default_base_url
  end

  defp client_locality(module, ollixir_client) do
    cond do
      exported?(module, :locality, 1) ->
        normalize_locality(module.locality(ollixir_client))

      exported?(module, :base_url, 1) ->
        ollixir_client |> module.base_url() |> Locality.locality()

      true ->
        map_base_url_locality(ollixir_client)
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

        if function_exported?(module, :init, 1) do
          # credo:disable-for-next-line Credo.Check.Refactor.Apply
          {:ok, apply(module, :init, [init_opts])}
        else
          {:error, Error.missing_dependency(module, function: :init)}
        end

      existing ->
        {:ok, existing}
    end
  end

  defp check_health(module, ollixir_client) do
    cond do
      function_exported?(module, :version, 1) ->
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        normalize_version_result(apply(module, :version, [ollixir_client]))

      function_exported?(module, :heartbeat, 1) ->
        # credo:disable-for-next-line Credo.Check.Refactor.Apply
        normalize_heartbeat_result(apply(module, :heartbeat, [ollixir_client]))

      true ->
        {:error, Error.unsupported_capability(:health, adapter: __MODULE__)}
    end
  end

  defp normalize_version_result({:ok, %{"version" => version}}), do: {:ok, %{version: version}}
  defp normalize_version_result({:ok, %{version: version}}), do: {:ok, %{version: version}}
  defp normalize_version_result({:ok, body}) when is_map(body), do: {:ok, %{details: body}}
  defp normalize_version_result({:error, reason}), do: {:error, reason}

  defp normalize_heartbeat_result({:ok, true}), do: {:ok, %{}}
  defp normalize_heartbeat_result({:error, reason}), do: {:error, reason}

  defp call_chat(module, ollixir_client, params) do
    if function_exported?(module, :chat, 2) do
      # credo:disable-for-next-line Credo.Check.Refactor.Apply
      apply(module, :chat, [ollixir_client, params])
    else
      {:error, Error.missing_dependency(module, function: :chat)}
    end
  end

  defp resolve_model(%Client{} = client, %Request{} = request) do
    case request.model || client.model do
      model when is_binary(model) and model != "" -> {:ok, model}
      _other -> {:error, Error.invalid(:model, "Ollixir model is required")}
    end
  end

  defp build_chat_params(%Client{} = client, %Request{} = request, model, stream?) do
    merged = Shared.request_opts(client, request)
    messages = Enum.map(request.messages, &encode_message/1)
    format = map_response_format(request.response_format)
    options = build_ollama_options(merged)

    [model: model, messages: messages, stream: stream?]
    |> maybe_put_kw(:format, format)
    |> maybe_put_nonempty_map(:options, options)
    |> maybe_put_kw(:think, Keyword.get(merged, :think))
    |> maybe_put_kw(:keep_alive, Keyword.get(merged, :keep_alive))
    |> maybe_put_kw(:tools, Keyword.get(merged, :tools))
    |> maybe_put_kw(:truncate, Keyword.get(merged, :truncate))
    |> maybe_put_kw(:shift, Keyword.get(merged, :shift))
    |> maybe_put_kw(:runner, Keyword.get(merged, :runner))
  end

  defp build_ollama_options(merged) do
    base =
      case Keyword.get(merged, :options) do
        map when is_map(map) -> map
        kw when is_list(kw) -> Map.new(kw)
        _ -> %{}
      end

    merged =
      case Keyword.get(merged, :max_tokens) do
        nil -> merged
        max_tokens -> Keyword.put_new(merged, :num_predict, max_tokens)
      end

    Enum.reduce(@option_keys, base, fn key, acc ->
      case Keyword.get(merged, key) do
        nil -> acc
        value -> Map.put_new(acc, key, value)
      end
    end)
  end

  defp map_response_format(nil), do: nil
  defp map_response_format(:text), do: nil
  defp map_response_format({:json, :object}), do: "json"
  defp map_response_format({:json_schema, %{schema: schema}}) when is_map(schema), do: schema

  defp map_response_format({:json_schema, %{schema: schema}}) when is_list(schema),
    do: Map.new(schema)

  defp encode_message(%Message{role: role, content: content}) do
    %{role: Atom.to_string(role), content: content}
  end

  defp build_response(result, client, request, model, module, ollixir_client) do
    message = fetch(result, :message) || %{}
    text = extract_message_content(message, result)
    tool_calls = fetch(message, :tool_calls) || []
    usage = extract_usage(result)
    finish_reason = fetch(result, :done_reason) || if(fetch(result, :done), do: "stop")
    object = maybe_decode_json_object(request.response_format, text)

    Shared.response_from_result(result, client, request,
      model: fetch(result, :model) || model,
      text: text,
      object: object,
      usage: usage,
      finish_reason: finish_reason,
      metadata: %{
        locality: locality(client),
        base_url: resolve_base_url(module, client, ollixir_client),
        thinking: fetch(message, :thinking)
      }
    )
    |> Map.put(:tool_calls, tool_calls)
  end

  defp normalize_stream(raw_stream) do
    initial_acc = %{
      tool_calls: [],
      malformed_tool_call?: false,
      done?: false,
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
    message = fetch(chunk, :message) || %{}
    events = delta_events(fetch(message, :content), chunk)
    done? = fetch(chunk, :done) == true
    usage = extract_usage(chunk)

    next_acc =
      acc
      |> merge_tool_calls(fetch(message, :tool_calls), chunk)
      |> Map.merge(%{
        done?: acc.done? or done?,
        finish_reason: fetch(chunk, :done_reason) || acc.finish_reason,
        usage: usage || acc.usage,
        last_raw: chunk
      })

    {events, next_acc}
  end

  defp delta_events(content, chunk) when is_binary(content) and content != "" do
    [%StreamEvent{type: :delta, data: content, metadata: %{raw: chunk}}]
  end

  defp delta_events(_content, _chunk), do: []

  defp merge_tool_calls(acc, nil, _chunk), do: acc
  defp merge_tool_calls(acc, [], _chunk), do: acc

  defp merge_tool_calls(acc, calls, chunk) when is_list(calls) do
    %{acc | tool_calls: acc.tool_calls ++ Enum.map(calls, &{&1, chunk})}
  end

  defp merge_tool_calls(acc, _invalid, _chunk) do
    %{acc | malformed_tool_call?: true}
  end

  defp finalize_stream(%{done?: false}) do
    {:error,
     LocalStream.incomplete_stream_error(
       __MODULE__,
       "Ollama stream ended before terminal done marker"
     )}
  end

  defp finalize_stream(%{malformed_tool_call?: true}) do
    {:error,
     LocalStream.invalid_tool_call_error(
       __MODULE__,
       "Ollama stream emitted a non-list message.tool_calls payload",
       reason: :malformed_tool_calls
     )}
  end

  defp finalize_stream(%{done?: true} = acc) do
    case build_tool_call_events(acc.tool_calls) do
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
           "Ollama stream emitted an invalid or incomplete tool call (#{inspect(reason)})",
           reason: reason
         )}
    end
  end

  defp build_tool_call_events(entries) do
    entries
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, []}, fn {{raw_call, raw_chunk}, idx}, {:ok, acc} ->
      case LocalStream.validate_tool_call(raw_call, %{raw: raw_chunk, tool_index: idx}) do
        {:ok, event} -> {:cont, {:ok, [event | acc]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, events} -> {:ok, Enum.reverse(events)}
      error -> error
    end
  end

  defp extract_message_content(message, result) do
    fetch(message, :content) || fetch(result, :response) || ""
  end

  defp extract_usage(result) do
    prompt_tokens = fetch(result, :prompt_eval_count)
    completion_tokens = fetch(result, :eval_count)

    if is_integer(prompt_tokens) or is_integer(completion_tokens) do
      %{
        prompt_tokens: prompt_tokens || 0,
        completion_tokens: completion_tokens || 0,
        total_tokens: (prompt_tokens || 0) + (completion_tokens || 0)
      }
    else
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

  defp resolve_base_url(module, client, ollixir_client) do
    if Code.ensure_loaded?(module) and function_exported?(module, :base_url, 1) do
      module.base_url(ollixir_client)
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

  defp maybe_put_nonempty_map(kw, _key, map) when map_size(map) == 0, do: kw
  defp maybe_put_nonempty_map(kw, key, map), do: Keyword.put(kw, key, map)
end
