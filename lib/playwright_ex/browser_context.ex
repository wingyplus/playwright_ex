defmodule PlaywrightEx.BrowserContext do
  @moduledoc "An isolated browser session (cookies, storage, cache) holding pages."

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.{ChannelOwner, Error, Options}

  @impl ChannelOwner
  def init_state(_initializer), do: %{closed: false}

  @impl ChannelOwner
  def handle_event(state, "close", _params), do: %{state | closed: true}
  def handle_event(state, _event, _params), do: state

  @doc "The browser this context belongs to, or `nil` (e.g. persistent contexts)."
  def browser(context) do
    case ChannelOwner.parent(context) do
      %PlaywrightEx.Browser{} = browser -> browser
      _ -> nil
    end
  end

  @doc "The open pages, in creation order."
  def pages(context) do
    context
    |> ChannelOwner.children("Page")
    |> Enum.reject(&PlaywrightEx.Page.closed?/1)
  end

  @doc "Whether the context has been closed (or is gone)."
  def closed?(context), do: not match?(%{closed: false}, ChannelOwner.state(context))

  @doc "Opens a new page in this context."
  @spec new_page(t()) :: {:ok, PlaywrightEx.Page.t()} | {:error, Error.t()}
  def new_page(context) do
    with {:ok, %{"page" => page}} <- ChannelOwner.call(context, "newPage") do
      {:ok, page}
    end
  end

  @doc "Closes the context and all its pages. Closing a closed context is a no-op."
  @spec close(t(), keyword()) :: :ok | {:error, Error.t()}
  def close(context, opts \\ []) do
    case ChannelOwner.call(context, "close", Options.to_params(opts, [:reason])) do
      {:ok, _} -> :ok
      {:error, %Error{name: "TargetClosedError"}} -> :ok
      error -> error
    end
  end
end
