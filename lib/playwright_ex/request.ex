defmodule PlaywrightEx.Request do
  @moduledoc "A network request. All fields come from the initializer."

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.ChannelOwner

  def url(request), do: init(request, "url")
  def method(request), do: init(request, "method")
  def resource_type(request), do: init(request, "resourceType")
  def navigation_request?(request), do: init(request, "isNavigationRequest") == true

  @doc "Request headers as a map with lowercase names (duplicates joined with `, `)."
  def headers(request), do: PlaywrightEx.Response.headers_map(init(request, "headers"))

  @doc "The request body, or `nil`."
  def post_data(request) do
    case init(request, "postData") do
      nil -> nil
      base64 -> Base.decode64!(base64)
    end
  end

  def frame(request), do: ChannelOwner.ref(request, init(request, "frame"))
  def redirected_from(request), do: ChannelOwner.ref(request, init(request, "redirectedFrom"))

  defp init(owner, key), do: (ChannelOwner.initializer(owner) || %{})[key]
end
