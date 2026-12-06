defmodule Inference do
  @moduledoc """
  Facade for semantic model inference.

  The facade accepts an `Inference.Client` and either prompt text, message
  lists, or an `Inference.Request`. Provider-specific behavior stays behind the
  configured adapter module.
  """

  alias Inference.{
    Adapter,
    Capability,
    Client,
    Error,
    Execution,
    GovernedAuthority,
    Locality,
    ManagedResult,
    Request
  }

  @doc """
  Builds a client.
  """
  @spec client(keyword() | map()) :: {:ok, Client.t()} | {:error, Error.t()}
  def client(attrs), do: Client.new(attrs)

  @doc """
  Reports the capabilities of a configured client before dispatch.
  """
  @spec capabilities(Client.t()) :: [Capability.t()]
  def capabilities(%Client{} = client), do: Adapter.capabilities(client)

  @doc """
  Reports whether a client or URL is configured to target a `:local` (loopback)
  or `:remote` HTTP destination.

  Inspects the configured endpoint host only; does not detect local reverse
  proxies or tunnels forwarding traffic remotely.
  """
  @spec locality(Client.t() | String.t() | URI.t()) :: Locality.t()
  def locality(target), do: Locality.locality(target)

  @doc """
  Returns `true` if a client or URL is configured to target a loopback HTTP
  endpoint (`localhost`, `127.0.0.0/8`, or `::1`).
  """
  @spec local?(Client.t() | String.t() | URI.t()) :: boolean()
  def local?(target), do: Locality.local?(target)

  @doc """
  Probes endpoint health when the client's adapter supports `health/1`.
  """
  @spec health(Client.t()) :: {:ok, map()} | {:error, Error.t()}
  def health(%Client{} = client) do
    with :ok <- ensure_adapter(client.adapter, :health, 1),
         :ok <- Client.validate_adapter_kind(client) do
      client.adapter.health(client)
      |> ManagedResult.sanitize(client)
    end
  rescue
    exception ->
      {:error, Error.adapter_exception(exception, adapter: client.adapter)}
      |> ManagedResult.sanitize(client)
  end

  @doc """
  Builds a client or raises when invalid.
  """
  @spec client!(keyword() | map()) :: Client.t()
  def client!(attrs), do: Client.new!(attrs)

  @doc """
  Runs a completion through the configured adapter.
  """
  @spec complete(Client.t(), Request.input() | Request.t(), keyword()) ::
          {:ok, Inference.Response.t()} | {:error, Error.t()}
  def complete(%Client{} = client, input, opts \\ []) do
    with {:ok, request} <- Request.new(input, opts),
         :ok <- GovernedAuthority.reject_direct_request_options(client, request),
         :ok <- Locality.enforce(client, request, opts),
         :ok <- ensure_adapter(client.adapter, :complete, 2),
         :ok <- Client.validate_adapter_kind(client) do
      client.adapter.complete(client, request)
      |> ManagedResult.sanitize(client)
    end
  rescue
    exception ->
      {:error, Error.adapter_exception(exception, adapter: client.adapter)}
      |> ManagedResult.sanitize(client)
  end

  @doc """
  Starts a streaming completion when the adapter supports it.
  """
  @spec stream(Client.t(), Request.input() | Request.t(), keyword()) ::
          {:ok, Enumerable.t()} | {:error, Error.t()}
  def stream(%Client{} = client, input, opts \\ []) do
    with {:ok, request} <- Request.new(input, opts),
         :ok <- GovernedAuthority.reject_direct_request_options(client, request),
         :ok <- Locality.enforce(client, request, opts),
         :ok <- ensure_adapter(client.adapter, :stream, 2),
         :ok <- Client.validate_adapter_kind(client) do
      client.adapter.stream(client, request)
      |> ManagedResult.sanitize_stream(client)
    end
  rescue
    exception ->
      {:error, Error.adapter_exception(exception, adapter: client.adapter)}
      |> ManagedResult.sanitize(client)
  end

  @doc "Starts an execution through an adapter that implements the lifecycle contract."
  def start(%Client{} = client, input, opts) do
    Execution.start(client, input, opts, :complete)
  end

  @doc "Starts an execution and returns its event stream and settlement handle."
  def start_stream(%Client{} = client, input, opts) do
    with {:ok, execution} <- Execution.start(client, input, opts, :stream) do
      {:ok, execution, Execution.stream_events(execution)}
    end
  end

  defdelegate cancel(execution, reason), to: Execution
  defdelegate await(execution, timeout_ms), to: Execution
  defdelegate close(execution, reason, timeout_ms), to: Execution
  defdelegate stream_events(execution), to: Execution

  defp ensure_adapter(adapter, function, arity) when is_atom(adapter) do
    cond do
      not Code.ensure_loaded?(adapter) ->
        {:error, Error.missing_dependency(adapter)}

      not function_exported?(adapter, function, arity) ->
        {:error,
         Error.unsupported_capability(function,
           adapter: adapter,
           message: "#{inspect(adapter)} does not implement #{function}/#{arity}"
         )}

      true ->
        :ok
    end
  end
end
