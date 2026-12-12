# Optional Providers

Optional provider support means the consuming app opts into provider
dependencies. It does not mean this repository publishes a package per adapter.

## Mock

No extra dependency is required:

```elixir
{:inference, "~> 0.6.1"}
```

## Ollixir (Local or Remote Ollama)

Install `ollixir` in the consuming app:

```elixir
{:inference, "~> 0.6.1"},
{:ollixir, "~> 0.2.1"}
```

Use `Inference.Adapters.Ollixir` with `adapter_opts: [base_url: "http://127.0.0.1:11434"]`
(default loopback) or a remote Ollama host URL. Supports chat completions,
streaming (`:delta` / `:done` events), structured JSON (`{:json, :object}` and
`{:json_schema, ...}`), `Inference.health/1`, and endpoint-based locality
enforcement (`require_local: true`).

## LlamaCppSdk (Local or Remote `llama-server`)

Install `llama_cpp_sdk` in the consuming app:

```elixir
{:inference, "~> 0.6.1"},
{:llama_cpp_sdk, "~> 0.2.0"}
```

Use `Inference.Adapters.LlamaCpp` in client-only HTTP/SSE mode against a running
`llama-server` or `llama-server.exe` (`adapter_opts: [base_url: "http://127.0.0.1:8080"]`).
Supports chat completions, SSE streaming, structured JSON (`{:json, :object}` and
`{:json_schema, ...}`), GBNF `grammar`, reasoning options, `Inference.health/1`,
and endpoint-based locality enforcement (`require_local: true`).

## GeminiEx

Install the direct Gemini API SDK in the consuming app:

```elixir
{:inference, "~> 0.6.1"},
{:gemini_ex, "~> 0.19.1"}
```

Configure credentials in the SDK, then use `Inference.Adapters.GeminiEx`.
This is a model endpoint. Gemini CLI is retired and is not a compatibility
route for this adapter.

## Agent Session Manager

Install Agent Session Manager in the consuming app:

```elixir
{:inference, "~> 0.6.1"},
{:agent_session_manager, "~> 0.17.9"},
{:claude_agent_sdk, "~> 0.21.2"} # for the Claude SDK lane
```

Use `Inference.Adapters.ASM` with a provider atom or session reference.
For Codex, set `defaults: [lane: :core]`. ASM 0.17.9 uses CLI Subprocess
Core 0.10.5 without a separate Codex SDK dependency. With Codex SDK 0.22.2,
the ASM completion-only SDK lane sends a `features.skills` override that
Codex CLI 0.177.1 rejects.

ASM reports `:agent_session`, so clients must set
`admitted_kinds: [:agent_session]`. Antigravity is the current Google
coding-agent SDK behind the ASM family; it is distinct from the direct Gemini
API provided by `GeminiEx`.

The adapter supports normal query calls and managed streaming sessions when the
installed ASM module exposes `query/3`, `start_session/1`, `stream/3`, and
`stop_session/1`. String sessions are passed to ASM as `:session_id` while the
provider atom remains the query target; pid sessions are treated as external
sessions.

The ASM adapter is intentionally common-only and completion-only. ASM owns the
run-path option gate (`ASM.Options.validate/2`), so the adapter does not call
ASM's strict-common preflight from the outside; it maps the neutral request onto
ASM options, locks `completion_only: true`, and rejects tool-bearing requests
until ASM has a documented all-provider host-tool contract.

ASM recognizes five coding-agent providers. Inference admits only providers
whose SDK feature manifest proves `completion_only: true`:

| ASM provider | Backend | Completion-only inference | JSON Schema |
|---|---|---:|---:|
| Claude | `claude_agent_sdk` | supported | supported |
| Codex | ASM Core lane | supported | supported |
| Amp | `amp_sdk` | unsupported | unsupported |
| Antigravity | `antigravity_cli_sdk` | unsupported | unsupported |
| Cursor | `cursor_cli_sdk` | unsupported | unsupported |

Amp, Antigravity, and Cursor remain valid ASM providers for agent-session work,
but Inference refuses them before query or stream dispatch. This is deliberate:
the semantic adapter never relaxes its completion-only profile to make a
provider appear compatible.

A `{:json_schema, %{schema: schema}}` response format becomes ASM's
`:output_schema` option (inline JSON for Claude, a materialized schema file for
Codex). Schemaless `{:json, :object}` mode is refused, because ASM structured
output is schema-driven.

`Inference.capabilities/1` answers both the completion-only and JSON Schema
questions. The claims are read at runtime from ASM's own feature manifest using
`ASM.ProviderFeatures.common_feature/2`. A provider that declares no feature —
or an application that has not installed ASM at all — reports `:unknown`
rather than assumed support. Tests can inject a stand-in through the
`:asm_provider_features_module` adapter option, the same way `:asm_module`
overrides the runtime module.

## ReqLlmNext

Install ReqLlmNext where broad hosted-provider coverage is needed:

```elixir
{:inference, "~> 0.6.1"},
{:req_llm_next, "..."}
```

Use `Inference.Adapters.ReqLlmNext`.

## ReqLLM Compatibility

`Inference.Adapters.ReqLLM` is for compatibility with existing users. Prefer
ReqLlmNext for new broad hosted-provider work.

```elixir
{:inference, "~> 0.6.1"},
{:req_llm, "~> 1.32.0"}
```

The compatibility adapter supports text generation, structured object
generation through `generate_object/4`, provider key aliasing for OpenAI,
Gemini, and Anthropic, and portable tool structs that expose `:name`,
`:description`, `:input_schema`, and `:run`. For Anthropic, the adapter
defaults to `claude-haiku-5-5` when neither the request nor the client
chooses a model.

For standalone clients, the compatibility adapter can still use provider-local
env configured by the consuming application. For governed clients, env fallback
is skipped and direct provider keys are rejected before adapter dispatch.

## Missing Dependencies

If an adapter is selected but its underlying provider module is unavailable, the
adapter returns `Inference.Error` with category `:missing_dependency`.
