# Live Provider Examples

Tests in this repository use mocks and never call live providers.

Files in this directory are live examples. They run directly and attempt real
provider/runtime calls. Configure the provider credentials required by the
underlying library before running them.

Run examples from the repository root with `elixir`, not `mix test`.

## Local Inference (Ollixir & LlamaCppSdk)

These examples automatically use sibling local checkouts (`../ollixir`,
`../llama_cpp_sdk`) during local development and fall back to Hex packages
(`ollixir ~> 0.2.1`, `llama_cpp_sdk ~> 0.2.0`) when run standalone.

### Ollixir (Local or Remote Ollama)

Start Ollama (`ollama serve` on Linux/WSL, or install via `winget install Ollama.Ollama`
on Windows) with at least one pulled model:

```bash
elixir examples/live_ollixir.exs
```

### LlamaCppSdk (Local or Remote `llama-server`)

Start `llama-server` (`llama-server -m /path/to/model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja`
on Linux/WSL, or `llama-server.exe` via `winget install ggml.llamacpp` on Windows):

```bash
elixir examples/live_llama_cpp.exs
```

Both scripts verify live health, loopback locality, completion, streaming,
structured outputs (plus GBNF grammar for `llama-server`), and confirm that
`require_local: true` fails closed against remote endpoints.

## Concurrent Provider Race

The text race launches GeminiEx, Claude Agent SDK through ASM, and Codex
through ASM concurrently. It prints each real response as it finishes:

```bash
export GEMINI_API_KEY=...
elixir examples/live_provider_race.exs
```

The structured race sends the same three providers a strict JSON Schema and
requires `%{"message" => "hello"}` to reach `Inference.Response.object`:

```bash
export GEMINI_API_KEY=...
elixir examples/live_structured_provider_race.exs
```

Both scripts use the Claude and Codex SDK lanes, use their existing local CLI
authentication, and fail if any provider does not return the expected response.
The local ASM and SDK checkouts must resolve to the same version of
`cli_subprocess_core`. In a managed workspace, select the same local Core
source for all three checkouts before running the race.
The Claude lane defaults to Claude Opus 5.5 (`claude-opus-5-5`).
Optional model overrides are `INFERENCE_RACE_GEMINI_MODEL`,
`INFERENCE_RACE_CLAUDE_MODEL`, and `INFERENCE_RACE_CODEX_MODEL`.

## GeminiEx

Requires the local `gemini_ex` repository and a Gemini API key:

```bash
export GEMINI_API_KEY=...
elixir examples/live_gemini_ex.exs
```

## Agent Session Manager

The standalone Codex examples install ASM 0.17.10 and Codex SDK 0.22.3 from Hex.
Install Make and a C++17 compiler for the native process helper.

The ASM adapter is common-only. Provider-native tool controls are rejected until
ASM has a proven all-provider host-tool contract. Successful completion-only
examples use Claude or Codex; Amp, Antigravity, and Cursor are recognized ASM
providers but are deliberately refused by this semantic adapter.

```bash
elixir examples/asm_adapter/text_only.exs \
  --provider codex \
  --lane sdk \
  --model gpt-6.3-astra \
  --prompt "Reply with exactly: INFERENCE_ASM_OK"

elixir examples/asm_adapter/tools_unsupported.exs \
  --provider codex \
  --model gpt-6.2-sol
```

## ReqLLM Compatibility

Installs the latest compatible Hex package, currently `req_llm ~> 1.32.0`.

```bash
export GEMINI_API_KEY=... # or GOOGLE_API_KEY=...
export INFERENCE_REQ_LLM_PROVIDER=google
export INFERENCE_REQ_LLM_MODEL=gemini-3.1-flash-lite-preview
elixir examples/live_req_llm.exs
```

## ReqLlmNext

Requires the local `reqllm_next` repository or an available package.

```bash
export GEMINI_API_KEY=...
export INFERENCE_REQLLM_NEXT_PROVIDER=google
export INFERENCE_REQLLM_NEXT_MODEL=gemini-3.1-flash-lite-preview
elixir examples/live_reqllm_next.exs
```

## Jido

Jido governed execution is required platform scope owned by
`jido_integration`, not an adapter shipped by `:inference`. Direct examples in
this repository remain standalone provider examples. Governed live-provider
proof must run through the Jido-owned adapter with authority refs, credential
handles or leases, target grants, disposable credentials, and cleanup evidence.
