defmodule PlaywrightEx.Transport do
  @moduledoc """
  Behaviour for the byte pipe between `PlaywrightEx.Connection` and the driver.

  A transport is not a process. Its state lives inside the connection, and
  any messages it produces (for example port data) are delivered to the
  connection's mailbox and handed back through `c:handle_info/2`.
  """

  @type state :: term()

  @doc "Opens the transport. Called from inside the connection process."
  @callback open(opts :: keyword()) :: {:ok, state()} | {:error, term()}

  @doc "Sends one JSON-encoded message (unframed)."
  @callback send_message(state(), payload :: iodata()) :: state()

  @doc """
  Interprets a message received by the connection process.

    * `{:messages, payloads, state}` - zero or more complete JSON payloads
    * `{:exit, reason, state}` - the other side is gone
    * `:ignore` - the message does not belong to this transport
  """
  @callback handle_info(msg :: term(), state()) ::
              {:messages, [binary()], state()} | {:exit, term(), state()} | :ignore

  @doc "Closes the transport."
  @callback close(state()) :: :ok
end
