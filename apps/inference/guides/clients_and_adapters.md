# Clients And Adapters

`Inference.Client` selects the adapter and carries defaults for a provider call.

```elixir
client =
  Inference.Client.new!(
    adapter: Inference.Adapters.Mock,
    provider: :mock,
    model: "mock-fast",
    defaults: [temperature: 0.2],
    adapter_opts: [response_text: "ok"]
  )
```

Then call through the facade:

```elixir
{:ok, response} = Inference.complete(client, "Hello")
```

## Adapter Behaviour

Adapter modules implement `Inference.Adapter`:

```elixir
@callback provider_kind() ::
            :model_endpoint | :local_model_endpoint | :agent_session

@callback complete(Inference.Client.t(), Inference.Request.t()) ::
            {:ok, Inference.Response.t()} | {:error, Inference.Error.t()}

@callback stream(Inference.Client.t(), Inference.Request.t()) ::
            {:ok, Enumerable.t()} | {:error, Inference.Error.t()}
```

`stream/2` is optional at the behaviour level. If an adapter module exposes
`stream/2` but does not support streaming yet, return
`Inference.Error` with category `:unsupported_capability`.

Clients admit `:model_endpoint` and `:local_model_endpoint` by default. An
agent-session caller must opt in explicitly:

```elixir
Inference.Client.new!(
  adapter: Inference.Adapters.ASM,
  admitted_kinds: [:agent_session],
  provider: :codex,
  model: "gpt-6.2-sol",
  defaults: [lane: :sdk]
)
```

Adapters without `provider_kind/0`, adapters that report a value outside the
closed set, and kinds outside the client's `:admitted_kinds` fail before
adapter dispatch. Admission never relies on a module name.

## Adapter Modules

The package includes:

- `Inference.Adapters.Mock`
- `Inference.Adapters.Ollixir`
- `Inference.Adapters.LlamaCpp`
- `Inference.Adapters.ASM`
- `Inference.Adapters.GeminiEx`
- `Inference.Adapters.ReqLlmNext`
- `Inference.Adapters.ReqLLM`

`Ollixir` and `LlamaCpp` report `:local_model_endpoint` (admitted by default),
the four cloud/mock adapters report `:model_endpoint`, and `ASM` reports
`:agent_session`.

## Endpoint Locality & `require_local: true`

Locality is determined from the resolved endpoint host, never from the adapter
name alone — for example, `Inference.Adapters.Ollixir` can target either
`http://127.0.0.1:11434` (`:local`) or a remote Ollama host (`:remote`).

```elixir
local_ollama =
  Inference.client!(
    adapter: Inference.Adapters.Ollixir,
    model: "qwen3:14b",
    adapter_opts: [base_url: "http://127.0.0.1:11434"]
  )

Inference.locality(local_ollama) #=> :local
{:ok, _resp} = Inference.complete(local_ollama, "Hello", require_local: true)

remote_ollama =
  Inference.client!(
    adapter: Inference.Adapters.Ollixir,
    model: "qwen3:14b",
    adapter_opts: [base_url: "https://ollama.example.com"]
  )

Inference.locality(remote_ollama) #=> :remote
{:error, %Inference.Error{reason: :remote_endpoint_disallowed}} =
  Inference.complete(remote_ollama, "Sensitive data", require_local: true)
```

Adapters may also implement optional `health/1` and `locality/1` callbacks,
exposed via `Inference.health/1`, `Inference.locality/1`, and `Inference.local?/1`.

Only the mock adapter is fully self-contained. Other adapters require the
consuming application or live example script to install the underlying provider
dependency.

Adapters may also honor adapter-specific entries in `Inference.Request.options`.
The compatibility adapters currently use this for migration support:

- `Inference.Adapters.ReqLLM` accepts `:prompt` to preserve caller-native prompt
  shape, `:api_key` for per-call credentials, `:tools` for portable tool
  structs, and `:tool_choice` for provider tool-selection controls.
- `Inference.Adapters.ASM` accepts `:prompt` to preserve raw CLI prompt text and
  converts string sessions to ASM `:session_id` options. `:prompt` is internal
  to the inference adapter and is removed before query, session, or stream
  options are passed to Agent Session Manager. ASM validates the final option
  list itself, so the adapter forwards provider-native options rather than
  pre-judging them; it still rejects tool keys such as `:tools`, `:tool_choice`,
  `:host_tools`, and `:dynamic_tools` until ASM exposes a proven all-provider
  tool contract, and it locks `completion_only: true` on every call. Before
  query or stream dispatch, it consults ASM's provider feature catalog. Claude
  and Codex currently prove completion-only inference; Amp, Antigravity, and
  Grok remain recognized agent-session providers but are refused by this
  semantic adapter.
  Gemini CLI is retired. Antigravity is the current Google coding-agent SDK;
  `GeminiEx` remains the distinct direct Gemini API adapter.

These options are intentionally adapter-bound. Core application code should
prefer the stable request fields unless it is implementing a compatibility
wrapper for an existing API.

## Governed authority boundary

Standalone clients continue to pass direct providers, models, defaults, and
adapter options. Governed clients use `:governed_authority` instead. That packet
materializes bounded adapter, provider, and model values while carrying only
refs for authority, execution context, endpoint, provider account, credential,
target, model, and service identity.

When `:governed_authority` is present, direct provider keys, endpoint auth,
service identity secrets, model-account secrets, raw env functions, adapter
defaults, and request-level API keys are rejected before adapter dispatch. The
ReqLLM compatibility adapter keeps its standalone env fallback, but skips that
fallback for governed clients.

Adapters should propagate provider usage, cost, finish reason, and tool-call
fields onto `Inference.Response` whenever the underlying runtime reports them.
The shared response helper extracts those fields from map or struct provider
results.

## Contract-Preservation Checklist

Use this checklist before changing a shared adapter boundary:

- `Inference.Client.defaults` are merged into request execution options.
- `Inference.Request.options` are accepted only for adapter-owned semantics.
- Request-level options override client defaults.
- Internal compatibility options are consumed internally or documented as
  forwarded provider options.
- Usage, cost, finish reason, object output, and tool calls are copied when the
  provider/runtime reports them.
- Provider-reported values are never invented by the shared package.
- Adapter tests prove the option precedence and response-field propagation that
  downstream governed adapters depend on.


## Optional lifecycle interface

Adapters that implement `Inference.ExecutionAdapter` can be selected for
`Inference.start/3` and `Inference.start_stream/3`. These functions return a
handle to the caller and keep execution controls separate from model options.
Use `Inference.cancel/2` to request stop and `Inference.await/2` to observe
settlement. `Inference.close/3` combines these calls under one caller wait budget.
A successful cancellation acknowledgment does not prove lower work stopped.
Only request strict stop evidence that the selected binding advertises.

Existing `Inference.complete/3` and `Inference.stream/3` still work with legacy
adapters. A legacy adapter cannot acquire physical stopping capabilities merely
by being wrapped in a caller task. The Mock adapter provides already-decided
responses for facade and demand examples without advertising physical stop.

## Stopping a dedicated run

For a dedicated local ASM stream, pass `required_stop_evidence: [:transport_closed]` to `Inference.start_stream/3`. Match `{:ok, execution, events}` and consume the stream once. Inspect `cleanup.evidence` in the terminal result returned through `Inference.await/2`.

A cancellation acknowledgment records the decision. Check the receipt for
`:transport_closed` before reusing resources. A wait timeout leaves cleanup
running. Local transport closure cannot prove descendant exit, remote
termination or the end of billing.
