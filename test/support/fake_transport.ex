defmodule PlaywrightEx.FakeTransport do
  @moduledoc false
  @behaviour PlaywrightEx.Transport

  # The test process plays the driver: it receives what the connection
  # sends, and injects server messages with `push/2`.
  def push(conn, message), do: send(conn, {:fake_in, JSON.encode!(message)})
  def exit(conn, status), do: send(conn, {:fake_exit, status})

  @impl true
  def open(opts), do: {:ok, Keyword.fetch!(opts, :test)}
  @impl true
  def send_message(test, payload) do
    send(test, {:sent, JSON.decode!(IO.iodata_to_binary(payload))})
    test
  end

  @impl true
  def handle_info({:fake_in, payload}, test), do: {:messages, [payload], test}
  def handle_info({:fake_exit, status}, test), do: {:exit, {:driver_exited, status}, test}
  def handle_info(_, _), do: :ignore
  @impl true
  def close(test) do
    send(test, :closed)
    :ok
  end
end
