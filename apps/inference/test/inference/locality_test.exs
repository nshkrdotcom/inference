defmodule Inference.LocalityTest do
  use ExUnit.Case, async: true

  alias Inference.Adapters.{LlamaCpp, Mock, Ollixir, ReqLLM}
  alias Inference.{Error, Locality}

  defmodule FakeLocalOllixir do
    def init(opts), do: %{base_url: Keyword.fetch!(opts, :base_url)}
    def base_url(%{base_url: url}), do: url
    def locality(%{base_url: url}), do: Locality.locality(url)

    def chat(_client, params) do
      if Keyword.get(params, :stream) do
        {:ok,
         [
           %{"message" => %{"content" => "local-ok"}, "done" => false},
           %{"message" => %{"content" => ""}, "done" => true, "done_reason" => "stop"}
         ]}
      else
        {:ok,
         %{"model" => params[:model], "message" => %{"content" => "local-ok"}, "done" => true}}
      end
    end
  end

  defmodule FakeLocalLlamaCpp do
    def new(opts), do: %{base_url: Keyword.fetch!(opts, :base_url)}
    def base_url(%{base_url: url}), do: url
    def locality(%{base_url: url}), do: Locality.locality(url)

    def chat(_client, %{"stream" => true}) do
      {:ok,
       [
         %{"choices" => [%{"delta" => %{"content" => "llama-ok"}, "finish_reason" => nil}]},
         %{"choices" => [%{"delta" => %{}, "finish_reason" => "stop"}]}
       ]}
    end

    def chat(_client, _payload) do
      {:ok,
       %{
         "id" => "chatcmpl-1",
         "choices" => [
           %{
             "message" => %{"role" => "assistant", "content" => "llama-ok"},
             "finish_reason" => "stop"
           }
         ]
       }}
    end
  end

  describe "URL classification" do
    test "treats loopback hosts as :local" do
      for target <- [
            "http://127.0.0.1:11434",
            "http://127.0.0.2:8080",
            "http://localhost:11434/api",
            "http://LOCALHOST.:8080",
            "http://[::1]:11434",
            ":11434",
            "::1"
          ] do
        assert Inference.locality(target) == :local
        assert Inference.local?(target)
      end

      assert Inference.local?(URI.parse("http://127.0.0.1:8080/v1"))
    end

    test "treats remote hosts, wildcards, and invalid URLs as :remote (fail closed)" do
      for target <- [
            "https://ollama.com",
            "http://192.168.1.25:11434",
            "http://0.0.0.0:8080",
            "http://[::]:8080",
            "http://localhost.example.com:8080",
            "ftp://127.0.0.1:8080",
            "",
            "not-a-url"
          ] do
        assert Inference.locality(target) == :remote
        refute Inference.local?(target)
      end
    end
  end

  describe "require_local: true enforcement" do
    test "allows local Ollixir and LlamaCpp endpoints on complete and stream" do
      ollixir_client =
        Inference.client!(
          adapter: Ollixir,
          model: "qwen3:14b",
          adapter_opts: [
            base_url: "http://127.0.0.1:11434",
            ollixir_module: FakeLocalOllixir
          ]
        )

      assert Inference.locality(ollixir_client) == :local
      assert {:ok, resp} = Inference.complete(ollixir_client, "hello", require_local: true)
      assert resp.text == "local-ok"

      assert {:ok, stream} = Inference.stream(ollixir_client, "hello", require_local: true)
      assert Enum.any?(stream, &(&1.type == :delta and &1.data == "local-ok"))

      llama_client =
        Inference.client!(
          adapter: LlamaCpp,
          model: "qwen3-14b",
          adapter_opts: [
            base_url: "http://127.0.0.1:8080",
            llama_cpp_module: FakeLocalLlamaCpp
          ]
        )

      assert Inference.locality(llama_client) == :local
      assert {:ok, llama_resp} = Inference.complete(llama_client, "hello", require_local: true)
      assert llama_resp.text == "llama-ok"

      assert {:ok, llama_stream} = Inference.stream(llama_client, "hello", require_local: true)
      assert Enum.any?(llama_stream, &(&1.type == :delta and &1.data == "llama-ok"))
    end

    test "blocks remote Ollixir, remote LlamaCpp, and cloud adapters when require_local: true" do
      remote_ollixir =
        Inference.client!(
          adapter: Ollixir,
          model: "qwen3:14b",
          adapter_opts: [
            base_url: "https://ollama.example.com",
            ollixir_module: FakeLocalOllixir
          ]
        )

      assert Inference.locality(remote_ollixir) == :remote

      assert {:error, %Error{category: :invalid, reason: :remote_endpoint_disallowed}} =
               Inference.complete(remote_ollixir, "secret", require_local: true)

      assert {:error, %Error{category: :invalid, reason: :remote_endpoint_disallowed}} =
               Inference.stream(remote_ollixir, "secret", require_local: true)

      remote_llama =
        Inference.client!(
          adapter: LlamaCpp,
          defaults: [require_local: true],
          adapter_opts: [
            base_url: "http://10.0.0.50:8080",
            llama_cpp_module: FakeLocalLlamaCpp
          ]
        )

      assert Inference.locality(remote_llama) == :remote

      assert {:error, %Error{category: :invalid, reason: :remote_endpoint_disallowed}} =
               Inference.complete(remote_llama, "secret")

      cloud_client =
        Inference.client!(
          adapter: ReqLLM,
          provider: :openai,
          model: "gpt-5.4-mini"
        )

      assert Inference.locality(cloud_client) == :remote

      assert {:error, %Error{category: :invalid, reason: :remote_endpoint_disallowed}} =
               Inference.complete(cloud_client, "secret", options: [require_local: true])

      mock_client = Inference.client!(adapter: Mock)
      assert Inference.locality(mock_client) == :remote

      assert {:error, %Error{category: :invalid, reason: :remote_endpoint_disallowed}} =
               Inference.start(mock_client, "secret", require_local: true)
    end
  end
end
