defmodule PlaywrightEx.Error do
  @moduledoc """
  An error returned by the Playwright driver, or a local connection failure.

  `name` mirrors the JavaScript error name, e.g. `"Error"`, `"TimeoutError"`
  or `"TargetClosedError"`. `log` is the server-side call log, if any.
  """

  defexception [:message, name: "Error", stack: nil, log: []]

  @type t :: %__MODULE__{
          message: String.t(),
          name: String.t(),
          stack: String.t() | nil,
          log: [String.t()]
        }

  @doc false
  def from_response(%{"error" => serialized} = response) do
    log = Map.get(response, "log", [])

    case serialized do
      %{"error" => %{} = e} ->
        %__MODULE__{
          message: Map.get(e, "message", ""),
          name: Map.get(e, "name", "Error"),
          stack: Map.get(e, "stack"),
          log: log
        }

      # A non-Error value was thrown; it is sent as a SerializedValue.
      other ->
        %__MODULE__{message: "Thrown value: " <> inspect(Map.get(other, "value")), log: log}
    end
  end
end
