defmodule PlaywrightEx.Playwright do
  @moduledoc """
  The root object returned by `PlaywrightEx.start/1`. Gives access to the
  browser types.
  """

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.ChannelOwner

  @doc "The Chromium `PlaywrightEx.BrowserType`."
  def chromium(playwright), do: browser_type(playwright, "chromium")

  @doc "The Firefox `PlaywrightEx.BrowserType`."
  def firefox(playwright), do: browser_type(playwright, "firefox")

  @doc "The WebKit `PlaywrightEx.BrowserType`."
  def webkit(playwright), do: browser_type(playwright, "webkit")

  defp browser_type(playwright, name) do
    ChannelOwner.ref(playwright, (ChannelOwner.initializer(playwright) || %{})[name])
  end
end
