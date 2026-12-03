defmodule PlaywrightEx.Transport.Port do
  @moduledoc """
  Transport that spawns `node cli.js run-driver` and talks to it over stdio.

  Shutdown relies on the driver's own behaviour: when its stdin closes
  (`Port.close/1`, or the owning process dying, or even the whole VM being
  killed) it closes its browsers and exits.

  The driver's stderr is not captured; it goes to the VM's stderr. That is
  where `DEBUG=pw:*` logs appear.

  ## Options

    * `:driver_path` - directory containing the driver's `cli.js`
      (an installed `playwright-core` package). See `PlaywrightEx.Driver`.
    * `:node_path` - the `node` executable. Defaults to `node` on `PATH`.
    * `:env` - extra environment variables, as `[{"NAME", "value"}]`.
    * `:max_frame_size` - the largest message accepted from the driver, in
      bytes (default 512 MiB). A larger one stops the connection with
      `{:frame_too_large, size, max}`.
  """

  @behaviour PlaywrightEx.Transport

  alias PlaywrightEx.Driver
  alias PlaywrightEx.Transport.Frame

  defstruct [:port, :decoder]

  @impl true
  def open(opts) do
    with {:ok, node} <- Driver.node_path(opts),
         {:ok, cli} <- Driver.cli_path(opts) do
      env = for {k, v} <- Keyword.get(opts, :env, []), do: {to_charlist(k), to_charlist(v)}

      port =
        Port.open({:spawn_executable, node}, [
          :binary,
          :exit_status,
          :use_stdio,
          :hide,
          args: [cli, "run-driver"],
          env: env
        ])

      {:ok, %__MODULE__{port: port, decoder: Frame.new(Keyword.take(opts, [:max_frame_size]))}}
    end
  end

  @impl true
  def send_message(%__MODULE__{port: port} = state, payload) do
    Port.command(port, Frame.encode(payload))
    state
  rescue
    # The port already closed; its :exit_status message is on the way and
    # the connection will fail the pending call when it arrives.
    ArgumentError -> state
  end

  @impl true
  def handle_info({port, {:data, chunk}}, %__MODULE__{port: port} = state) do
    case Frame.decode(state.decoder, chunk) do
      {:ok, payloads, decoder} -> {:messages, payloads, %{state | decoder: decoder}}
      {:error, reason} -> {:exit, reason, state}
    end
  end

  def handle_info({port, {:exit_status, status}}, %__MODULE__{port: port} = state) do
    {:exit, {:driver_exited, status}, state}
  end

  def handle_info(_msg, _state), do: :ignore

  @impl true
  def close(%__MODULE__{port: port}) do
    Port.close(port)
    :ok
  rescue
    ArgumentError -> :ok
  end
end
