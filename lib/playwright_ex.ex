defmodule PlaywrightEx do
  @moduledoc """
  Playwright for Elixir.

      {:ok, playwright} = PlaywrightEx.start()
      {:ok, browser} = PlaywrightEx.BrowserType.launch(PlaywrightEx.Playwright.chromium(playwright))
      {:ok, context} = PlaywrightEx.Browser.new_context(browser)
      {:ok, page} = PlaywrightEx.BrowserContext.new_page(context)
      {:ok, _response} = PlaywrightEx.Page.goto(page, "https://example.com")
      {:ok, "Example Domain"} = PlaywrightEx.Page.title(page)
      :ok = PlaywrightEx.stop(playwright)

  Layers:

    * `PlaywrightEx.Connection` - the driver process and the RPC protocol.
    * `PlaywrightEx.ChannelOwner` - remote objects as struct handles.
    * `PlaywrightEx.Page`, `PlaywrightEx.Frame`, ... - the API.
  """

  alias PlaywrightEx.Connection

  @doc """
  Starts a driver and returns the `%PlaywrightEx.Playwright{}` root object.

  On success the driver is linked to the caller: if the caller crashes, the
  driver and its browsers go down with it. A caller that exits normally
  should call `stop/1`. To run the driver under a supervisor, start
  `PlaywrightEx.Connection` there and call `PlaywrightEx.Connection.initialize/1`.

  Failures (e.g. no driver at `:driver_path`) are returned as
  `{:error, reason}` without crashing the caller.

  Takes the options of `PlaywrightEx.Connection.start_link/1`
  (e.g. `:driver_path`).
  """
  @spec start(keyword()) :: {:ok, PlaywrightEx.Playwright.t()} | {:error, term()}
  def start(opts \\ []) do
    with {:ok, conn} <- Connection.start(opts) do
      case Connection.initialize(conn) do
        {:ok, playwright} ->
          Process.link(conn)
          {:ok, playwright}

        {:error, _} = error ->
          Connection.stop(conn)
          error
      end
    end
  end

  @doc "Closes every browser and stops the driver."
  @spec stop(PlaywrightEx.Playwright.t()) :: :ok
  def stop(%PlaywrightEx.Playwright{connection: conn}), do: Connection.stop(conn)
end
