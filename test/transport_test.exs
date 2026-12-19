defmodule Lettermint.TransportTest do
  use ExUnit.Case, async: true
  import Lettermint.TestHelpers
  require Lettermint.Error

  alias Lettermint.Types

  describe "responses" do
    test "204 returns :ok" do
      client = team_client(raw(204, ""))
      assert :ok = Lettermint.Projects.ReportForwarding.delete(client, "p")
      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/projects/p/report-forwarding"
    end

    test "text endpoints return the body as is; ping is trimmed" do
      client = team_client(raw(200, "<p>Hi</p>\n", [{"content-type", "text/html"}]))
      assert {:ok, "<p>Hi</p>\n"} = Lettermint.Messages.html(client, "m")
      assert {:ok, "<p>Hi</p>\n"} = Lettermint.Messages.source(client, "m")
      assert {:ok, "<p>Hi</p>\n"} = Lettermint.Messages.text(client, "m")
      assert {:ok, "pong"} = Lettermint.ping(team_client(raw(200, " pong \n")))
    end

    test "an empty or invalid JSON body where JSON is expected is an UnexpectedResponseError" do
      assert {:error, %Lettermint.UnexpectedResponseError{status: 202, body_excerpt: ""} = error} =
               Lettermint.Emails.send(
                 sending_client(raw(202, "", [{"content-type", "application/json"}])),
                 %{}
               )

      assert error.message =~ "empty body where JSON was expected"

      assert {:error, %Lettermint.UnexpectedResponseError{status: 200}} =
               Lettermint.Team.retrieve(team_client(raw(200, "   ")))

      assert {:error, %Lettermint.UnexpectedResponseError{status: 200, body_excerpt: "{oops"}} =
               Lettermint.Team.retrieve(team_client(raw(200, "{oops")))

      long = String.duplicate("x", 500)

      assert {:error, %{body_excerpt: excerpt}} =
               Lettermint.Team.retrieve(team_client(raw(200, long)))

      assert excerpt == String.duplicate("x", 200) <> "…"
    end

    test "an HTML error page is an UnexpectedResponseError with the status" do
      page = "<html><body><h1>502 Bad Gateway</h1></body></html>"

      assert {:error, %Lettermint.UnexpectedResponseError{status: 502} = error} =
               Lettermint.Emails.send(
                 sending_client(raw(502, page, [{"content-type", "text/html; charset=UTF-8"}])),
                 %{}
               )

      assert error.message ==
               "The Lettermint API answered with HTTP 502 and a body that is not JSON (text/html)."

      assert error.body_excerpt == page
    end

    test "maps error statuses to typed errors" do
      body = %{error: %{code: "domain_not_found", message: "Not here", details: %{id: "d"}}}

      for {status, module} <- [
            {400, Lettermint.APIError},
            {401, Lettermint.AuthenticationError},
            {403, Lettermint.PermissionError},
            {404, Lettermint.NotFoundError},
            {409, Lettermint.ConflictError},
            {418, Lettermint.APIError},
            {500, Lettermint.ServerError},
            {503, Lettermint.ServerError}
          ] do
        assert {:error, %^module{} = error} =
                 Lettermint.Domains.retrieve(team_client(json(status, body)), "d")

        assert error.status == status
        assert error.code == "domain_not_found"
        assert error.message == "Not here"
        assert Exception.message(error) == "Not here"
        assert error.details == %{"id" => "d"}

        assert error.body == %{
                 "error" => %{
                   "code" => "domain_not_found",
                   "details" => %{"id" => "d"},
                   "message" => "Not here"
                 }
               }

        assert Lettermint.Error.is_api_error(error)
      end
    end

    test "reads Laravel validation errors, string error codes and empty bodies" do
      laravel = %{
        message: "The to field is required.",
        errors: %{to: ["The to field is required."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                code: nil,
                message: "The to field is required.",
                errors: %{"to" => ["The to field is required."]}
              }} =
               Lettermint.Emails.send(sending_client(json(422, laravel)), %{})

      assert {:error, %Lettermint.APIError{status: 400, code: "invalid_request", message: "Bad"}} =
               Lettermint.Team.retrieve(
                 team_client(json(400, %{error: "invalid_request", message: "Bad"}))
               )

      assert {:error, %Lettermint.ServerError{status: 500, message: "HTTP 500", body: nil}} =
               Lettermint.Team.retrieve(team_client(raw(500, "")))
    end

    test "429 carries Retry-After in seconds or from an HTTP date" do
      assert {:error, %Lettermint.RateLimitError{retry_after: 7}} =
               Lettermint.Team.retrieve(
                 team_client(json(429, %{message: "Too Many Requests"}, [{"retry-after", "7"}]))
               )

      date = DateTime.utc_now() |> DateTime.add(30, :second)
      http_date = Calendar.strftime(date, "%a, %d %b %Y %H:%M:%S GMT")

      assert {:error, %{retry_after: seconds}} =
               Lettermint.Team.retrieve(team_client(json(429, %{}, [{"Retry-After", http_date}])))

      assert seconds in 29..31

      assert {:error, %{retry_after: nil}} = Lettermint.Team.retrieve(team_client(json(429, %{})))

      assert {:error, %{retry_after: nil}} =
               Lettermint.Team.retrieve(team_client(json(429, %{}, [{"retry-after", "soon"}])))

      assert Lettermint.Transport.retry_after("Sun, 06 Nov 1994 08:49:37 GMT") == 0
    end

    test "a 5xx carries Retry-After when the API sent it" do
      unavailable = json(503, %{message: "Service Unavailable"}, [{"retry-after", "2"}])

      assert {:error, %Lettermint.ServerError{status: 503, retry_after: 2}} =
               Lettermint.Team.retrieve(team_client(unavailable))

      assert {:error, %Lettermint.ServerError{status: 500, retry_after: nil}} =
               Lettermint.Team.retrieve(team_client(json(500, %{message: "Server Error"})))
    end

    test "a 3xx is a RedirectError and is never followed" do
      client = sending_client(raw(307, "", [{"location", "https://evil.example/v1/send"}]))

      assert {:error, %Lettermint.RedirectError{status: 307} = error} =
               Lettermint.Emails.send(client, %{})

      assert Exception.message(error) =~ "Redirects are not followed"
      assert_receive {:request, _}
      refute_receive {:request, _}, 50
    end

    test "tokens are redacted from error bodies" do
      echo = json(401, %{message: "Token #{team_token()} is revoked", token: team_token()})
      assert {:error, error} = Lettermint.Team.retrieve(team_client(echo))
      assert error.message == "Token [redacted] is revoked"
      assert error.body["token"] == "[redacted]"

      assert {:error, error} =
               Lettermint.Team.retrieve(team_client(raw(502, "bad #{team_token()}")))

      refute error.body_excerpt =~ team_token()
    end

    test "unknown enum values and fields decode; nil and :unset stay apart" do
      client =
        sending_client(
          json(202, %{
            message_id: "m",
            status: "some_future_status",
            scheduled_at: nil,
            new_field: [1]
          })
        )

      assert {:ok, response} = Lettermint.Emails.send(client, %{})
      assert response.status == "some_future_status"
      assert response.scheduled_at == nil
      assert response.sandbox == :unset
      assert response.extra == %{"new_field" => [1]}

      assert Types.to_map(response) == %{
               "message_id" => "m",
               "status" => "some_future_status",
               "scheduled_at" => nil,
               "new_field" => [1]
             }
    end
  end

  describe "transport failures" do
    defmodule FailingAdapter do
      @behaviour Lettermint.Adapter
      @impl true
      def request(_request, mode: :refused),
        do: {:error, %Req.TransportError{reason: :econnrefused}}

      def request(_request, mode: :timeout_reason),
        do: {:error, %Req.TransportError{reason: :timeout}}

      def request(_request, mode: :raise), do: raise("adapter bug")
      def request(_request, mode: :exit), do: exit(:pool_down)
      def request(_request, mode: :garbage), do: :nope

      def request(request, mode: :slow) do
        Process.sleep(request.timeout + 500)
        {:ok, %{status: 200, headers: [], body: "{}"}}
      end
    end

    defp failing(mode, options \\ []),
      do:
        Lettermint.new(
          [team_token: team_token(), adapter: {FailingAdapter, mode: mode}] ++ options
        )

    test "connection errors keep their reason" do
      assert {:error,
              %Lettermint.ConnectionError{reason: %Req.TransportError{reason: :econnrefused}} =
                error} =
               Lettermint.Team.retrieve(failing(:refused))

      assert Exception.message(error) == "Could not reach the Lettermint API: connection refused"

      assert {:error, %Lettermint.ConnectionError{reason: %RuntimeError{message: "adapter bug"}}} =
               Lettermint.Team.retrieve(failing(:raise))

      assert {:error, %Lettermint.ConnectionError{reason: {:exit, :pool_down}}} =
               Lettermint.Team.retrieve(failing(:exit))

      assert {:error, %Lettermint.ConnectionError{reason: {:invalid_adapter_response, :nope}}} =
               Lettermint.Team.retrieve(failing(:garbage))
    end

    test "the timeout covers the whole call and can be set per call" do
      started = System.monotonic_time(:millisecond)

      assert {:error, %Lettermint.TimeoutError{timeout: 100} = error} =
               Lettermint.Team.retrieve(failing(:slow, timeout: 100))

      assert System.monotonic_time(:millisecond) - started < 400

      assert Exception.message(error) ==
               "The request to the Lettermint API timed out after 100 ms."

      assert {:error, %Lettermint.TimeoutError{timeout: 50}} =
               Lettermint.Team.retrieve(failing(:slow), %{}, timeout: 50)

      assert {:error, %Lettermint.TimeoutError{}} =
               Lettermint.Team.retrieve(failing(:timeout_reason))

      assert_raise Lettermint.ConfigError, fn ->
        Lettermint.Team.retrieve(failing(:slow), %{}, timeout: 0)
      end
    end
  end

  describe "requests" do
    test "path parameters are encoded; empty, . and .. are rejected before any request" do
      client = team_client()
      Lettermint.Domains.verify_dns_record(client, "a/b c", "ü?#")
      assert_receive {:request, request}

      assert request.url ==
               "https://api.lettermint.co/v1/domains/a%2Fb%20c/dns-records/%C3%BC%3F%23/verify"

      for id <- ["", ".", "..", nil, 42] do
        assert_raise Lettermint.ConfigError,
                     ~r/domains.retrieve: domainId must be a non-empty string/,
                     fn ->
                       Lettermint.Domains.retrieve(client, id)
                     end
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.deliveries.retrieve: deliveryId/, fn ->
        Lettermint.Webhooks.Deliveries.retrieve(client, "w", "..")
      end

      refute_received {:request, _}
    end

    test "queries are serialized like the Node SDK" do
      client = team_client(json(200, %{data: [], next_cursor: nil}))

      Lettermint.Domains.list(client, %{
        page: %{size: 30},
        filter: %{status: "verified"},
        sort: ["-created_at", "domain"]
      })

      assert_receive {:request, request}

      assert query(request) ==
               "filter%5Bstatus%5D=verified&page%5Bsize%5D=30&sort=-created_at%2Cdomain"

      Lettermint.Messages.list(client, %{
        filter: %{tags: [%{name: "a", value: "b"}, %{name: "c d", value: "é"}], overdue: true}
      })

      assert_receive {:request, request}

      assert URI.decode_query(query(request)) == %{
               "filter[overdue]" => "1",
               "filter[tags][0][name]" => "a",
               "filter[tags][0][value]" => "b",
               "filter[tags][1][name]" => "c d",
               "filter[tags][1][value]" => "é"
             }

      assert query(request) =~ "c+d"
      assert query(request) =~ "%C3%A9"

      Lettermint.Stats.retrieve(client, %{
        "from" => ~D[2026-10-01],
        "to" => "2026-10-31",
        "project_id" => nil,
        "include_machine" => false
      })

      assert_receive {:request, request}
      assert query(request) == "from=2026-10-01&include_machine=0&to=2026-10-31"

      Lettermint.Webhooks.list(client, %{cursor: "abc", page: [size: 5], sort: []})
      assert_receive {:request, request}
      assert query(request) == "cursor=abc&page%5Bsize%5D=5"

      Lettermint.Domains.list(client)
      assert_receive {:request, request}
      assert request.url == "https://api.lettermint.co/v1/domains"
    end

    test "Lettermint.Query matches URLSearchParams" do
      assert Lettermint.Query.encode(%{"a*b-c._~" => "x y!'()"}) == "a*b-c._%7E=x+y%21%27%28%29"

      assert Lettermint.Query.encode(b: 1, a: 2.5, c: :atom, d: [nil, 1, true]) ==
               "b=1&a=2.5&c=atom&d=1%2C1"

      assert Lettermint.Query.encode(%{t: ~U[2026-10-04 09:00:00Z]}) ==
               "t=2026-10-04T09%3A00%3A00Z"

      assert Lettermint.Query.encode(%{list: [[a: 1], [a: 2]]}) ==
               "list%5B0%5D%5Ba%5D=1&list%5B1%5D%5Ba%5D=2"

      assert Lettermint.Query.encode(nil) == ""
      assert_raise Lettermint.ConfigError, fn -> Lettermint.Query.encode(%{a: {1, 2}}) end
    end

    test "the query must be a map, so options are not mistaken for it" do
      assert_raise Lettermint.ConfigError, ~r/domains.list: the query must be a map/, fn ->
        Lettermint.Domains.list(team_client(), timeout: 1000)
      end

      assert_raise Lettermint.ConfigError, ~r/unknown option :idempotency_key/, fn ->
        Lettermint.Domains.list(team_client(), %{}, idempotency_key: "k")
      end
    end

    test "request bodies take structs or maps" do
      client = team_client(json(201, %{id: "d", domain: "acme.com"}))

      assert {:ok, %Types.DomainData{id: "d", domain: "acme.com"}} =
               Lettermint.Domains.create(client, %Types.StoreDomainData{domain: "acme.com"})

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"domain" => "acme.com"}
      assert header(request, "content-type") == "application/json"

      assert {:ok, _} = Lettermint.Domains.update_projects(client, "d", %{project_ids: ["p"]})
      assert_receive {:request, request}
      assert request.method == :put
      assert Jason.decode!(request.body) == %{"project_ids" => ["p"]}
    end

    test "messages.process takes an idempotency key" do
      client = team_client(json(200, %{}))
      Lettermint.Messages.process(client, "m", idempotency_key: "p-1")
      assert_receive {:request, request}
      assert header(request, "idempotency-key") == "p-1"
      assert request.body == nil
    end

    test "messages.resend posts the optional recipients and an idempotency key" do
      client = team_client(json(202, %{message_id: "m2", status: "pending", future: 1}))

      assert {:ok,
              %Types.PendingSendMailResponse{
                message_id: "m2",
                status: "pending",
                extra: %{"future" => 1}
              }} = Lettermint.Messages.resend(client, "m 1")

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/messages/m%201/resend"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "content-type") == "application/json"
      assert header(request, "idempotency-key") == nil
      assert Jason.decode!(request.body) == %{}

      assert {:ok, %Types.PendingSendMailResponse{}} =
               Lettermint.Messages.resend(
                 client,
                 "m",
                 %Types.ResendMessageRequest{recipients: ["jane@example.com"]},
                 idempotency_key: "r-1",
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.timeout == 5_000
      assert header(request, "idempotency-key") == "r-1"
      assert Jason.decode!(request.body) == %{"recipients" => ["jane@example.com"]}

      assert {:ok, _} =
               Lettermint.Messages.resend(client, "m", %{recipients: ["a@x.co", "b@x.co"]})

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"recipients" => ["a@x.co", "b@x.co"]}

      assert {:ok, _} = Lettermint.Messages.resend(client, "m", %Types.ResendMessageRequest{})
      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{}
    end

    test "messages.resend validates its arguments before sending" do
      assert_raise Lettermint.ConfigError, ~r/messages.resend: the body must be a map/, fn ->
        Lettermint.Messages.resend(team_client(), "m", idempotency_key: "k")
      end

      assert_raise Lettermint.ConfigError, ~r/messages.resend: messageId must be/, fn ->
        Lettermint.Messages.resend(team_client(), "")
      end

      assert {:error, %Lettermint.ClientValidationError{field: "idempotency_key"}} =
               Lettermint.Messages.resend(team_client(), "m", %{}, idempotency_key: "a\nb")

      refute_received {:request, _}
    end

    test "messages.resend maps 410 to an APIError" do
      body = %{error: %{code: "MESSAGE_CONTENT_UNAVAILABLE", message: "Gone", details: %{}}}

      assert {:error,
              %Lettermint.APIError{status: 410, code: "MESSAGE_CONTENT_UNAVAILABLE"} = error} =
               Lettermint.Messages.resend(team_client(json(410, body)), "m")

      assert error.message == "Gone"
      assert Lettermint.Error.is_api_error(error)
    end

    test "webhooks.deliveries.retry posts without a body and decodes the 202" do
      client = team_client(json(202, %{message: "Retry queued", delivery_id: "d 1", future: 1}))

      assert {:ok,
              %Types.RetryWebhookDeliveryResponse{
                message: "Retry queued",
                delivery_id: "d 1",
                extra: %{"future" => 1}
              }} = Lettermint.Webhooks.Deliveries.retry(client, "w 1", "d 1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/webhooks/w%201/deliveries/d%201/retry"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "webhooks.deliveries.retry validates its path parameters and needs the team token" do
      assert_raise Lettermint.ConfigError, ~r/webhooks.deliveries.retry: webhookId/, fn ->
        Lettermint.Webhooks.Deliveries.retry(team_client(), "", "d")
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.deliveries.retry: deliveryId/, fn ->
        Lettermint.Webhooks.Deliveries.retry(team_client(), "w", "..")
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.deliveries.retry needs :team_token/, fn ->
        Lettermint.Webhooks.Deliveries.retry(sending_client(), "w", "d")
      end

      refute_received {:request, _}
    end

    test "webhooks.deliveries.retry maps 409 to a ConflictError with the code" do
      body = %{
        error: %{
          code: "WEBHOOK_DELIVERY_NOT_RETRYABLE",
          message: "This delivery cannot be retried.",
          details: %{}
        }
      }

      assert {:error,
              %Lettermint.ConflictError{status: 409, code: "WEBHOOK_DELIVERY_NOT_RETRYABLE"} =
                error} =
               Lettermint.Webhooks.Deliveries.retry(team_client(json(409, body)), "w", "d")

      assert error.message == "This delivery cannot be retried."
      assert Lettermint.Error.is_api_error(error)
    end

    test "webhook deliveries decode next_retry_at as a value, nil or :unset" do
      delivery = %{id: "d", status: "failed", next_retry_at: "2026-10-18T12:00:00Z"}

      assert {:ok, %Types.WebhookDeliveryData{next_retry_at: "2026-10-18T12:00:00Z"}} =
               Lettermint.Webhooks.Deliveries.retrieve(team_client(json(200, delivery)), "w", "d")

      assert {:ok, %Types.WebhookDeliveryData{next_retry_at: nil}} =
               Lettermint.Webhooks.Deliveries.retrieve(
                 team_client(json(200, %{delivery | next_retry_at: nil})),
                 "w",
                 "d"
               )

      assert {:ok, %Types.WebhookDeliveryData{next_retry_at: :unset}} =
               Lettermint.Webhooks.Deliveries.retrieve(
                 team_client(json(200, Map.delete(delivery, :next_retry_at))),
                 "w",
                 "d"
               )

      page = %{data: [%{id: "d", next_retry_at: nil}], next_cursor: nil}

      assert {:ok, %{data: [%Types.WebhookDeliveryListData{next_retry_at: nil}]}} =
               Lettermint.Webhooks.Deliveries.list(team_client(json(200, page)), "w")
    end
  end

  describe "project API tokens" do
    defp project_api_token(overrides \\ %{}) do
      Map.merge(
        %{
          id: "t 1",
          project_id: "p 1",
          name: "Production",
          short_token: false,
          created_via: "api",
          allowed_ips: [],
          last_used_at: nil,
          created_at: "2026-10-29T09:00:00Z"
        },
        overrides
      )
    end

    test "projects.api_tokens.create posts the token and decodes its value and the SMTP settings" do
      created = %{
        data: project_api_token(%{token: "lm_secret_value"}),
        smtp: %{host: "smtp.lettermint.co", ports: [465, 587], username: "lettermint"},
        message: "Token created."
      }

      client = team_client(json(201, created))

      assert {:ok,
              %Types.ProjectApiTokenCreatedResponse{
                data: %Types.ProjectApiTokenSecret{
                  id: "t 1",
                  project_id: "p 1",
                  name: "Production",
                  short_token: false,
                  created_via: "api",
                  allowed_ips: [],
                  last_used_at: nil,
                  token: "lm_secret_value"
                },
                smtp: %Types.SmtpCredentials{
                  host: "smtp.lettermint.co",
                  ports: [465, 587],
                  username: "lettermint"
                },
                message: "Token created."
              }} =
               Lettermint.Projects.ApiTokens.create(
                 client,
                 "p 1",
                 %Types.StoreProjectApiTokenData{name: "Production"},
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/projects/p%201/api-tokens"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000
      assert Jason.decode!(request.body) == %{"name" => "Production"}

      assert {:ok, %Types.ProjectApiTokenCreatedResponse{}} =
               Lettermint.Projects.ApiTokens.create(client, "p 1", %{
                 name: "Printer",
                 short_token: true
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "Printer", "short_token" => true}
    end

    test "projects.api_tokens.create decodes a null smtp when SMTP is disabled" do
      created = %{
        data: project_api_token(%{token: "lm_secret_value"}),
        smtp: nil,
        message: "Token created."
      }

      assert {:ok,
              %Types.ProjectApiTokenCreatedResponse{
                smtp: nil,
                data: %Types.ProjectApiTokenSecret{token: "lm_secret_value"}
              }} =
               Lettermint.Projects.ApiTokens.create(
                 team_client(json(201, created)),
                 "p",
                 %{name: "P"}
               )
    end

    test "projects.api_tokens list, iterate and delete" do
      client = team_client(json(200, %{data: [project_api_token()], next_cursor: nil}))

      assert {:ok,
              %Types.CursorPage{
                data: [%Types.ProjectApiToken{id: "t 1", name: "Production"} = token],
                next_cursor: nil
              }} =
               Lettermint.Projects.ApiTokens.list(client, "p 1", %{
                 page: %{size: 10, cursor: "c1"},
                 sort: ["-created_at"]
               })

      refute Map.has_key?(token, :token)
      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/projects/p%201/api-tokens"

      assert URI.decode_query(query(request)) == %{
               "page[size]" => "10",
               "page[cursor]" => "c1",
               "sort" => "-created_at"
             }

      assert header(request, "authorization") == "Bearer " <> team_token()

      assert [%Types.ProjectApiToken{id: "t 1"}] =
               Enum.to_list(Lettermint.Projects.ApiTokens.iterate(client, "p 1"))

      assert_receive {:request, request}
      assert path(request) == "/v1/projects/p%201/api-tokens"

      assert {:ok, %Types.MessageResponse{message: "Token deleted."}} =
               Lettermint.Projects.ApiTokens.delete(
                 team_client(json(200, %{message: "Token deleted."})),
                 "p 1",
                 "t 1"
               )

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/projects/p%201/api-tokens/t%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert request.body == nil
    end

    test "projects.api_tokens validates its path parameters and needs the team token" do
      for id <- ["", ".", ".."] do
        assert_raise Lettermint.ConfigError, ~r/projects.api_tokens.list: projectId/, fn ->
          Lettermint.Projects.ApiTokens.list(team_client(), id)
        end

        assert_raise Lettermint.ConfigError, ~r/projects.api_tokens.create: projectId/, fn ->
          Lettermint.Projects.ApiTokens.create(team_client(), id, %{name: "T"})
        end

        assert_raise Lettermint.ConfigError, ~r/projects.api_tokens.delete: projectId/, fn ->
          Lettermint.Projects.ApiTokens.delete(team_client(), id, "t")
        end

        assert_raise Lettermint.ConfigError, ~r/projects.api_tokens.delete: tokenId/, fn ->
          Lettermint.Projects.ApiTokens.delete(team_client(), "p", id)
        end
      end

      assert_raise Lettermint.ConfigError, ~r/projects.api_tokens.create needs :team_token/, fn ->
        Lettermint.Projects.ApiTokens.create(sending_client(), "p", %{name: "T"})
      end

      assert_raise Lettermint.ConfigError,
                   ~r/projects.api_tokens.iterate needs :team_token/,
                   fn ->
                     Lettermint.Projects.ApiTokens.iterate(sending_client(), "p")
                   end

      refute_received {:request, _}
    end

    test "projects.api_tokens maps 422 to a ValidationError and 404 to a NotFoundError" do
      invalid = %{
        message: "The name field is required.",
        errors: %{name: ["The name field is required."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                errors: %{"name" => ["The name field is required."]}
              }} =
               Lettermint.Projects.ApiTokens.create(team_client(json(422, invalid)), "p", %{})

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Projects.ApiTokens.delete(
                 team_client(json(404, %{message: "Not found."})),
                 "p",
                 "t"
               )
    end
  end

  describe "team API tokens" do
    defp team_api_token(overrides \\ %{}) do
      Map.merge(
        %{
          id: "t 1",
          name: "Terraform",
          abilities: ["read:projects", "write:projects"],
          allowed_ips: ["203.0.113.0/24"],
          created_via: "api",
          expires_at: "2027-01-01T00:00:00Z",
          last_used_at: nil,
          created_at: "2026-10-29T09:00:00Z"
        },
        overrides
      )
    end

    test "team.api_tokens.create posts the token and decodes its value" do
      created = %{
        data: team_api_token(%{token: "lm_team_secret_value"}),
        message: "Token created."
      }

      client = team_client(json(201, created))

      assert {:ok,
              %Types.TeamApiTokenCreatedResponse{
                data: %Types.TeamApiTokenSecret{
                  id: "t 1",
                  name: "Terraform",
                  abilities: ["read:projects", "write:projects"],
                  allowed_ips: ["203.0.113.0/24"],
                  created_via: "api",
                  expires_at: "2027-01-01T00:00:00Z",
                  token: "lm_team_secret_value"
                },
                message: "Token created."
              }} =
               Lettermint.Team.ApiTokens.create(
                 client,
                 %Types.StoreTeamApiTokenData{
                   name: "Terraform",
                   abilities: ["read:projects", "write:projects"],
                   expires_at: "2027-01-01T00:00:00Z"
                 },
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/team/api-tokens"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "name" => "Terraform",
               "abilities" => ["read:projects", "write:projects"],
               "expires_at" => "2027-01-01T00:00:00Z"
             }

      assert {:ok, _} =
               Lettermint.Team.ApiTokens.create(client, %Types.StoreTeamApiTokenData{
                 name: "CI",
                 abilities: ["read:projects"]
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "CI", "abilities" => ["read:projects"]}

      assert {:ok, _} =
               Lettermint.Team.ApiTokens.create(client, %{
                 name: "CI",
                 abilities: [],
                 expires_at: nil
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "name" => "CI",
               "abilities" => [],
               "expires_at" => nil
             }
    end

    test "team.api_tokens list, iterate and delete" do
      client = team_client(json(200, %{data: [team_api_token()], next_cursor: nil}))

      assert {:ok,
              %Types.CursorPage{
                data: [
                  %Types.TeamApiToken{id: "t 1", abilities: ["read:projects", "write:projects"]}
                ],
                next_cursor: nil
              }} =
               Lettermint.Team.ApiTokens.list(client, %{
                 page: %{size: 10, cursor: "c1"},
                 sort: ["name"]
               })

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/team/api-tokens"

      assert URI.decode_query(query(request)) == %{
               "page[size]" => "10",
               "page[cursor]" => "c1",
               "sort" => "name"
             }

      assert header(request, "authorization") == "Bearer " <> team_token()

      assert [%Types.TeamApiToken{id: "t 1"}] =
               Enum.to_list(Lettermint.Team.ApiTokens.iterate(client))

      assert_receive {:request, request}
      assert path(request) == "/v1/team/api-tokens"

      assert {:ok, %Types.MessageResponse{message: "Token deleted."}} =
               Lettermint.Team.ApiTokens.delete(
                 team_client(json(200, %{message: "Token deleted."})),
                 "t 1"
               )

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/team/api-tokens/t%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert request.body == nil
    end

    test "team.api_tokens.update puts the changed fields and decodes the token" do
      updated = team_api_token(%{name: "Deploys", abilities: ["read:projects"]})
      client = team_client(json(200, updated))

      assert {:ok,
              %Types.TeamApiToken{
                id: "t 1",
                name: "Deploys",
                abilities: ["read:projects"],
                allowed_ips: ["203.0.113.0/24"],
                expires_at: "2027-01-01T00:00:00Z",
                last_used_at: nil
              } = token} =
               Lettermint.Team.ApiTokens.update(
                 client,
                 "t 1",
                 %Types.UpdateTeamApiTokenData{name: "Deploys", abilities: ["read:projects"]},
                 timeout: 5_000
               )

      refute Map.has_key?(token, :token)
      assert_receive {:request, request}
      assert request.method == :put
      assert path(request) == "/v1/team/api-tokens/t%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "name" => "Deploys",
               "abilities" => ["read:projects"]
             }

      # Fields left out of the struct are not sent, so they keep their value.
      assert {:ok, %Types.TeamApiToken{}} =
               Lettermint.Team.ApiTokens.update(client, "t 1", %Types.UpdateTeamApiTokenData{
                 name: "Deploys"
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "Deploys"}

      assert {:ok, _} = Lettermint.Team.ApiTokens.update(client, "t 1", %{abilities: []})
      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"abilities" => []}

      assert {:ok, _} = Lettermint.Team.ApiTokens.update(client, "t 1", %{})
      assert_receive {:request, request}
      assert request.body == "{}"
    end

    test "team.api_tokens.update maps 403 to a PermissionError and 422 to a ValidationError" do
      denied = %{
        message: "The token exceeds the requesting token.",
        error: "TOKEN_EXCEEDS_REQUESTER"
      }

      assert {:error,
              %Lettermint.PermissionError{
                status: 403,
                code: "TOKEN_EXCEEDS_REQUESTER",
                message: "The token exceeds the requesting token."
              }} =
               Lettermint.Team.ApiTokens.update(team_client(json(403, denied)), "t", %{
                 abilities: ["*"]
               })

      invalid = %{
        message: "The name field must be a string.",
        errors: %{name: ["The name field must be a string."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                errors: %{"name" => ["The name field must be a string."]}
              }} =
               Lettermint.Team.ApiTokens.update(team_client(json(422, invalid)), "t", %{name: 1})

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Team.ApiTokens.update(
                 team_client(json(404, %{message: "Not found."})),
                 "t",
                 %{name: "T"}
               )
    end

    test "team.api_tokens validates its path parameter and needs the team token" do
      for id <- ["", ".", ".."] do
        assert_raise Lettermint.ConfigError, ~r/team.api_tokens.delete: tokenId/, fn ->
          Lettermint.Team.ApiTokens.delete(team_client(), id)
        end

        assert_raise Lettermint.ConfigError, ~r/team.api_tokens.update: tokenId/, fn ->
          Lettermint.Team.ApiTokens.update(team_client(), id, %{name: "T"})
        end
      end

      assert_raise Lettermint.ConfigError, ~r/team.api_tokens.update needs :team_token/, fn ->
        Lettermint.Team.ApiTokens.update(sending_client(), "t", %{name: "T"})
      end

      assert_raise Lettermint.ConfigError, ~r/team.api_tokens.create needs :team_token/, fn ->
        Lettermint.Team.ApiTokens.create(sending_client(), %{name: "T", abilities: []})
      end

      assert_raise Lettermint.ConfigError, ~r/team.api_tokens.list needs :team_token/, fn ->
        Lettermint.Team.ApiTokens.list(sending_client())
      end

      refute_received {:request, _}
    end

    test "team.api_tokens maps 422 to a ValidationError and 403 to a PermissionError" do
      invalid = %{
        message: "The token cannot grant abilities it does not have.",
        errors: %{abilities: ["The token cannot grant abilities it does not have."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                errors: %{"abilities" => ["The token cannot grant abilities it does not have."]}
              }} =
               Lettermint.Team.ApiTokens.create(team_client(json(422, invalid)), %{
                 name: "Admin",
                 abilities: ["*"]
               })

      assert {:error, %Lettermint.PermissionError{status: 403}} =
               Lettermint.Team.ApiTokens.delete(
                 team_client(json(403, %{message: "This action is unauthorized."})),
                 "t"
               )
    end
  end

  describe "domain DKIM upgrade and rotation" do
    defp dkim_domain(transition) do
      %{
        id: "d 1",
        domain: "acme.com",
        dkim_mode: "legacy_txt",
        rotation_ready: false,
        status_changed_at: nil,
        dkim_transition: transition,
        dns_records: [
          %{
            id: "r1",
            type: "CNAME",
            hostname: "lm1._domainkey",
            fqdn: "lm1._domainkey.acme.com",
            content: "lm1.dkim.lettermint.co",
            status: "pending",
            purpose: "dkim",
            verification_scope: "migration",
            required_for_verification: false,
            verified_at: nil,
            last_checked_at: nil
          }
        ],
        created_at: "2026-11-01T09:00:00Z"
      }
    end

    defp dkim_calls do
      [
        {&Lettermint.Domains.start_dkim_upgrade/3, :post, "/v1/domains/d%201/dkim/upgrade",
         "domains.start_dkim_upgrade"},
        {&Lettermint.Domains.cancel_dkim_upgrade/3, :delete, "/v1/domains/d%201/dkim/upgrade",
         "domains.cancel_dkim_upgrade"},
        {&Lettermint.Domains.activate_dkim_upgrade/3, :post,
         "/v1/domains/d%201/dkim/upgrade/activate", "domains.activate_dkim_upgrade"},
        {&Lettermint.Domains.rotate_dkim_key/3, :post, "/v1/domains/d%201/dkim/rotate",
         "domains.rotate_dkim_key"}
      ]
    end

    test "each function sends no body with the team token and decodes the domain" do
      transition = %{
        type: "legacy_upgrade",
        state: "awaiting_dns",
        completes_after: nil
      }

      for {function, method, path, label} <- dkim_calls(), status <- [200, 202] do
        client =
          team_client(json(status, %{data: dkim_domain(transition), message: "Upgrade started."}))

        assert {:ok,
                %Types.DomainMutationResponse{
                  message: "Upgrade started.",
                  data: %Types.DomainData{
                    id: "d 1",
                    dkim_mode: "legacy_txt",
                    dkim_transition: %Types.DomainDkimTransition{
                      type: "legacy_upgrade",
                      state: "awaiting_dns",
                      completes_after: nil
                    },
                    dns_records: [
                      %Types.DomainDnsRecordData{type: "CNAME", verification_scope: "migration"}
                    ]
                  }
                }} = function.(client, "d 1", timeout: 5_000),
               label

        assert_receive {:request, request}
        assert request.method == method, label
        assert path(request) == path, label
        assert header(request, "authorization") == "Bearer " <> team_token(), label
        assert header(request, "x-lettermint-token") == nil, label
        assert header(request, "idempotency-key") == nil, label
        assert header(request, "content-type") == nil, label
        assert request.body == nil, label
        assert request.timeout == 5_000, label
      end
    end

    test "a domain without a transition decodes dkim_transition as nil or :unset" do
      client =
        team_client(json(200, %{data: dkim_domain(nil), message: "Upgrade cancelled."}))

      assert {:ok, %Types.DomainMutationResponse{data: %Types.DomainData{dkim_transition: nil}}} =
               Lettermint.Domains.cancel_dkim_upgrade(client, "d 1")

      grace = %{
        type: "rotation",
        state: "grace_period",
        completes_after: "2026-11-30T09:00:00Z",
        future: true
      }

      client = team_client(json(202, %{data: dkim_domain(grace), message: "Rotation started."}))

      assert {:ok,
              %Types.DomainMutationResponse{
                data: %Types.DomainData{
                  dkim_transition: %Types.DomainDkimTransition{
                    type: "rotation",
                    state: "grace_period",
                    completes_after: "2026-11-30T09:00:00Z",
                    extra: %{"future" => true}
                  }
                }
              }} = Lettermint.Domains.rotate_dkim_key(client, "d 1")

      client = team_client(json(200, %{id: "d", domain: "acme.com"}))

      assert {:ok, %Types.DomainData{dkim_transition: :unset}} =
               Lettermint.Domains.retrieve(client, "d")
    end

    test "each function validates the domain ID, needs the team token and rejects unknown options" do
      for {function, _method, _path, label} <- dkim_calls() do
        for id <- ["", ".", ".."] do
          assert_raise Lettermint.ConfigError, ~r/#{label}: domainId/, fn ->
            function.(team_client(), id, [])
          end
        end

        assert_raise Lettermint.ConfigError, ~r/#{label} needs :team_token/, fn ->
          function.(sending_client(), "d", [])
        end

        assert_raise Lettermint.ConfigError, ~r/#{label}: unknown option :idempotency_key/, fn ->
          function.(team_client(), "d", idempotency_key: "k")
        end
      end

      refute_received {:request, _}
    end

    test "a domain in the wrong state maps to a ValidationError" do
      unavailable = %{
        message: "The upgrade is not ready to activate.",
        error: "DKIM_UPGRADE_NOT_READY"
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                code: "DKIM_UPGRADE_NOT_READY",
                message: "The upgrade is not ready to activate."
              }} =
               Lettermint.Domains.activate_dkim_upgrade(team_client(json(422, unavailable)), "d")

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Domains.rotate_dkim_key(
                 team_client(json(404, %{message: "Not found."})),
                 "d"
               )
    end
  end

  describe "domain reactivation" do
    defp reactivated_domain do
      %{
        id: "d 1",
        domain: "acme.com",
        dkim_mode: "managed_cname",
        dkim_selector_prefix: "acme",
        rotation_ready: false,
        status_changed_at: "2026-12-01T09:00:00Z",
        deactivated_at: nil,
        dkim_transition: nil,
        dns_records: [
          %{
            id: "r1",
            type: "CNAME",
            hostname: "acme1._domainkey",
            fqdn: "acme1._domainkey.acme.com",
            content: "acme1.dkim.lettermint.co",
            status: "pending",
            purpose: "dkim",
            required_for_verification: true,
            verified_at: nil,
            last_checked_at: nil
          }
        ],
        created_at: "2026-10-01T09:00:00Z"
      }
    end

    test "domains.reactivate posts without a body with the team token and decodes the domain" do
      client =
        team_client(json(200, %{data: reactivated_domain(), message: "Domain reactivated."}))

      assert {:ok,
              %Types.DomainMutationResponse{
                message: "Domain reactivated.",
                data: %Types.DomainData{
                  id: "d 1",
                  dkim_mode: "managed_cname",
                  dkim_selector_prefix: "acme",
                  deactivated_at: nil,
                  dns_records: [
                    %Types.DomainDnsRecordData{type: "CNAME", hostname: "acme1._domainkey"}
                  ]
                }
              }} = Lettermint.Domains.reactivate(client, "d 1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/domains/d%201/reactivate"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == nil
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "domains.reactivate validates the domain ID, needs the team token and rejects unknown options" do
      for id <- ["", ".", ".."] do
        assert_raise Lettermint.ConfigError, ~r/domains.reactivate: domainId/, fn ->
          Lettermint.Domains.reactivate(team_client(), id)
        end
      end

      assert_raise Lettermint.ConfigError, ~r/domains.reactivate needs :team_token/, fn ->
        Lettermint.Domains.reactivate(sending_client(), "d")
      end

      assert_raise Lettermint.ConfigError,
                   ~r/domains.reactivate: unknown option :idempotency_key/,
                   fn ->
                     Lettermint.Domains.reactivate(team_client(), "d", idempotency_key: "k")
                   end

      refute_received {:request, _}
    end

    test "domains.reactivate maps 422 to a ValidationError with the code, and 404 to a NotFoundError" do
      unavailable = %{
        message: "The domain cannot be reactivated.",
        error: "DOMAIN_REACTIVATION_UNAVAILABLE"
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                code: "DOMAIN_REACTIVATION_UNAVAILABLE",
                message: "The domain cannot be reactivated."
              }} = Lettermint.Domains.reactivate(team_client(json(422, unavailable)), "d")

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Domains.reactivate(
                 team_client(json(404, %{message: "Not found."})),
                 "d"
               )
    end

    test "checking the DNS records of an inactive domain maps 409 to a ConflictError" do
      inactive = %{message: "The domain is inactive.", error: "DOMAIN_INACTIVE"}

      assert {:error, %Lettermint.ConflictError{status: 409, code: "DOMAIN_INACTIVE"}} =
               Lettermint.Domains.verify_dns_records(team_client(json(409, inactive)), "d")

      assert {:error, %Lettermint.ConflictError{status: 409, code: "DOMAIN_INACTIVE"}} =
               Lettermint.Domains.verify_dns_record(team_client(json(409, inactive)), "d", "r")
    end

    test "domains decode deactivated_at as a value, nil or :unset" do
      domain = %{id: "d", domain: "acme.com", deactivated_at: "2026-12-01T09:00:00Z"}

      assert {:ok, %Types.DomainData{deactivated_at: "2026-12-01T09:00:00Z"}} =
               Lettermint.Domains.retrieve(team_client(json(200, domain)), "d")

      assert {:ok, %Types.DomainData{deactivated_at: nil}} =
               Lettermint.Domains.retrieve(
                 team_client(json(200, %{domain | deactivated_at: nil})),
                 "d"
               )

      assert {:ok, %Types.DomainData{deactivated_at: :unset, dkim_selector_prefix: :unset}} =
               Lettermint.Domains.retrieve(
                 team_client(json(200, Map.delete(domain, :deactivated_at))),
                 "d"
               )

      page = %{data: [domain, %{domain | deactivated_at: nil}, %{id: "d2"}], next_cursor: nil}

      assert {:ok,
              %{
                data: [
                  %Types.DomainListData{deactivated_at: "2026-12-01T09:00:00Z"},
                  %Types.DomainListData{deactivated_at: nil},
                  %Types.DomainListData{deactivated_at: :unset}
                ]
              }} = Lettermint.Domains.list(team_client(json(200, page)))
    end

    test "domains.create sends dkim_selector_prefix from a struct or a map, and leaves it out when unset" do
      client =
        team_client(json(201, %{id: "d", domain: "acme.com", dkim_selector_prefix: "acme"}))

      assert {:ok, %Types.DomainData{dkim_selector_prefix: "acme"}} =
               Lettermint.Domains.create(client, %Types.StoreDomainData{
                 domain: "acme.com",
                 dkim_selector_prefix: "acme"
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "domain" => "acme.com",
               "dkim_selector_prefix" => "acme"
             }

      assert {:ok, _} =
               Lettermint.Domains.create(client, %{
                 domain: "acme.com",
                 dkim_selector_prefix: "acme"
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "domain" => "acme.com",
               "dkim_selector_prefix" => "acme"
             }

      assert {:ok, _} =
               Lettermint.Domains.create(client, %Types.StoreDomainData{domain: "acme.com"})

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"domain" => "acme.com"}
    end
  end

  describe "webhook scopes" do
    test "webhooks.create and webhooks.update send the except_projects and except_routes scopes" do
      client = team_client(json(200, %{data: %{id: "w"}}))

      assert {:ok, _} =
               Lettermint.Webhooks.create(client, %Types.StoreWebhookData{
                 name: "All but staging",
                 url: "https://example.com/hook",
                 events: ["message.delivered"],
                 scope: "except_projects",
                 project_ids: ["p1"]
               })

      assert_receive {:request, request}

      assert %{"scope" => "except_projects", "project_ids" => ["p1"]} =
               Jason.decode!(request.body)

      assert {:ok, _} =
               Lettermint.Webhooks.update(client, "w", %{
                 scope: "except_routes",
                 route_ids: ["r1"]
               })

      assert_receive {:request, request}
      assert request.method == :put
      assert Jason.decode!(request.body) == %{"scope" => "except_routes", "route_ids" => ["r1"]}
    end

    test "webhook deliveries decode the connection_error status" do
      assert "connection_error" in Types.WebhookDeliveryStatus.values()

      assert {:ok, %Types.WebhookDeliveryData{status: "connection_error"}} =
               Lettermint.Webhooks.Deliveries.retrieve(
                 team_client(json(200, %{id: "d", status: "connection_error"})),
                 "w",
                 "d"
               )
    end
  end

  describe "webhook test deliveries" do
    defp queued, do: json(200, %{message: "Test webhook queued.", delivery_id: "del-1"})

    test "webhooks.test without a body posts no body, with or without options" do
      for call <- [
            &Lettermint.Webhooks.test(&1, "w 1"),
            &Lettermint.Webhooks.test(&1, "w 1", timeout: 5_000),
            &Lettermint.Webhooks.test(&1, "w 1", []),
            &Lettermint.Webhooks.test(&1, "w 1", nil, timeout: 5_000)
          ] do
        assert {:ok,
                %Types.TestWebhookResponse{message: "Test webhook queued.", delivery_id: "del-1"}} =
                 call.(team_client(queued()))

        assert_receive {:request, request}
        assert request.method == :post
        assert path(request) == "/v1/webhooks/w%201/test"
        assert header(request, "authorization") == "Bearer " <> team_token()
        assert header(request, "x-lettermint-token") == nil
        assert header(request, "idempotency-key") == nil
        assert header(request, "content-type") == nil
        assert request.body == nil
      end

      Lettermint.Webhooks.test(team_client(queued()), "w", timeout: 5_000)
      assert_receive {:request, %{timeout: 5_000}}
    end

    test "webhooks.test sends the event and email of a sample as JSON" do
      client = team_client(queued())

      assert {:ok, %Types.TestWebhookResponse{delivery_id: "del-1"}} =
               Lettermint.Webhooks.test(
                 client,
                 "w",
                 %{event: "message.delivered", email: "jane@example.com"},
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert path(request) == "/v1/webhooks/w/test"
      assert header(request, "content-type") == "application/json"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "event" => "message.delivered",
               "email" => "jane@example.com"
             }

      assert {:ok, _} =
               Lettermint.Webhooks.test(client, "w", %Types.TestWebhookData{
                 event: "inbound.rejected"
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"event" => "inbound.rejected"}

      assert {:ok, _} = Lettermint.Webhooks.test(client, "w", %Types.TestWebhookData{})
      assert_receive {:request, request}
      assert request.body == "{}"
      assert header(request, "content-type") == "application/json"
    end

    test "webhooks.test validates its arguments before any request" do
      assert_raise Lettermint.ConfigError, ~r/webhooks.test: the body must be a map/, fn ->
        Lettermint.Webhooks.test(team_client(), "w", [event: "message.delivered"], timeout: 1_000)
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.test: unknown option :event/, fn ->
        Lettermint.Webhooks.test(team_client(), "w", event: "message.delivered")
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.test: webhookId/, fn ->
        Lettermint.Webhooks.test(team_client(), "..", %{event: "message.delivered"})
      end

      assert_raise Lettermint.ConfigError, ~r/webhooks.test needs :team_token/, fn ->
        Lettermint.Webhooks.test(sending_client(), "w", %{event: "message.delivered"})
      end

      refute_received {:request, _}
    end

    test "webhooks.test maps 422 to a ValidationError" do
      invalid = %{
        message: "The email field must be a valid email address.",
        errors: %{email: ["The email field must be a valid email address."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                errors: %{"email" => ["The email field must be a valid email address."]}
              }} =
               Lettermint.Webhooks.test(team_client(json(422, invalid)), "w", %{email: "nope"})
    end
  end

  describe "project tracking domain" do
    defp tracking_domain(overrides \\ %{}) do
      Map.merge(
        %{
          domain: "track.acme.com",
          verified: false,
          active: false,
          verified_at: nil,
          last_verification_at: nil,
          cname_target: "track.lettermint.co"
        },
        overrides
      )
    end

    defp verification(overrides) do
      Map.merge(
        %{
          domain: "track.acme.com",
          verified: false,
          verified_at: nil,
          expected_cname: "track.lettermint.co",
          found_cname: nil,
          temporary_error: false
        },
        overrides
      )
    end

    test "projects.tracking_domain.retrieve gets the domain" do
      client = team_client(json(200, tracking_domain(%{domain: nil})))

      assert {:ok,
              %Types.ProjectTrackingDomain{
                domain: nil,
                verified: false,
                active: false,
                cname_target: "track.lettermint.co"
              }} = Lettermint.Projects.TrackingDomain.retrieve(client, "p 1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/projects/p%201/tracking-domain"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "projects.tracking_domain.update puts the domain and decodes the mutation response" do
      client =
        team_client(json(200, %{data: tracking_domain(), message: "Tracking domain saved."}))

      assert {:ok,
              %Types.ProjectTrackingDomainMutationResponse{
                message: "Tracking domain saved.",
                data: %Types.ProjectTrackingDomain{
                  domain: "track.acme.com",
                  verified: false,
                  cname_target: "track.lettermint.co"
                }
              }} =
               Lettermint.Projects.TrackingDomain.update(
                 client,
                 "p 1",
                 %Types.UpdateProjectTrackingDomainData{domain: "track.acme.com"},
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :put
      assert path(request) == "/v1/projects/p%201/tracking-domain"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000
      assert Jason.decode!(request.body) == %{"domain" => "track.acme.com"}

      assert {:ok, _} =
               Lettermint.Projects.TrackingDomain.update(client, "p 1", %{domain: "t.acme.com"})

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"domain" => "t.acme.com"}
    end

    test "projects.tracking_domain.delete returns :ok for 204" do
      client = team_client(raw(204, ""))
      assert :ok = Lettermint.Projects.TrackingDomain.delete(client, "p 1")
      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/projects/p%201/tracking-domain"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.body == nil
    end

    test "projects.tracking_domain.verify posts no body and decodes the outcome" do
      verified =
        verification(%{
          verified: true,
          verified_at: "2026-11-26T09:00:00Z",
          found_cname: "track.lettermint.co"
        })

      client = team_client(json(200, %{data: verified, message: "Domain verified."}))

      assert {:ok,
              %Types.ProjectTrackingDomainVerificationResponse{
                message: "Domain verified.",
                data: %Types.ProjectTrackingDomainVerification{
                  domain: "track.acme.com",
                  verified: true,
                  verified_at: "2026-11-26T09:00:00Z",
                  expected_cname: "track.lettermint.co",
                  found_cname: "track.lettermint.co",
                  temporary_error: false
                }
              }} = Lettermint.Projects.TrackingDomain.verify(client, "p 1")

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/projects/p%201/tracking-domain/verify"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == nil
      assert request.body == nil
    end

    test "a failed CNAME check is a ValidationError whose body holds the outcome" do
      failed = %{
        data: verification(%{found_cname: "other.example.net"}),
        message: "The CNAME record points to other.example.net."
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                message: "The CNAME record points to other.example.net.",
                errors: nil,
                body: %{
                  "data" => %{
                    "verified" => false,
                    "expected_cname" => "track.lettermint.co",
                    "found_cname" => "other.example.net",
                    "temporary_error" => false
                  }
                }
              }} =
               Lettermint.Projects.TrackingDomain.verify(team_client(json(422, failed)), "p")

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Projects.TrackingDomain.retrieve(
                 team_client(json(404, %{message: "Not found."})),
                 "p"
               )
    end

    test "projects.tracking_domain validates the project ID and needs the team token" do
      calls = [
        {"retrieve", &Lettermint.Projects.TrackingDomain.retrieve(&1, &2)},
        {"update", &Lettermint.Projects.TrackingDomain.update(&1, &2, %{domain: "t.acme.com"})},
        {"delete", &Lettermint.Projects.TrackingDomain.delete(&1, &2)},
        {"verify", &Lettermint.Projects.TrackingDomain.verify(&1, &2)}
      ]

      for {name, call} <- calls do
        for id <- ["", ".", ".."] do
          assert_raise Lettermint.ConfigError,
                       ~r/projects.tracking_domain.#{name}: projectId/,
                       fn -> call.(team_client(), id) end
        end

        assert_raise Lettermint.ConfigError,
                     ~r/projects.tracking_domain.#{name} needs :team_token/,
                     fn -> call.(sending_client(), "p") end
      end

      refute_received {:request, _}
    end
  end

  describe "team invites" do
    defp invite(overrides \\ %{}) do
      Map.merge(
        %{
          id: "i 1",
          email: "jane@example.com",
          role: %{id: "r1", name: "Developer"},
          project_access: %{scope: "selected", projects: [%{id: "p1", name: "Production"}]},
          created_at: "2026-10-20T09:00:00Z"
        },
        overrides
      )
    end

    test "team.invites.create posts the invite and decodes the 201" do
      client = team_client(json(201, invite(%{future: 1})))

      assert {:ok,
              %Types.TeamInviteData{
                id: "i 1",
                email: "jane@example.com",
                role: %Types.TeamInviteDataRole{id: "r1", name: "Developer"},
                project_access: %Types.TeamMemberProjectAccessData{
                  scope: "selected",
                  projects: [%Types.TeamMemberProjectAccessDataProjectsItem{id: "p1"}]
                },
                created_at: "2026-10-20T09:00:00Z",
                extra: %{"future" => 1}
              }} =
               Lettermint.Team.Invites.create(
                 client,
                 %Types.CreateTeamInviteData{
                   email: "jane@example.com",
                   role_id: "r1",
                   project_access: %Types.CreateTeamInviteDataProjectAccess{
                     scope: "selected",
                     project_ids: ["p1"]
                   }
                 },
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/team/invites"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "email" => "jane@example.com",
               "role_id" => "r1",
               "project_access" => %{"scope" => "selected", "project_ids" => ["p1"]}
             }

      assert {:ok, %Types.TeamInviteData{}} =
               Lettermint.Team.Invites.create(client, %{
                 email: "jane@example.com",
                 role_id: "r1",
                 project_access: %{scope: "all"}
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "email" => "jane@example.com",
               "role_id" => "r1",
               "project_access" => %{"scope" => "all"}
             }
    end

    test "team.invites.update puts the replacement and decodes the invite" do
      client = team_client(json(200, invite(%{email: "john@example.com"})))

      assert {:ok, %Types.TeamInviteData{id: "i 1", email: "john@example.com"}} =
               Lettermint.Team.Invites.update(client, "i 1", %Types.UpdateTeamInviteData{
                 email: "john@example.com",
                 role_id: "r2",
                 project_access: %Types.UpdateTeamInviteDataProjectAccess{scope: "all"}
               })

      assert_receive {:request, request}
      assert request.method == :put
      assert path(request) == "/v1/team/invites/i%201"
      assert header(request, "authorization") == "Bearer " <> team_token()

      assert Jason.decode!(request.body) == %{
               "email" => "john@example.com",
               "role_id" => "r2",
               "project_access" => %{"scope" => "all"}
             }
    end

    test "team.invites list, retrieve and revoke" do
      client = team_client(json(200, %{data: [invite()], next_cursor: "c2"}))

      assert {:ok, %Types.CursorPage{data: [%Types.TeamInviteData{id: "i 1"}], next_cursor: "c2"}} =
               Lettermint.Team.Invites.list(client, %{page: %{size: 10, cursor: "c1"}})

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/team/invites"

      assert URI.decode_query(query(request)) == %{
               "page[size]" => "10",
               "page[cursor]" => "c1"
             }

      assert header(request, "authorization") == "Bearer " <> team_token()

      assert {:ok, %Types.TeamInviteData{id: "i 1", role: %Types.TeamInviteDataRole{}}} =
               Lettermint.Team.Invites.retrieve(team_client(json(200, invite())), "i 1")

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/team/invites/i%201"
      assert request.body == nil

      assert {:ok, %Types.MessageResponse{message: "Invite revoked."}} =
               Lettermint.Team.Invites.revoke(
                 team_client(json(200, %{message: "Invite revoked."})),
                 "i 1"
               )

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/team/invites/i%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.body == nil
    end

    test "team.invites.iterate follows page[cursor]" do
      client =
        team_client(fn request ->
          case URI.decode_query(query(request) || "") do
            %{"page[cursor]" => "c2"} ->
              json(200, %{data: [invite(%{id: "i2"})], next_cursor: nil})

            _ ->
              json(200, %{data: [invite(%{id: "i1"})], next_cursor: "c2"})
          end
        end)

      assert Enum.map(Lettermint.Team.Invites.iterate(client, %{page: %{size: 1}}), & &1.id) ==
               ["i1", "i2"]

      assert_receive {:request, first}
      assert path(first) == "/v1/team/invites"
      assert URI.decode_query(query(first)) == %{"page[size]" => "1"}
      assert_receive {:request, second}
      assert URI.decode_query(query(second)) == %{"page[size]" => "1", "page[cursor]" => "c2"}
    end

    test "team.invites validates its path parameters and needs the team token" do
      assert_raise Lettermint.ConfigError, ~r/team.invites.retrieve: inviteId/, fn ->
        Lettermint.Team.Invites.retrieve(team_client(), "")
      end

      assert_raise Lettermint.ConfigError, ~r/team.invites.update: inviteId/, fn ->
        Lettermint.Team.Invites.update(team_client(), "..", %{})
      end

      assert_raise Lettermint.ConfigError, ~r/team.invites.revoke: inviteId/, fn ->
        Lettermint.Team.Invites.revoke(team_client(), ".")
      end

      assert_raise Lettermint.ConfigError, ~r/team.invites.create needs :team_token/, fn ->
        Lettermint.Team.Invites.create(sending_client(), %{})
      end

      assert_raise Lettermint.ConfigError, ~r/team.invites.list needs :team_token/, fn ->
        Lettermint.Team.Invites.list(sending_client())
      end

      refute_received {:request, _}
    end

    test "team.invites maps 409 to a ConflictError and 422 to a ValidationError" do
      conflict = %{
        error: %{code: "stale_resource", message: "The invite was changed in the meantime."}
      }

      assert {:error, %Lettermint.ConflictError{status: 409, code: "stale_resource"} = error} =
               Lettermint.Team.Invites.create(team_client(json(409, conflict)), %{})

      assert error.message == "The invite was changed in the meantime."
      assert Lettermint.Error.is_api_error(error)

      invalid = %{
        message: "The email field must be a valid email address.",
        errors: %{email: ["The email field must be a valid email address."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                errors: %{"email" => ["The email field must be a valid email address."]}
              }} = Lettermint.Team.Invites.update(team_client(json(422, invalid)), "i", %{})
    end
  end

  describe "team roles" do
    defp role(overrides \\ %{}) do
      Map.merge(
        %{
          id: "r 1",
          name: "Support",
          description: "Handles support tickets",
          system_key: nil,
          permissions: ["members:read", "messages:read"],
          assignable: true
        },
        overrides
      )
    end

    test "team.create_role posts the role and decodes the 201 with its description" do
      client = team_client(json(201, role(%{future: 1})))

      assert {:ok,
              %Types.TeamRoleData{
                id: "r 1",
                name: "Support",
                description: "Handles support tickets",
                system_key: nil,
                permissions: ["members:read", "messages:read"],
                assignable: true,
                extra: %{"future" => 1}
              }} =
               Lettermint.Team.create_role(
                 client,
                 %Types.CreateTeamRoleData{
                   name: "Support",
                   description: "Handles support tickets",
                   permissions: ["members:read", "messages:read"]
                 },
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/team/roles"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "name" => "Support",
               "description" => "Handles support tickets",
               "permissions" => ["members:read", "messages:read"]
             }

      assert {:ok, _} =
               Lettermint.Team.create_role(client, %Types.CreateTeamRoleData{
                 name: "Support",
                 permissions: ["members:read"]
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "name" => "Support",
               "permissions" => ["members:read"]
             }

      assert {:ok, _} =
               Lettermint.Team.create_role(client, %{
                 name: "Support",
                 description: nil,
                 permissions: []
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "name" => "Support",
               "description" => nil,
               "permissions" => []
             }
    end

    test "team.retrieve_role decodes description as a value, nil or :unset" do
      assert {:ok, %Types.TeamRoleData{id: "r 1", description: "Handles support tickets"}} =
               Lettermint.Team.retrieve_role(team_client(json(200, role())), "r 1")

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/team/roles/r%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.body == nil

      assert {:ok, %Types.TeamRoleData{description: nil, system_key: "admin"}} =
               Lettermint.Team.retrieve_role(
                 team_client(json(200, role(%{description: nil, system_key: "admin"}))),
                 "r"
               )

      assert {:ok, %Types.TeamRoleData{description: :unset}} =
               Lettermint.Team.retrieve_role(
                 team_client(json(200, Map.delete(role(), :description))),
                 "r"
               )

      assert {:ok, %Types.TeamRoleListResponse{data: [%Types.TeamRoleData{description: nil}]}} =
               Lettermint.Team.roles(team_client(json(200, %{data: [role(%{description: nil})]})))
    end

    test "team.update_role puts the replacement" do
      client = team_client(json(200, role(%{name: "Support desk"})))

      assert {:ok, %Types.TeamRoleData{name: "Support desk"}} =
               Lettermint.Team.update_role(client, "r 1", %Types.UpdateTeamRoleData{
                 name: "Support desk",
                 description: nil,
                 permissions: ["members:read"]
               })

      assert_receive {:request, request}
      assert request.method == :put
      assert path(request) == "/v1/team/roles/r%201"
      assert header(request, "authorization") == "Bearer " <> team_token()

      assert Jason.decode!(request.body) == %{
               "name" => "Support desk",
               "description" => nil,
               "permissions" => ["members:read"]
             }
    end

    test "team.delete_role sends replacement_role_id only when given" do
      client = team_client(json(200, %{message: "Role deleted."}))

      assert {:ok, %Types.MessageResponse{message: "Role deleted."}} =
               Lettermint.Team.delete_role(client, "r 1")

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/team/roles/r%201"
      assert query(request) == nil
      assert request.url == "https://api.lettermint.co/v1/team/roles/r%201"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.body == nil

      assert {:ok, %Types.MessageResponse{}} =
               Lettermint.Team.delete_role(client, "r 1", %{replacement_role_id: "r 2"},
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert path(request) == "/v1/team/roles/r%201"
      assert query(request) == "replacement_role_id=r+2"
      assert request.timeout == 5_000
      assert request.body == nil
    end

    test "team.duplicate_role posts the new name and the optional description" do
      client = team_client(json(201, role(%{id: "r 2", name: "Support copy"})))

      assert {:ok, %Types.TeamRoleData{id: "r 2", name: "Support copy"}} =
               Lettermint.Team.duplicate_role(client, "r 1", %Types.DuplicateTeamRoleData{
                 name: "Support copy"
               })

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/team/roles/r%201/duplicate"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert Jason.decode!(request.body) == %{"name" => "Support copy"}

      assert {:ok, _} =
               Lettermint.Team.duplicate_role(client, "r 1", %{
                 name: "Support copy",
                 description: "A copy"
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "Support copy", "description" => "A copy"}
    end

    test "team role functions validate their arguments and need the team token" do
      assert_raise Lettermint.ConfigError, ~r/team.retrieve_role: roleId/, fn ->
        Lettermint.Team.retrieve_role(team_client(), "")
      end

      assert_raise Lettermint.ConfigError, ~r/team.update_role: roleId/, fn ->
        Lettermint.Team.update_role(team_client(), "..", %{})
      end

      assert_raise Lettermint.ConfigError, ~r/team.delete_role: roleId/, fn ->
        Lettermint.Team.delete_role(team_client(), ".")
      end

      assert_raise Lettermint.ConfigError, ~r/team.duplicate_role: roleId/, fn ->
        Lettermint.Team.duplicate_role(team_client(), "", %{name: "R"})
      end

      assert_raise Lettermint.ConfigError, ~r/team.delete_role: the query must be a map/, fn ->
        Lettermint.Team.delete_role(team_client(), "r", timeout: 1000)
      end

      assert_raise Lettermint.ConfigError, ~r/team.create_role needs :team_token/, fn ->
        Lettermint.Team.create_role(sending_client(), %{})
      end

      refute_received {:request, _}
    end

    test "team role functions map 409 to a ConflictError with the code" do
      body = %{
        error: %{code: "built_in_role_immutable", message: "Built-in roles cannot be changed."}
      }

      assert {:error,
              %Lettermint.ConflictError{status: 409, code: "built_in_role_immutable"} = error} =
               Lettermint.Team.update_role(team_client(json(409, body)), "r", %{})

      assert error.message == "Built-in roles cannot be changed."
      assert Lettermint.Error.is_api_error(error)

      assert {:error, %Lettermint.ConflictError{status: 409}} =
               Lettermint.Team.delete_role(team_client(json(409, body)), "r")
    end
  end

  describe "team members" do
    test "team.members.remove deletes the member and decodes the message" do
      client = team_client(json(200, %{message: "Member removed.", future: 1}))

      assert {:ok, %Types.MessageResponse{message: "Member removed.", extra: %{"future" => 1}}} =
               Lettermint.Team.Members.remove(client, "u 1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/team/members/u%201"
      assert query(request) == nil
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert header(request, "idempotency-key") == nil
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "team.members.remove validates its path parameter and needs the team token" do
      for id <- ["", ".", ".."] do
        assert_raise Lettermint.ConfigError, ~r/team.members.remove: userId/, fn ->
          Lettermint.Team.Members.remove(team_client(), id)
        end
      end

      assert_raise Lettermint.ConfigError, ~r/team.members.remove needs :team_token/, fn ->
        Lettermint.Team.Members.remove(sending_client(), "u")
      end

      refute_received {:request, _}
    end

    test "team.members.remove maps 409 to a ConflictError and 404 to a NotFoundError" do
      body = %{error: %{code: "owner_protected", message: "The Owner cannot be removed."}}

      assert {:error, %Lettermint.ConflictError{status: 409, code: "owner_protected"} = error} =
               Lettermint.Team.Members.remove(team_client(json(409, body)), "u")

      assert error.message == "The Owner cannot be removed."
      assert Lettermint.Error.is_api_error(error)

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Team.Members.remove(
                 team_client(json(404, %{message: "Not found."})),
                 "u"
               )
    end

    test "team.members.list and iterate send filter[project_id]" do
      member = %{id: "u1", name: "Jane", email: "jane@example.com"}
      client = team_client(json(200, %{data: [member], next_cursor: nil}))

      assert {:ok, %Types.CursorPage{data: [%Types.TeamMemberData{id: "u1"}]}} =
               Lettermint.Team.Members.list(client, %{filter: %{project_id: "p 1"}})

      assert_receive {:request, request}
      assert path(request) == "/v1/team/members"
      assert URI.decode_query(query(request)) == %{"filter[project_id]" => "p 1"}

      assert Enum.map(
               Lettermint.Team.Members.iterate(client, %{
                 page: %{size: 5},
                 filter: %{project_id: "p1"}
               }),
               & &1.id
             ) == ["u1"]

      assert_receive {:request, request}

      assert URI.decode_query(query(request)) == %{
               "filter[project_id]" => "p1",
               "page[size]" => "5"
             }

      assert {:ok, %Types.CursorPage{data: []}} =
               Lettermint.Team.Members.list(
                 team_client(json(200, %{data: [], next_cursor: nil})),
                 %{filter: %{project_id: "unknown"}}
               )
    end
  end

  describe "inbound malware quarantine, unmatched action and complaint rate" do
    defp inbound_route(overrides \\ %{}) do
      Map.merge(
        %{
          id: "r",
          name: "Support",
          slug: "support",
          route_type: "inbound",
          inbound_spam_threshold: 5.0,
          inbound_unmatched_action: "quarantine",
          inbound_quarantine_malware: false
        },
        overrides
      )
    end

    test "routes.create sends the malware quarantine and the unmatched action" do
      client = team_client(json(201, %{data: inbound_route(), message: "Route created."}))

      assert {:ok,
              %Types.RouteMutationResponse{
                message: "Route created.",
                data: %Types.RouteData{
                  route_type: "inbound",
                  inbound_unmatched_action: "quarantine",
                  inbound_quarantine_malware: false
                }
              }} =
               Lettermint.Routes.create(
                 client,
                 "p 1",
                 %Types.StoreRouteData{
                   name: "Support",
                   route_type: "inbound",
                   inbound_quarantine_malware: false,
                   inbound_unmatched_action: "quarantine"
                 },
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/projects/p%201/routes"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "name" => "Support",
               "route_type" => "inbound",
               "inbound_quarantine_malware" => false,
               "inbound_unmatched_action" => "quarantine"
             }

      assert {:ok, _} =
               Lettermint.Routes.create(client, "p", %{
                 name: "Support",
                 route_type: "inbound",
                 inbound_settings: %{inbound_unmatched_action: "reject"}
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "name" => "Support",
               "route_type" => "inbound",
               "inbound_settings" => %{"inbound_unmatched_action" => "reject"}
             }

      assert {:ok, _} =
               Lettermint.Routes.create(client, "p", %Types.StoreRouteData{
                 name: "Support",
                 route_type: "inbound"
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "Support", "route_type" => "inbound"}
    end

    test "routes.update sends the malware quarantine and the unmatched action" do
      client = team_client(json(200, %{data: inbound_route(), message: "Route updated."}))

      assert {:ok, %Types.RouteMutationResponse{data: %Types.RouteData{id: "r"}}} =
               Lettermint.Routes.update(client, "r 1", %Types.UpdateRouteData{
                 inbound_quarantine_malware: true,
                 inbound_unmatched_action: "spam_filter"
               })

      assert_receive {:request, request}
      assert request.method == :put
      assert path(request) == "/v1/routes/r%201"
      assert header(request, "authorization") == "Bearer " <> team_token()

      assert Jason.decode!(request.body) == %{
               "inbound_quarantine_malware" => true,
               "inbound_unmatched_action" => "spam_filter"
             }

      assert {:ok, _} =
               Lettermint.Routes.update(client, "r", %Types.UpdateRouteData{
                 inbound_settings: %Types.UpdateRouteInboundSettingsData{
                   inbound_quarantine_malware: false,
                   inbound_unmatched_action: "reject"
                 }
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "inbound_settings" => %{
                 "inbound_quarantine_malware" => false,
                 "inbound_unmatched_action" => "reject"
               }
             }

      assert {:ok, _} = Lettermint.Routes.update(client, "r", %Types.UpdateRouteData{name: "S"})
      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"name" => "S"}

      assert {:error, %Lettermint.ValidationError{status: 422}} =
               Lettermint.Routes.update(
                 team_client(json(422, %{message: "Invalid.", errors: %{}})),
                 "r",
                 %{inbound_unmatched_action: "bounce"}
               )
    end

    test "messages.retrieve decodes the malware that the scanner found" do
      client =
        team_client(
          json(200, %{
            id: "m",
            type: "inbound",
            status: "quarantined",
            malware: %{
              signatures: ["Win.Trojan.Agent-123", "Eicar-Signature"],
              detections: [
                %{
                  signature: "Win.Trojan.Agent-123",
                  kind: "trojan",
                  platform: "win",
                  family: "Agent"
                },
                %{signature: "Eicar-Signature", kind: "test", platform: nil, family: nil}
              ]
            }
          })
        )

      assert {:ok, %Types.MessageData{id: "m", malware: malware}} =
               Lettermint.Messages.retrieve(client, "m")

      assert %Types.MessageMalwareData{
               signatures: ["Win.Trojan.Agent-123", "Eicar-Signature"],
               detections: [
                 %Types.MessageMalwareDetectionData{
                   signature: "Win.Trojan.Agent-123",
                   kind: "trojan",
                   platform: "win",
                   family: "Agent"
                 },
                 %Types.MessageMalwareDetectionData{kind: "test", platform: nil, family: nil}
               ]
             } = malware

      assert {:ok, %Types.MessageData{malware: :unset}} =
               Lettermint.Messages.retrieve(team_client(json(200, %{id: "m"})), "m")

      assert "inbound_malware_detected" in Types.MessageEventType.values()
    end

    test "stats.retrieve decodes the complaint rate when it is there" do
      stats = fn totals ->
        team_client(json(200, %{from: "2026-11-01", to: "2026-11-30", totals: totals, daily: []}))
      end

      query = %{from: "2026-11-01", to: "2026-11-30"}

      assert {:ok, %Types.StatsData{totals: %Types.StatsTotalsData{complaint_rate: 0.002}}} =
               Lettermint.Stats.retrieve(
                 stats.(%{delivered: 1000, spam_complaints: 2, complaint_rate: 0.002}),
                 query
               )

      assert {:ok, %Types.StatsData{totals: %Types.StatsTotalsData{complaint_rate: nil}}} =
               Lettermint.Stats.retrieve(stats.(%{delivered: 0, complaint_rate: nil}), query)

      assert {:ok,
              %Types.StatsData{
                totals: %Types.StatsTotalsData{delivered: 10, complaint_rate: :unset}
              }} = Lettermint.Stats.retrieve(stats.(%{delivered: 10}), query)
    end
  end

  describe "route inbound rules" do
    defp inbound_rule(overrides \\ %{}) do
      Map.merge(
        %{
          id: "rule-1",
          position: 1,
          action: "allow",
          senders: [
            %{type: "domain", value: "partner.example"},
            %{type: "email", value: "boss@example.com"}
          ],
          last_matched_at: nil,
          created_at: "2026-12-01T09:00:00Z"
        },
        overrides
      )
    end

    test "routes.inbound_rules.list gets the rules in order" do
      client =
        team_client(
          json(200, %{
            data: [
              inbound_rule(),
              inbound_rule(%{
                id: "rule-2",
                position: 2,
                action: "reject",
                senders: [%{type: "domain", value: "spam.example"}],
                last_matched_at: "2026-12-02T10:00:00Z"
              })
            ]
          })
        )

      assert {:ok,
              %Types.InboundRuleListResponse{
                data: [
                  %Types.InboundRule{
                    id: "rule-1",
                    position: 1,
                    action: "allow",
                    last_matched_at: nil,
                    senders: [
                      %Types.InboundRuleSender{type: "domain", value: "partner.example"},
                      %Types.InboundRuleSender{type: "email", value: "boss@example.com"}
                    ]
                  },
                  %Types.InboundRule{
                    id: "rule-2",
                    action: "reject",
                    last_matched_at: "2026-12-02T10:00:00Z"
                  }
                ]
              }} = Lettermint.Routes.InboundRules.list(client, "r 1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :get
      assert path(request) == "/v1/routes/r%201/inbound-rules"
      assert query(request) == nil
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "x-lettermint-token") == nil
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "routes.inbound_rules.create posts the rule and decodes the mutation response" do
      client = team_client(json(201, %{data: inbound_rule(), message: "Inbound rule created."}))

      assert {:ok,
              %Types.InboundRuleMutationResponse{
                message: "Inbound rule created.",
                data: %Types.InboundRule{id: "rule-1", action: "allow", position: 1}
              }} =
               Lettermint.Routes.InboundRules.create(
                 client,
                 "r 1",
                 %Types.CreateInboundRuleRequest{
                   action: "allow",
                   senders: ["partner.example", "boss@example.com"],
                   position: 1
                 },
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :post
      assert path(request) == "/v1/routes/r%201/inbound-rules"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000

      assert Jason.decode!(request.body) == %{
               "action" => "allow",
               "senders" => ["partner.example", "boss@example.com"],
               "position" => 1
             }

      assert {:ok, _} =
               Lettermint.Routes.InboundRules.create(client, "r", %{
                 action: "reject",
                 senders: ["spam.example"]
               })

      assert_receive {:request, request}
      assert Jason.decode!(request.body) == %{"action" => "reject", "senders" => ["spam.example"]}
    end

    test "routes.inbound_rules.update patches only the given fields" do
      client =
        team_client(
          json(200, %{data: inbound_rule(%{position: 3}), message: "Inbound rule updated."})
        )

      assert {:ok,
              %Types.InboundRuleMutationResponse{
                message: "Inbound rule updated.",
                data: %Types.InboundRule{id: "rule-1", position: 3}
              }} =
               Lettermint.Routes.InboundRules.update(
                 client,
                 "r 1",
                 "rule/1",
                 %Types.UpdateInboundRuleRequest{position: 3},
                 timeout: 5_000
               )

      assert_receive {:request, request}
      assert request.method == :patch
      assert path(request) == "/v1/routes/r%201/inbound-rules/rule%2F1"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert header(request, "idempotency-key") == nil
      assert header(request, "content-type") == "application/json"
      assert request.timeout == 5_000
      assert Jason.decode!(request.body) == %{"position" => 3}

      assert {:ok, _} =
               Lettermint.Routes.InboundRules.update(client, "r", "rule-1", %{
                 action: "quarantine",
                 senders: ["other.example"],
                 position: 2
               })

      assert_receive {:request, request}

      assert Jason.decode!(request.body) == %{
               "action" => "quarantine",
               "senders" => ["other.example"],
               "position" => 2
             }
    end

    test "routes.inbound_rules.delete deletes the rule" do
      client = team_client(json(200, %{message: "Inbound rule deleted."}))

      assert {:ok, %Types.MessageResponse{message: "Inbound rule deleted."}} =
               Lettermint.Routes.InboundRules.delete(client, "r 1", "rule-1", timeout: 5_000)

      assert_receive {:request, request}
      assert request.method == :delete
      assert path(request) == "/v1/routes/r%201/inbound-rules/rule-1"
      assert header(request, "authorization") == "Bearer " <> team_token()
      assert request.body == nil
      assert request.timeout == 5_000
    end

    test "a duplicate sender is a ValidationError" do
      body = %{
        message: "The sender partner.example is already in another allow rule.",
        errors: %{"senders.0" => ["The sender partner.example is already in another allow rule."]}
      }

      assert {:error,
              %Lettermint.ValidationError{
                status: 422,
                message: "The sender partner.example is already in another allow rule.",
                errors: %{"senders.0" => [_]}
              }} =
               Lettermint.Routes.InboundRules.create(team_client(json(422, body)), "r", %{
                 action: "allow",
                 senders: ["partner.example"]
               })

      assert {:error, %Lettermint.NotFoundError{status: 404}} =
               Lettermint.Routes.InboundRules.list(
                 team_client(json(404, %{message: "Not found."})),
                 "r"
               )
    end

    test "routes.inbound_rules validates the IDs and needs the team token" do
      calls = [
        {"list", "routeId", &Lettermint.Routes.InboundRules.list(&1, &2)},
        {"create", "routeId",
         &Lettermint.Routes.InboundRules.create(&1, &2, %{action: "reject", senders: ["x.co"]})},
        {"update", "routeId", &Lettermint.Routes.InboundRules.update(&1, &2, "rule", %{})},
        {"update", "ruleId", &Lettermint.Routes.InboundRules.update(&1, "r", &2, %{})},
        {"delete", "routeId", &Lettermint.Routes.InboundRules.delete(&1, &2, "rule")},
        {"delete", "ruleId", &Lettermint.Routes.InboundRules.delete(&1, "r", &2)}
      ]

      for {name, param, call} <- calls do
        for id <- ["", ".", ".."] do
          assert_raise Lettermint.ConfigError,
                       ~r/routes.inbound_rules.#{name}: #{param}/,
                       fn -> call.(team_client(), id) end
        end

        assert_raise Lettermint.ConfigError,
                     ~r/routes.inbound_rules.#{name} needs :team_token/,
                     fn -> call.(sending_client(), "r") end
      end

      refute_received {:request, _}
    end
  end

  describe "pagination" do
    defp pages(pages) do
      fn request ->
        params = URI.decode_query(query(request) || "")
        cursor = params["page[cursor]"] || params["cursor"] || "first"
        json(200, Map.fetch!(pages, cursor))
      end
    end

    test "list/3 returns a CursorPage" do
      client =
        team_client(
          json(200, %{
            data: [%{id: "d1", domain: "a.co"}],
            path: "/v1/domains",
            per_page: 1,
            next_cursor: "c2",
            next_page_url: nil,
            prev_cursor: nil,
            prev_page_url: nil
          })
        )

      assert {:ok,
              %Types.CursorPage{
                data: [%Types.DomainListData{id: "d1"}],
                next_cursor: "c2",
                per_page: 1
              }} = Lettermint.Domains.list(client)
    end

    test "iterate/3 streams every item lazily, following next_cursor" do
      client =
        team_client(
          pages(%{
            "first" => %{data: [%{id: "1"}, %{id: "2"}], next_cursor: "c2"},
            "c2" => %{data: [%{id: "3"}], next_cursor: "c3"},
            "c3" => %{data: [%{id: "4"}], next_cursor: nil}
          })
        )

      stream =
        Lettermint.Domains.iterate(client, %{page: %{size: 2}, filter: %{status: "verified"}})

      refute_received {:request, _}
      assert Enum.map(stream, & &1.id) == ["1", "2", "3", "4"]

      assert_receive {:request, first}

      assert URI.decode_query(query(first)) == %{
               "page[size]" => "2",
               "filter[status]" => "verified"
             }

      assert_receive {:request, second}

      assert URI.decode_query(query(second)) == %{
               "page[size]" => "2",
               "page[cursor]" => "c2",
               "filter[status]" => "verified"
             }

      assert_receive {:request, _}
      refute_received {:request, _}

      # Taking fewer items requests fewer pages.
      assert stream |> Enum.take(2) |> length() == 2
      assert_receive {:request, _}
      refute_received {:request, _}
    end

    test "uses the cursor parameter of the operation and stops on a repeated cursor" do
      client =
        team_client(
          pages(%{
            "first" => %{data: [%{id: "w1"}], next_cursor: "a"},
            "a" => %{data: [%{id: "w2"}], next_cursor: "a"}
          })
        )

      assert Enum.map(Lettermint.Webhooks.iterate(client), & &1.id) == ["w1", "w2"]
      assert_receive {:request, _}
      assert_receive {:request, second}
      assert query(second) == "cursor=a"

      client =
        team_client(
          pages(%{
            "first" => %{data: [%{message_id: "e1"}], next_cursor: "x"},
            "x" => %{data: [], next_cursor: ""}
          })
        )

      assert Enum.map(Lettermint.Messages.iterate_events(client, "m"), & &1.message_id) == ["e1"]
      assert_receive {:request, request}
      assert path(request) == "/v1/messages/m/events"
    end

    test "raises the error of a failed page and checks the configuration eagerly" do
      client = team_client(json(500, %{message: "boom"}))

      assert_raise Lettermint.ServerError, "boom", fn ->
        Enum.to_list(Lettermint.Suppressions.iterate(client))
      end

      assert_raise Lettermint.ConfigError, fn ->
        Lettermint.Routes.iterate(sending_client(), "p")
      end

      assert_raise Lettermint.ConfigError, fn -> Lettermint.Routes.iterate(team_client(), "") end

      assert_raise Lettermint.UnexpectedResponseError, fn ->
        Enum.to_list(Lettermint.Team.Members.iterate(team_client(json(200, %{items: []}))))
      end
    end
  end
end
