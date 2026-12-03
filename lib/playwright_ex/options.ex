defmodule PlaywrightEx.Options do
  @moduledoc false
  # Turns Elixir keyword options into protocol params.
  #
  # The driver silently ignores unknown keys and rejects `null`, so:
  #   * unknown option names raise `ArgumentError` (typos fail loudly);
  #   * `nil` values are dropped.
  #
  # Only top-level keys are converted (snake_case -> camelCase, or an explicit
  # wire name). Values are left alone, except atoms, which become enum strings
  # (`:no_preference` -> "no-preference"). Nested maps are passed through as
  # given, so user-keyed data such as headers is never rewritten.

  @doc """
  `spec` lists the accepted option names: an atom is camelized, and
  `{name, "wireName"}` gives the wire name explicitly.
  """
  @spec to_params(keyword(), [atom() | {atom(), String.t()}]) :: map()
  def to_params(opts, spec) do
    names =
      Map.new(spec, fn
        {name, wire} -> {name, wire}
        name -> {name, camelize(name)}
      end)

    for {key, value} <- opts, not is_nil(value), into: %{} do
      case Map.fetch(names, key) do
        {:ok, wire} ->
          {wire, value(value)}

        :error ->
          raise ArgumentError,
                "unknown option #{inspect(key)}, expected one of: " <>
                  (names |> Map.keys() |> Enum.sort() |> Enum.map_join(", ", &inspect/1))
      end
    end
  end

  defp value(atom) when is_atom(atom) and not is_boolean(atom),
    do: atom |> Atom.to_string() |> String.replace("_", "-")

  defp value(other), do: other

  defp camelize(name) do
    [first | rest] = name |> Atom.to_string() |> String.split("_")
    Enum.join([first | Enum.map(rest, &String.capitalize/1)])
  end
end
