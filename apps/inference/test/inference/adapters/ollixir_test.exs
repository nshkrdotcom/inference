defmodule Inference.Adapters.OllixirTest do
  use ExUnit.Case, async: true

  alias Inference.Adapters.Ollixir, as: OllixirAdapter
  alias Inference.{Capability, Error, Response, StreamEvent}

  defmodule FakeOllixir do
    def init(opts) do
      %{base_url: Keyword.fetch!(opts, :base_url), api_key: Keyword.get(opts, :api_key)}
    end

    def base_url(%{base_url: url}), do: url

    def locality(%{base_url: url}), do: Inference.Locality.locality(url)

    def version(_client), do: {:ok, %{"version" => "0.40.21"}}

    def chat(client, params) do
      if test_pid = Process.get(:ollixir_test_pid) do
        send(test_pid, {:ollixir_chat, client, params})
      end

      dispatch_chat(Keyword.get(params, :model), params)
    end

    defp dispatch_chat("error-401", _params) do
      {:error,
       %{
         __struct__: Ollixir.ResponseError,
         status: 401,
         message: "unauthorized"
       }}
    end

    defp dispatch_chat("error-conn", _params) do
      {:error,
       %{
         __struct__: Ollixir.ConnectionError,
         message: "connection refused"
       }}
    end

    defp dispatch_chat("stream-tools", _params) do
      {:ok,
       [
         %{
           "model" => "stream-tools",
           "message" => %{
             "content" => "",
             "tool_calls" => [
               %{
                 "id" => "call_1",
                 "type" => "function",
                 "function" => %{
                   "name" => "get_weather",
                   "arguments" => %{"city" => "Honolulu"}
                 }
               },
               %{
                 "id" => "call_2",
                 "function" => %{
                   "name" => "get_time",
                   "arguments" => ~s({"tz":"HST"})
                 }
               }
             ]
           },
           "done" => false
         },
         %{
           "model" => "stream-tools",
           "message" => %{"content" => ""},
           "done" => true,
           "done_reason" => "stop",
           "prompt_eval_count" => 12,
           "eval_count" => 6
         }
       ]}
    end

    defp dispatch_chat("stream-bad-tool", _params) do
      {:ok,
       [
         %{
           "model" => "stream-bad-tool",
           "message" => %{
             "content" => "",
             "tool_calls" => [
               %{
                 "id" => "call_bad",
                 "function" => %{"name" => "get_weather", "arguments" => "{\"city\":"}
               }
             ]
           },
           "done" => false
         },
         %{
           "model" => "stream-bad-tool",
           "message" => %{"content" => ""},
           "done" => true,
           "done_reason" => "stop"
         }
       ]}
    end

    defp dispatch_chat("stream-non-list-tools", _params) do
      {:ok,
       [
         %{
           "model" => "stream-non-list-tools",
           "message" => %{
             "content" => "",
             "tool_calls" => %{"function" => %{"name" => "get_weather", "arguments" => %{}}}
           },
           "done" => false
         },
         %{
           "model" => "stream-non-list-tools",
           "message" => %{"content" => ""},
           "done" => true,
           "done_reason" => "stop"
         }
       ]}
    end

    defp dispatch_chat("stream-truncated", _params) do
      {:ok,
       [
         %{
           "model" => "stream-truncated",
           "message" => %{
             "content" => "partial",
             "tool_calls" => [
               %{
                 "id" => "call_1",
                 "function" => %{
                   "name" => "get_weather",
                   "arguments" => %{"city" => "Honolulu"}
                 }
               }
             ]
           },
           "done" => false
         }
       ]}
    end

    defp dispatch_chat("stream-raises", _params) do
      raising_stream =
        Stream.resource(
          fn -> :open end,
          fn :open ->
            raise %{
              __struct__: Ollixir.ConnectionError,
              __exception__: true,
              message: "socket closed mid-stream"
            }
          end,
          fn _ -> :ok end
        )

      {:ok, raising_stream}
    end

    defp dispatch_chat(model, params), do: chat_reply(model, params)

    defp chat_reply(model, params) do
      if Keyword.get(params, :stream) do
        {:ok,
         [
           %{"model" => model, "message" => %{"content" => "Hello "}, "done" => false},
           %{"model" => model, "message" => %{"content" => "Ollama"}, "done" => false},
           %{
             "model" => model,
             "message" => %{"content" => ""},
             "done" => true,
             "done_reason" => "stop",
             "prompt_eval_count" => 8,
             "eval_count" => 4
           }
         ]}
      else
        content =
          if is_nil(Keyword.get(params, :format)),
            do: "Hello from Ollama",
            else: ~s({"answer":"ok"})

        {:ok,
         %{
           "model" => model,
           "message" => %{
             "role" => "assistant",
             "content" => content,
             "thinking" => "brief thought",
             "tool_calls" => []
           },
           "done" => true,
           "done_reason" => "stop",
           "prompt_eval_count" => 10,
           "eval_count" => 5
         }}
      end
    end
  end

  setup do
    Process.put(:ollixir_test_pid, self())
    on_exit(fn -> Process.delete(:ollixir_test_pid) end)
    :ok
  end

  test "reports local_model_endpoint kind, capabilities, locality, and health" do
    assert OllixirAdapter.provider_kind() == :local_model_endpoint

    client =
      Inference.client!(
        adapter: OllixirAdapter,
        provider: :ollama,
        model: "qwen3:14b",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert Inference.locality(client) == :local
    caps = Inference.capabilities(client)
    assert Capability.supported?(caps, :response_format_text)
    assert Capability.supported?(caps, :response_format_json_object)
    assert Capability.supported?(caps, :response_format_json_schema)
    assert Capability.supported?(caps, :tools)
    assert Capability.supported?(caps, :streaming)
    assert Capability.supported?(caps, :health)

    assert {:ok, %{status: :ok, version: "0.40.21", locality: :local}} = Inference.health(client)
  end

  test "completes chat requests and maps options, json_schema, usage, and metadata" do
    client =
      Inference.client!(
        adapter: OllixirAdapter,
        provider: :ollama,
        model: "qwen3:14b",
        defaults: [temperature: 0.2],
        adapter_opts: [
          base_url: "http://127.0.0.1:11434",
          ollixir_module: FakeOllixir
        ]
      )

    schema = %{
      "type" => "object",
      "properties" => %{"answer" => %{"type" => "string"}},
      "required" => ["answer"]
    }

    assert {:ok, %Response{} = response} =
             Inference.complete(
               client,
               [%{role: :system, content: "Be JSON."}, %{role: :user, content: "Say ok"}],
               max_tokens: 64,
               response_format: {:json_schema, %{name: "reply", schema: schema, strict: true}},
               require_local: true
             )

    assert response.text == ~s({"answer":"ok"})
    assert response.object == %{"answer" => "ok"}
    assert response.finish_reason == "stop"
    assert response.usage == %{prompt_tokens: 10, completion_tokens: 5, total_tokens: 15}
    assert response.metadata.locality == :local
    assert response.metadata.thinking == "brief thought"

    assert_receive {:ollixir_chat, %{base_url: "http://127.0.0.1:11434"}, params}
    assert params[:model] == "qwen3:14b"
    assert params[:format] == schema
    assert params[:options][:num_predict] == 64
    assert params[:options][:temperature] == 0.2
    refute Keyword.has_key?(params, :require_local)
  end

  test "streams delta and done events" do
    client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "qwen3:14b",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:ok, stream} = Inference.stream(client, "hi")
    events = Enum.to_list(stream)

    assert [
             %StreamEvent{type: :delta, data: "Hello "},
             %StreamEvent{type: :delta, data: "Ollama"},
             %StreamEvent{
               type: :done,
               data: %{
                 finish_reason: "stop",
                 usage: %{prompt_tokens: 8, completion_tokens: 4, total_tokens: 12}
               }
             }
           ] = events
  end

  test "emits complete :tool_call events before a single :done event" do
    client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "stream-tools",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:ok, stream} = Inference.stream(client, "Check weather and time")
    events = Enum.to_list(stream)

    assert [
             %StreamEvent{
               type: :tool_call,
               data: %{
                 "id" => "call_1",
                 "type" => "function",
                 "function" => %{"name" => "get_weather", "arguments" => %{"city" => "Honolulu"}}
               }
             },
             %StreamEvent{
               type: :tool_call,
               data: %{
                 "id" => "call_2",
                 "type" => "function",
                 "function" => %{"name" => "get_time", "arguments" => %{"tz" => "HST"}}
               }
             },
             %StreamEvent{
               type: :done,
               data: %{
                 finish_reason: "stop",
                 usage: %{prompt_tokens: 12, completion_tokens: 6, total_tokens: 18}
               }
             }
           ] = events
  end

  test "rejects malformed tool calls and truncated or failing streams without emitting :done" do
    for model <- ["stream-bad-tool", "stream-non-list-tools"] do
      bad_tool_client =
        Inference.client!(
          adapter: OllixirAdapter,
          model: model,
          adapter_opts: [ollixir_module: FakeOllixir]
        )

      assert {:ok, bad_stream} = Inference.stream(bad_tool_client, "hi")
      bad_events = Enum.to_list(bad_stream)

      assert [
               %StreamEvent{
                 type: :error,
                 data: %Error{category: :invalid_response, reason: :invalid_tool_call}
               }
             ] = bad_events
    end

    truncated_client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "stream-truncated",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:ok, truncated_stream} = Inference.stream(truncated_client, "hi")
    truncated_events = Enum.to_list(truncated_stream)

    assert [
             %StreamEvent{type: :delta, data: "partial"},
             %StreamEvent{
               type: :error,
               data: %Error{category: :invalid_response, reason: :incomplete_stream}
             }
           ] = truncated_events

    raising_client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "stream-raises",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:ok, raising_stream} = Inference.stream(raising_client, "hi")
    raising_events = Enum.to_list(raising_stream)

    assert [
             %StreamEvent{
               type: :error,
               data: %Error{category: :provider_error, reason: :connection_error}
             }
           ] =
             raising_events
  end

  test "normalizes Ollixir errors and reports missing dependency" do
    auth_client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "error-401",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:error, %Error{category: :missing_credentials}} =
             Inference.complete(auth_client, "hi")

    conn_client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "error-conn",
        adapter_opts: [ollixir_module: FakeOllixir]
      )

    assert {:error, %Error{category: :provider_error, reason: :connection_error}} =
             Inference.complete(conn_client, "hi")

    missing_client =
      Inference.client!(
        adapter: OllixirAdapter,
        model: "qwen3:14b",
        adapter_opts: [ollixir_module: NonExistentOllixirModule]
      )

    assert {:error, %Error{category: :missing_dependency}} =
             Inference.complete(missing_client, "hi")
  end
end
