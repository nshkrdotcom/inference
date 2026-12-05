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

  alias Inference.Adapters.Shared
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
    :cache_prompt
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
         {:ok, payload} <- build_chat_payload(client, request, false),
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
         {:ok, payload} <- build_chat_payload(client, request, true),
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

    with {:ok, response_format} <- map_response_format(request.response_format) do
      payload =
        %{"messages" => messages, "stream" => stream?}
        |> maybe_put_map("model", model)
        |> maybe_put_map("response_format", response_format)
        |> put_passthrough_options(merged)

      {:ok, payload}
    end
  end

  defp put_passthrough_options(payload, merged) do
    Enum.reduce(@passthrough_keys, payload, fn key, acc ->
      maybe_put_map(acc, Atom.to_string(key), Keyword.get(merged, key))
    end)
  end

  defp map_response_format(nil), do: {:ok, nil}
  defp map_response_format(:text), do: {:ok, nil}
  defp map_response_format({:json, :object}), do: {:ok, %{"type" => "json_object"}}

  defp map_response_format({:json_schema, %{name: name, schema: schema, strict: strict}}) do
    normalized_schema = if is_list(schema), do: Map.new(schema), else: schema

    {:ok,
     %{
       "type" => "json_schema",
       "json_schema" => %{
         "name" => name,
         "strict" => strict,
         "schema" => normalized_schema
       }
     }}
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
    Stream.flat_map(raw_stream, fn chunk ->
      choice = first_choice(chunk)
      delta = fetch(choice, :delta) || %{}
      content = fetch(delta, :content)
      finish_reason = fetch(choice, :finish_reason)

      events =
        if is_binary(content) and content != "" do
          [%StreamEvent{type: :delta, data: content, metadata: %{raw: chunk}}]
        else
          []
        end

      if is_nil(finish_reason) do
        events
      else
        done_event = %StreamEvent{
          type: :done,
          data: %{finish_reason: finish_reason, usage: extract_usage(chunk)},
          metadata: %{raw: chunk}
        }

        events ++ [done_event]
      end
    end)
  end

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
