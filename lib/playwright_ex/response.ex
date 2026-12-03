defmodule PlaywrightEx.Response do
  @moduledoc "A network response. All fields come from the initializer."

  use PlaywrightEx.ChannelOwner

  alias PlaywrightEx.ChannelOwner

  def url(response), do: init(response, "url")
  def status(response), do: init(response, "status")
  def status_text(response), do: init(response, "statusText")

  @doc "`true` for status 0 (e.g. cached) or 200-299."
  def ok?(response) do
    status = status(response)
    status == 0 or (is_integer(status) and status in 200..299)
  end

  @doc """
  Response headers as a map with lowercase names.

  Repeated headers are joined with `", "`, except `set-cookie`, whose values
  may themselves contain commas: those are joined with `"\\n"`, as in the
  other Playwright clients.
  """
  def headers(response), do: headers_map(init(response, "headers"))

  @doc "The request that produced this response."
  def request(response), do: ChannelOwner.ref(response, init(response, "request"))

  @doc false
  def headers_map(nil), do: %{}

  def headers_map(headers) do
    Enum.reduce(headers, %{}, fn %{"name" => name, "value" => value}, acc ->
      name = String.downcase(name)
      separator = if name == "set-cookie", do: "\n", else: ", "
      Map.update(acc, name, value, &(&1 <> separator <> value))
    end)
  end

  defp init(owner, key), do: (ChannelOwner.initializer(owner) || %{})[key]
end
