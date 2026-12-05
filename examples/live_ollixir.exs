# Live Local Ollama Example via Inference.Adapters.Ollixir
#
# Run from the inference repository root:
#   elixir examples/live_ollixir.exs
#
# Optional environment variables:
#   OLLAMA_HOST  - Ollama server URL (default: http://127.0.0.1:11434)
#   OLLAMA_MODEL - Model name (defaults to first installed local model)

ollixir_sibling = Path.expand("../../ollixir", __DIR__)

ollixir_dep =
  if File.exists?(Path.join(ollixir_sibling, "mix.exs")) do
    {:ollixir, path: ollixir_sibling}
  else
    {:ollixir, "~> 0.2.1"}
  end

Mix.install([
  {:inference, path: Path.expand("../apps/inference", __DIR__)},
  ollixir_dep
])

base_url = System.get_env("OLLAMA_HOST") || "http://127.0.0.1:11434"
raw_client = Ollixir.init(base_url)

model =
  System.get_env("OLLAMA_MODEL") ||
    case Ollixir.list_models(raw_client, response_format: :struct) do
      {:ok, %{models: [first | _]}} -> first.name
      _ -> nil
    end

if is_nil(model) do
  IO.puts(:stderr, """
  Could not find an installed Ollama model at #{base_url}.

  Start Ollama and pull a model:
    Linux / WSL : ollama serve && ollama pull qwen3:4b
    Windows     : winget install Ollama.Ollama && ollama pull qwen3:4b
  """)

  System.halt(1)
end

client =
  Inference.client!(
    adapter: Inference.Adapters.Ollixir,
    provider: :ollama,
    model: model,
    adapter_opts: [base_url: base_url]
  )

IO.puts("== Inference -> Ollixir Live Check ==")
IO.puts("Model    : #{model}")
IO.puts("Locality : #{Inference.locality(client)} (local?: #{Inference.local?(client)})")

{:ok, health} = Inference.health(client)
IO.puts("Health   : #{inspect(health)}")

{:ok, response} =
  Inference.complete(
    client,
    "Reply with the single word OK.",
    max_tokens: 16,
    temperature: 0,
    require_local: true
  )

IO.puts("Complete : #{String.trim(Inference.Response.text(response))}")
IO.puts("Usage    : #{inspect(response.usage)}")

{:ok, stream} =
  Inference.stream(
    client,
    "Count: 1, 2, 3.",
    max_tokens: 24,
    temperature: 0,
    require_local: true
  )

streamed =
  stream
  |> Enum.filter(&(&1.type == :delta))
  |> Enum.map_join(& &1.data)

IO.puts("Stream   : #{String.trim(streamed)}")

# Verify fail-closed require_local guard blocks a remote Ollama host
remote_client =
  Inference.client!(
    adapter: Inference.Adapters.Ollixir,
    provider: :ollama,
    model: model,
    adapter_opts: [base_url: "https://ollama.example.com"]
  )

{:error, %{reason: :remote_endpoint_disallowed}} =
  Inference.complete(remote_client, "secret", require_local: true)

IO.puts("Guard    : require_local: true blocked remote Ollama endpoint as expected.")
