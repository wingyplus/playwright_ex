defmodule PlaywrightEx.IntegrationTest do
  use ExUnit.Case, async: true

  alias PlaywrightEx.{Connection, Error}

  @moduletag :integration

  test "handshake with the real driver" do
    conn = start_supervised!(Connection)

    assert {:ok, %PlaywrightEx.Playwright{guid: guid}} = Connection.initialize(conn)
    assert %{type: "Playwright", initializer: init} = Connection.get_object(conn, guid)
    chromium = Connection.get_object(conn, init["chromium"]["guid"])
    assert %{type: "BrowserType", initializer: %{"name" => "chromium"}} = chromium

    # A protocol-level error comes back as an error tuple, not a crash.
    assert {:error, %Error{message: message}} =
             Connection.send_message(conn, chromium.guid, "noSuchMethod")

    assert message =~ "noSuchMethod"
  end

  test "stopping the connection makes the driver exit" do
    conn = start_supervised!(Connection, restart: :temporary)
    {:ok, _} = Connection.initialize(conn)
    %{transport_state: %{port: port}} = :sys.get_state(conn)
    {:os_pid, os_pid} = Port.info(port, :os_pid)

    :ok = Connection.stop(conn)

    # The OS process is outside the VM, so there is nothing to monitor: poll
    # until it is gone, with a generous deadline.
    assert eventually(fn -> not os_process_alive?(os_pid) end, 10_000)
  end

  test "killing the driver stops the connection" do
    conn = start_supervised!(Connection, restart: :temporary)
    {:ok, _} = Connection.initialize(conn)
    ref = Process.monitor(conn)
    %{transport_state: %{port: port}} = :sys.get_state(conn)
    {:os_pid, os_pid} = Port.info(port, :os_pid)

    kill_os_process(os_pid)

    assert_receive {:DOWN, ^ref, :process, ^conn, {:shutdown, {:driver_exited, _}}}, 5000
  end

  defp os_process_alive?(pid) do
    case :os.type() do
      {:win32, _} ->
        {out, 0} = System.cmd("tasklist", ["/FI", "PID eq #{pid}", "/NH", "/FO", "CSV"])
        String.contains?(out, ~s("#{pid}"))

      _ ->
        {_, status} = System.cmd("kill", ["-0", to_string(pid)], stderr_to_stdout: true)
        status == 0
    end
  end

  defp kill_os_process(pid) do
    case :os.type() do
      {:win32, _} -> System.cmd("taskkill", ["/F", "/PID", to_string(pid)])
      _ -> System.cmd("kill", ["-9", to_string(pid)])
    end
  end

  defp eventually(fun, timeout) do
    deadline = System.monotonic_time(:millisecond) + timeout

    Stream.repeatedly(fn ->
      ok = fun.()
      unless ok, do: Process.sleep(50)
      ok
    end)
    |> Enum.find(fn ok -> ok or System.monotonic_time(:millisecond) > deadline end)
  end
end
