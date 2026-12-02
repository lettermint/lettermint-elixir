defmodule Lettermint.Routes do
  @moduledoc """
  Routes of a project. Needs `:team_token`. The inbound rules of an inbound
  route are in `Lettermint.Routes.InboundRules`.

  Every function takes the options `timeout:` (milliseconds) last.
  """

  alias Lettermint.{Client, Transport, Types}

  @type result(value) :: {:ok, value} | {:error, Lettermint.Error.t()}

  @doc "Lists the routes of a project, one page at a time. `query`: `t:Lettermint.Types.ListRoutesQuery.t/0`."
  @spec list(Client.t(), String.t(), Types.ListRoutesQuery.t(), keyword()) ::
          result(Types.ListRoutesResponse.t())
  def list(%Client{} = client, project_id, query \\ %{}, options \\ []) do
    Transport.call(client, "GET /projects/{projectId}/routes", %{
      label: "routes.list",
      path: %{"projectId" => project_id},
      query: query,
      options: options
    })
  end

  @doc "Streams every route of a project, following `next_cursor`. Raises the error of a failed page request."
  @spec iterate(Client.t(), String.t(), Types.ListRoutesQuery.t(), keyword()) ::
          Enumerable.t(Types.RouteListData.t())
  def iterate(%Client{} = client, project_id, query \\ %{}, options \\ []) do
    Transport.paginate(client, "GET /projects/{projectId}/routes", %{
      label: "routes.iterate",
      path: %{"projectId" => project_id},
      query: query,
      options: options
    })
  end

  @doc "Creates a route in a project."
  @spec create(Client.t(), String.t(), Types.StoreRouteData.t() | map(), keyword()) ::
          result(Types.RouteMutationResponse.t())
  def create(%Client{} = client, project_id, body, options \\ []) do
    Transport.call(client, "POST /projects/{projectId}/routes", %{
      label: "routes.create",
      path: %{"projectId" => project_id},
      body: body,
      options: options
    })
  end

  @doc "Retrieves a route."
  @spec retrieve(Client.t(), String.t(), Types.GetRouteQuery.t(), keyword()) ::
          result(Types.RouteData.t())
  def retrieve(%Client{} = client, route_id, query \\ %{}, options \\ []) do
    Transport.call(client, "GET /routes/{routeId}", %{
      label: "routes.retrieve",
      path: %{"routeId" => route_id},
      query: query,
      options: options
    })
  end

  @doc "Updates a route."
  @spec update(Client.t(), String.t(), Types.UpdateRouteData.t() | map(), keyword()) ::
          result(Types.RouteMutationResponse.t())
  def update(%Client{} = client, route_id, body, options \\ []) do
    Transport.call(client, "PUT /routes/{routeId}", %{
      label: "routes.update",
      path: %{"routeId" => route_id},
      body: body,
      options: options
    })
  end

  @doc "Deletes a route."
  @spec delete(Client.t(), String.t(), keyword()) :: result(Types.MessageResponse.t())
  def delete(%Client{} = client, route_id, options \\ []) do
    Transport.call(client, "DELETE /routes/{routeId}", %{
      label: "routes.delete",
      path: %{"routeId" => route_id},
      options: options
    })
  end

  @doc "Checks the inbound domain of a route."
  @spec verify_inbound_domain(Client.t(), String.t(), keyword()) ::
          result(Types.InboundDomainVerificationResponse.t())
  def verify_inbound_domain(%Client{} = client, route_id, options \\ []) do
    Transport.call(client, "POST /routes/{routeId}/verify-inbound-domain", %{
      label: "routes.verify_inbound_domain",
      path: %{"routeId" => route_id},
      options: options
    })
  end
end

defmodule Lettermint.Routes.InboundRules do
  @moduledoc """
  Inbound rules of an inbound route. Needs `:team_token`.

  A rule allows, quarantines or rejects the messages of a list of senders. A
  sender is an email address, or a domain that also covers its subdomains.
  Rules are checked in order, and the first rule that matches the From address
  of a message decides it:

    * `"allow"` skips the spam threshold, but only for senders that pass DMARC,
      or aligned DKIM or SPF. Other senders fall through to the next rule.
    * `"quarantine"` holds the message in quarantine.
    * `"reject"` refuses the message during the SMTP transaction with a 550
      reply. It is not stored or billed.

  Messages that no rule matches follow the route's `inbound_unmatched_action`
  (see `Lettermint.Routes.update/4`). A route has up to 50 rules and 1,000
  senders together. A sender can be in only one rule with the same action; a
  duplicate is refused with a `Lettermint.ValidationError` (422). A change
  applies to the next inbound message.

  Every function takes the options `timeout:` (milliseconds) last.
  """

  alias Lettermint.{Client, Transport, Types}

  @type result(value) :: {:ok, value} | {:error, Lettermint.Error.t()}

  @doc """
  Lists the inbound rules of a route, in the order they are checked. A route
  has at most 50 rules, so the list is not paginated.
  """
  @spec list(Client.t(), String.t(), keyword()) :: result(Types.InboundRuleListResponse.t())
  def list(%Client{} = client, route_id, options \\ []) do
    Transport.call(client, "GET /routes/{routeId}/inbound-rules", %{
      label: "routes.inbound_rules.list",
      path: %{"routeId" => route_id},
      options: options
    })
  end

  @doc """
  Adds an inbound rule to a route. `body` takes `action` (`"allow"`,
  `"quarantine"` or `"reject"`), `senders` (1 to 1,000 email addresses or
  domains) and an optional `position`, from 1 (checked first). Without a
  position the rule goes below the other rules.
  """
  @spec create(Client.t(), String.t(), Types.CreateInboundRuleRequest.t() | map(), keyword()) ::
          result(Types.InboundRuleMutationResponse.t())
  def create(%Client{} = client, route_id, body, options \\ []) do
    Transport.call(client, "POST /routes/{routeId}/inbound-rules", %{
      label: "routes.inbound_rules.create",
      path: %{"routeId" => route_id},
      body: body,
      options: options
    })
  end

  @doc """
  Changes an inbound rule (`PATCH`). Send only the fields to change: `senders`
  replaces the current senders of the rule, and a new `position` moves the
  other rules to make room.
  """
  @spec update(
          Client.t(),
          String.t(),
          String.t(),
          Types.UpdateInboundRuleRequest.t() | map(),
          keyword()
        ) :: result(Types.InboundRuleMutationResponse.t())
  def update(%Client{} = client, route_id, rule_id, body, options \\ []) do
    Transport.call(client, "PATCH /routes/{routeId}/inbound-rules/{ruleId}", %{
      label: "routes.inbound_rules.update",
      path: %{"routeId" => route_id, "ruleId" => rule_id},
      body: body,
      options: options
    })
  end

  @doc "Deletes an inbound rule. The rules below it move up one position."
  @spec delete(Client.t(), String.t(), String.t(), keyword()) ::
          result(Types.MessageResponse.t())
  def delete(%Client{} = client, route_id, rule_id, options \\ []) do
    Transport.call(client, "DELETE /routes/{routeId}/inbound-rules/{ruleId}", %{
      label: "routes.inbound_rules.delete",
      path: %{"routeId" => route_id, "ruleId" => rule_id},
      options: options
    })
  end
end
