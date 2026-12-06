defmodule Inference.Locality do
  @moduledoc """
  Endpoint locality inspection and fail-closed `require_local` enforcement.

  Locality classifies the configured HTTP destination host, never the adapter
  name alone. An endpoint is `:local` if and only if its configured host is a
  loopback address (`localhost`, `127.0.0.0/8`, or `::1`). Any other host,
  wildcard bind address (`0.0.0.0`, `::`), missing endpoint, or invalid URL
  fails closed to `:remote`.

  > #### Proxy & Forwarding Assumption
  >
  > `Inference.Locality` verifies the configured HTTP destination only. It does
  > not inspect whether a local reverse proxy, SSH tunnel, or forwarding service
  > listening on loopback routes inference traffic to a remote host. Deployments
  > requiring strict on-machine inference must ensure loopback endpoints bind
  > directly to local inference runtimes.
  """

  alias Inference.{Client, Error, Request}

  @type t :: :local | :remote

  @doc """
  Determines whether a client or URL targets a `:local` (loopback) or `:remote`
  endpoint.
  """
  @spec locality(Client.t() | String.t() | URI.t()) :: t()
  def locality(%Client{} = client) do
    adapter = client.adapter

    cond do
      is_atom(adapter) and Code.ensure_loaded?(adapter) and
          function_exported?(adapter, :locality, 1) ->
        case adapter.locality(client) do
          :local -> :local
          _other -> :remote
        end

      endpoint = explicit_endpoint(client) ->
        locality(endpoint)

      true ->
        :remote
    end
  end

  def locality(url) when is_binary(url) or is_struct(url, URI) do
    if local_url?(url), do: :local, else: :remote
  end

  def locality(_other), do: :remote

  @doc """
  Returns `true` if the client or URL targets a loopback endpoint.
  """
  @spec local?(Client.t() | String.t() | URI.t()) :: boolean()
  def local?(target), do: locality(target) == :local

  @doc """
  Checks whether a URL or bare host string points to a loopback address.
  """
  @spec local_url?(String.t() | URI.t()) :: boolean()
  def local_url?(%URI{} = uri), do: local_url?(URI.to_string(uri))

  def local_url?(url) when is_binary(url) do
    trimmed = String.trim(url)

    case parse_http_url(trimmed) do
      {:ok, %URI{host: host}} -> loopback_host?(host)
      {:error, _} -> false
    end
  end

  def local_url?(_other), do: false

  @doc """
  Enforces `require_local: true` when requested via call options, request
  options, or client defaults. Fails closed with
  `{:error, %Inference.Error{reason: :remote_endpoint_disallowed}}` for any
  non-loopback endpoint.
  """
  @spec enforce(Client.t(), Request.t(), keyword()) :: :ok | {:error, Error.t()}
  def enforce(%Client{} = client, %Request{} = request, opts \\ []) do
    if require_local?(client, request, opts) do
      case locality(client) do
        :local ->
          :ok

        :remote ->
          {:error,
           Error.remote_endpoint_disallowed(
             adapter: client.adapter,
             provider: client.provider,
             locality: :remote
           )}
      end
    else
      :ok
    end
  end

  @doc """
  Returns `true` if `require_local: true` is active for this call.
  """
  @spec require_local?(Client.t(), Request.t(), keyword()) :: boolean()
  def require_local?(%Client{} = client, %Request{} = request, opts \\ []) do
    Keyword.get(opts, :require_local) == true or
      Keyword.get(request.options, :require_local) == true or
      Keyword.get(client.defaults, :require_local) == true
  end

  defp explicit_endpoint(%Client{adapter_opts: opts}) when is_list(opts) do
    Keyword.get(opts, :base_url) ||
      Keyword.get(opts, :url) ||
      Keyword.get(opts, :endpoint) ||
      Keyword.get(opts, :host)
  end

  defp parse_http_url(""), do: {:error, :empty}

  defp parse_http_url(url) do
    candidate =
      if String.contains?(url, "://") do
        url
      else
        normalize_bare_host(url)
      end

    with {:ok, %URI{scheme: scheme, host: host, port: port, userinfo: nil} = uri} <-
           URI.new(candidate),
         true <- scheme in ["http", "https"] and is_binary(host) and host != "",
         true <- is_integer(port) and port in 1..65_535 do
      {:ok, uri}
    else
      _ -> {:error, :invalid_url}
    end
  end

  defp normalize_bare_host(host) do
    [authority | _] = String.split(host, ["/", "?", "#"], parts: 2)

    normalized =
      cond do
        String.starts_with?(authority, ":") and not String.starts_with?(authority, "::") ->
          "localhost" <> host

        not String.starts_with?(authority, "[") and
            length(:binary.matches(authority, ":")) > 1 ->
          String.replace_prefix(host, authority, "[" <> authority <> "]")

        true ->
          host
      end

    "http://" <> normalized
  end

  defp loopback_host?(host) when is_binary(host) do
    normalized =
      host
      |> String.trim()
      |> String.trim_leading("[")
      |> String.trim_trailing("]")
      |> String.trim_trailing(".")
      |> String.downcase()

    if normalized == "localhost" do
      true
    else
      case :inet.parse_address(String.to_charlist(normalized)) do
        {:ok, {127, _, _, _}} -> true
        {:ok, {0, 0, 0, 0, 0, 0, 0, 1}} -> true
        _ -> false
      end
    end
  end

  defp loopback_host?(_), do: false
end
