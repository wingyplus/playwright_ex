defmodule PlaywrightEx.Browser do
  @moduledoc "A launched browser."

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.{ChannelOwner, Error, Options}

  @context_options [
    :viewport,
    :screen,
    :user_agent,
    :locale,
    :timezone_id,
    :geolocation,
    :permissions,
    :offline,
    :device_scale_factor,
    :is_mobile,
    :has_touch,
    :color_scheme,
    :reduced_motion,
    :forced_colors,
    :contrast,
    :accept_downloads,
    :strict_selectors,
    :service_workers,
    :proxy,
    no_viewport: "noDefaultViewport",
    ignore_https_errors: "ignoreHTTPSErrors",
    java_script_enabled: "javaScriptEnabled",
    bypass_csp: "bypassCSP",
    extra_http_headers: "extraHTTPHeaders",
    base_url: "baseURL"
  ]

  @impl ChannelOwner
  def init_state(_initializer), do: %{connected: true}

  @impl ChannelOwner
  def handle_event(state, "close", _params), do: %{state | connected: false}
  def handle_event(state, _event, _params), do: state

  @doc "The browser version string."
  def version(browser), do: init(browser, "version")

  @doc "The engine name: `\"chromium\"`, `\"firefox\"` or `\"webkit\"`."
  def browser_name(browser), do: init(browser, "browserName")

  @doc "Whether the browser is still connected."
  def connected?(browser), do: match?(%{connected: true}, ChannelOwner.state(browser))

  @doc "The open browser contexts, in creation order."
  def contexts(browser) do
    # A context is marked closed by its `close` event, slightly before the
    # `__dispose__` that removes it.
    browser
    |> ChannelOwner.children("BrowserContext")
    |> Enum.reject(&PlaywrightEx.BrowserContext.closed?/1)
  end

  @doc """
  Creates a new, isolated browser context.

  ## Options

    * `:viewport` - `%{width: w, height: h}`; `:no_viewport` - `true` to
      disable the fixed viewport.
    * `:extra_http_headers` - a map of headers sent with every request.
    * `:accept_downloads` - boolean.
    * `:color_scheme`, `:reduced_motion`, `:forced_colors`, `:contrast` -
      atoms such as `:dark` or `:no_preference`.
    * `:screen`, `:user_agent`, `:locale`, `:timezone_id`, `:geolocation`,
      `:permissions`, `:offline`, `:device_scale_factor`, `:is_mobile`,
      `:has_touch`, `:ignore_https_errors`, `:java_script_enabled`,
      `:bypass_csp`, `:base_url`, `:strict_selectors`, `:service_workers`,
      `:proxy`
  """
  @spec new_context(t(), keyword()) ::
          {:ok, PlaywrightEx.BrowserContext.t()} | {:error, Error.t()}
  def new_context(browser, opts \\ []) do
    opts =
      opts
      |> Keyword.update(:extra_http_headers, nil, &headers_to_array/1)
      |> Keyword.update(:accept_downloads, nil, fn
        nil -> nil
        true -> "accept"
        false -> "deny"
      end)

    with {:ok, %{"context" => context}} <-
           ChannelOwner.call(browser, "newContext", Options.to_params(opts, @context_options)) do
      {:ok, context}
    end
  end

  @doc "Closes the browser and all its pages. Closing a closed browser is a no-op."
  @spec close(t(), keyword()) :: :ok | {:error, Error.t()}
  def close(browser, opts \\ []) do
    case ChannelOwner.call(browser, "close", Options.to_params(opts, [:reason])) do
      {:ok, _} -> :ok
      {:error, %Error{name: "TargetClosedError"}} -> :ok
      error -> error
    end
  end

  defp headers_to_array(nil), do: nil

  defp headers_to_array(headers),
    do: Enum.map(headers, fn {k, v} -> %{"name" => to_string(k), "value" => to_string(v)} end)

  defp init(owner, key), do: (ChannelOwner.initializer(owner) || %{})[key]
end
