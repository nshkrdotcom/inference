# Live Local llama-server Example via Inference.Adapters.LlamaCpp
#
# Run from the inference repository root:
#   elixir examples/live_llama_cpp.exs
#
# Optional environment variables:
#   LLAMA_SERVER_URL - llama-server URL (default: http://127.0.0.1:8080)
#   LLAMA_MODEL      - Optional model alias (default: "local")
#   LLAMA_API_KEY    - Optional bearer token

llama_sibling = Path.expand("../../llama_cpp_sdk", __DIR__)

llama_dep =
  if File.exists?(Path.join(llama_sibling, "mix.exs")) do
    {:llama_cpp_sdk, path: llama_sibling}
  else
    {:llama_cpp_sdk, "~> 0.2.0"}
  end

Mix.install([
  {:inference, path: Path.expand("../apps/inference", __DIR__)},
  llama_dep
])

base_url = System.get_env("LLAMA_SERVER_URL") || "http://127.0.0.1:8080"
model = System.get_env("LLAMA_MODEL") || "local"
api_key = System.get_env("LLAMA_API_KEY")

client =
  Inference.client!(
    adapter: Inference.Adapters.LlamaCpp,
    provider: :llama_cpp,
    model: model,
    adapter_opts: [base_url: base_url] ++ if(api_key, do: [api_key: api_key], else: [])
  )

IO.puts("== Inference -> LlamaCpp Live Check ==")
IO.puts("Endpoint : #{base_url}")
IO.puts("Locality : #{Inference.locality(client)} (local?: #{Inference.local?(client)})")

case Inference.health(client) do
  {:ok, health} ->
    IO.puts("Health   : #{inspect(health)}")

  {:error, error} ->
    IO.puts(:stderr, """
    Could not reach llama-server at #{base_url}: #{Exception.message(error)}

    Start a real local llama-server first:
      Linux / WSL : llama-server -m /path/to/model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
      Windows     : llama-server.exe -m C:\\models\\model.gguf --host 127.0.0.1 --port 8080 -ngl 99 -c 8192 --jinja
    """)

    System.halt(1)
end

{:ok, response} =
  Inference.complete(
    client,
    "Reply with a short greeting.",
    max_tokens: 128,
    temperature: 0.2,
    options: [reasoning_effort: "none"],
    require_local: true
  )

IO.puts("Complete : #{String.trim(Inference.Response.text(response))}")
IO.puts("Usage    : #{inspect(response.usage)}")

schema = %{
  "type" => "object",
  "properties" => %{"ok" => %{"type" => "boolean"}},
  "required" => ["ok"],
  "additionalProperties" => false
}

{:ok, json_response} =
  Inference.complete(
    client,
    "Return JSON with ok set to true.",
    max_tokens: 128,
    temperature: 0.0,
    response_format: {:json_schema, %{name: "health_reply", schema: schema, strict: true}},
    options: [reasoning_effort: "none"],
    require_local: true
  )

IO.puts("Schema   : #{inspect(json_response.object)}")

{:ok, grammar_response} =
  Inference.complete(
    client,
    "Answer yes or no: is BEAM a virtual machine?",
    max_tokens: 16,
    temperature: 0.0,
    options: [grammar: ~s(root ::= "yes" | "no"), reasoning_effort: "none"],
    require_local: true
  )

IO.puts("Grammar  : #{inspect(String.trim(Inference.Response.text(grammar_response)))}")

{:ok, stream} =
  Inference.stream(
    client,
    "Count 1, 2, 3.",
    max_tokens: 128,
    temperature: 0.0,
    options: [reasoning_effort: "none"],
    require_local: true
  )

streamed =
  stream
  |> Enum.filter(&(&1.type == :delta))
  |> Enum.map_join(& &1.data)

IO.puts("Stream   : #{String.trim(streamed)}")

# Verify fail-closed require_local guard blocks a remote llama-server host
remote_client =
  Inference.client!(
    adapter: Inference.Adapters.LlamaCpp,
    provider: :llama_cpp,
    model: model,
    adapter_opts: [base_url: "http://10.0.0.50:8080"]
  )

{:error, %{reason: :remote_endpoint_disallowed}} =
  Inference.complete(remote_client, "secret", require_local: true)

IO.puts("Guard    : require_local: true blocked remote llama-server endpoint as expected.")
