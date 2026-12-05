defmodule Inference.Adapters.LlamaCppTest do
  use ExUnit.Case, async: true

  alias Inference.Adapters.LlamaCpp
  alias Inference.{Capability, Error, Response, StreamEvent}

  defmodule FakeLlamaCppClient do
    def new(opts) do
      %{base_url: Keyword.fetch!(opts, :base_url), api_key: Keyword.get(opts, :api_key)}
    end

    def base_url(%{base_url: url}), do: url

    def locality(%{base_url: url}), do: Inference.Locality.locality(url)

    def health(_client), do: {:ok, %{"status" => "ok"}}

    def chat(client, payload) do
      if test_pid = Process.get(:llama_cpp_test_pid) do
        send(test_pid, {:llama_cpp_chat, client, payload})
      end

      case Map.get(payload, "model") do
        "error-503" ->
          {:error,
           %{
             __struct__: LlamaCppSdk.Error,
             type: :http,
             status: 503,
             message: "llama-server HTTP 503: Loading model"
           }}

        "error-decode" ->
          {:error,
           %{
             __struct__: LlamaCppSdk.Error,
             type: :decode,
             status: nil,
             message: "decode failed"
           }}

        model ->
          chat_reply(model, payload)
      end
    end

    defp chat_reply(model, %{"stream" => true}) do
      _ = model

      {:ok,
       [
         %{
           "id" => "chatcmpl-stream",
           "choices" => [%{"delta" => %{"content" => "Hello "}, "finish_reason" => nil}]
         },
         %{
           "id" => "chatcmpl-stream",
           "choices" => [%{"delta" => %{"content" => "llama"}, "finish_reason" => nil}]
         },
         %{
           "id" => "chatcmpl-stream",
           "choices" => [%{"delta" => %{}, "finish_reason" => "stop"}],
           "usage" => %{"prompt_tokens" => 6, "completion_tokens" => 2, "total_tokens" => 8}
         }
       ]}
    end

    defp chat_reply(model, payload) do
      content =
        if is_nil(Map.get(payload, "response_format")),
          do: "Hello from llama-server",
          else: ~s({"result":"verified"})

      {:ok,
       %{
         "id" => "chatcmpl-llama-1",
         "model" => model || "default-gguf",
         "choices" => [
           %{
             "index" => 0,
             "finish_reason" => "stop",
             "message" => %{
               "role" => "assistant",
               "content" => content,
               "reasoning_content" => "checked"
             }
           }
         ],
         "usage" => %{
           "prompt_tokens" => 12,
           "completion_tokens" => 6,
           "total_tokens" => 18
         },
         "timings" => %{"predicted_per_second" => 42.5}
       }}
    end
  end

  setup do
    Process.put(:llama_cpp_test_pid, self())
    on_exit(fn -> Process.delete(:llama_cpp_test_pid) end)
    :ok
  end

  test "reports local_model_endpoint kind, capabilities, locality, and health" do
    assert LlamaCpp.provider_kind() == :local_model_endpoint

    client =
      Inference.client!(
        adapter: LlamaCpp,
        provider: :llama_cpp,
        model: "qwen3-14b",
        adapter_opts: [llama_cpp_module: FakeLlamaCppClient]
      )

    assert Inference.locality(client) == :local
    caps = Inference.capabilities(client)
    assert Capability.supported?(caps, :response_format_text)
    assert Capability.supported?(caps, :response_format_json_object)
    assert Capability.supported?(caps, :response_format_json_schema)
    assert Capability.supported?(caps, :tools)
    assert Capability.supported?(caps, :streaming)
    assert Capability.supported?(caps, :grammar)
    assert Capability.supported?(caps, :health)

    assert {:ok, %{status: :ok, locality: :local, details: %{"status" => "ok"}}} =
             Inference.health(client)
  end

  test "completes chat with json_schema, GBNF grammar, usage, and timings" do
    client =
      Inference.client!(
        adapter: LlamaCpp,
        provider: :llama_cpp,
        model: "qwen3-14b",
        defaults: [temperature: 0.1],
        adapter_opts: [
          base_url: "http://127.0.0.1:8080",
          api_key: "local-secret",
          llama_cpp_module: FakeLlamaCppClient
        ]
      )

    schema = %{
      "type" => "object",
      "properties" => %{"result" => %{"type" => "string"}},
      "required" => ["result"]
    }

    assert {:ok, %Response{} = response} =
             Inference.complete(
               client,
               "Verify",
               max_tokens: 128,
               response_format: {:json_schema, %{name: "verify", schema: schema, strict: true}},
               options: [grammar: ~s(root ::= "ok"), reasoning_effort: "low"],
               require_local: true
             )

    assert response.id == "chatcmpl-llama-1"
    assert response.text == ~s({"result":"verified"})
    assert response.object == %{"result" => "verified"}
    assert response.finish_reason == "stop"
    assert response.usage == %{prompt_tokens: 12, completion_tokens: 6, total_tokens: 18}
    assert response.metadata.locality == :local
    assert response.metadata.timings == %{"predicted_per_second" => 42.5}
    assert response.metadata.reasoning_content == "checked"

    assert_receive {:llama_cpp_chat,
                    %{base_url: "http://127.0.0.1:8080", api_key: "local-secret"}, payload}

    assert payload["model"] == "qwen3-14b"
    assert payload["max_tokens"] == 128
    assert payload["temperature"] == 0.1
    assert payload["grammar"] == ~s(root ::= "ok")
    assert payload["reasoning_effort"] == "low"
    assert payload["response_format"]["type"] == "json_schema"
    assert payload["response_format"]["json_schema"]["name"] == "verify"
    refute Map.has_key?(payload, "require_local")
  end

  test "streams delta and done events" do
    client =
      Inference.client!(
        adapter: LlamaCpp,
        model: "qwen3-14b",
        adapter_opts: [llama_cpp_module: FakeLlamaCppClient]
      )

    assert {:ok, stream} = Inference.stream(client, "hi")
    events = Enum.to_list(stream)

    assert [
             %StreamEvent{type: :delta, data: "Hello "},
             %StreamEvent{type: :delta, data: "llama"},
             %StreamEvent{
               type: :done,
               data: %{
                 finish_reason: "stop",
                 usage: %{prompt_tokens: 6, completion_tokens: 2, total_tokens: 8}
               }
             }
           ] = events
  end

  test "normalizes LlamaCppSdk errors and reports missing dependency" do
    loading_client =
      Inference.client!(
        adapter: LlamaCpp,
        model: "error-503",
        adapter_opts: [llama_cpp_module: FakeLlamaCppClient]
      )

    assert {:error, %Error{category: :provider_error, metadata: %{provider_http_status: 503}}} =
             Inference.complete(loading_client, "hi")

    decode_client =
      Inference.client!(
        adapter: LlamaCpp,
        model: "error-decode",
        adapter_opts: [llama_cpp_module: FakeLlamaCppClient]
      )

    assert {:error, %Error{category: :invalid_response}} =
             Inference.complete(decode_client, "hi")

    missing_client =
      Inference.client!(
        adapter: LlamaCpp,
        model: "qwen3-14b",
        adapter_opts: [llama_cpp_module: NonExistentLlamaCppModule]
      )

    assert {:error, %Error{category: :missing_dependency}} =
             Inference.complete(missing_client, "hi")
  end
end
