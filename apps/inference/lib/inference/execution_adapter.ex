defmodule Inference.ExecutionAdapter do
  @moduledoc """
  Optional lifecycle behaviour for adapters that own or delegate execution.

  Controls are separate from generation options. Implementations own resource
  registration, cancellation, subscriptions, and settlement.
  """

  @type operation :: :complete | :stream
  @type control :: %{
          operation: operation(),
          execution_timeout_ms: pos_integer(),
          cleanup_timeout_ms: pos_integer(),
          owner: pid(),
          parent_scope: term(),
          required_stop_evidence: [atom()]
        }
  @type stop_reply :: :accepted | :already_requested | {:already_decided, decision()}
  @type capability :: :supported | :unsupported | :unknown
  @type decision :: :completed | :failed | :cancelled | :timed_out | :owner_died | :revoked
  @type terminal :: %{
          execution_id: binary(),
          decision: decision(),
          reason: atom() | nil,
          result: Inference.Response.t() | Inference.Error.t() | nil,
          cleanup: %{
            status: :clean | :partial | :failed | :timed_out | :unsupported,
            evidence: [map()],
            unresolved: [binary()]
          },
          usage: %{
            confidence: :exact | :estimated | :partial | :unknown,
            input_tokens: non_neg_integer() | nil,
            output_tokens: non_neg_integer() | nil
          }
        }
  @callback start(Inference.Client.t(), Inference.Request.t(), control()) ::
              {:ok, %{ref: term(), execution_id: binary()}} | {:error, term()}
  @callback cancel(term(), atom(), non_neg_integer()) :: {:ok, stop_reply()} | {:error, term()}
  @callback await(term(), non_neg_integer()) :: {:ok, terminal()} | {:error, term()}
  @type subscription :: %{ref: reference(), delivery_pid: pid()}
  @callback subscribe(term(), pid(), keyword()) :: {:ok, subscription()} | {:error, term()}
  @callback unsubscribe(subscription()) :: :ok | {:error, term()}
  @callback capabilities(Inference.Client.t(), operation()) :: %{atom() => capability()}
end
