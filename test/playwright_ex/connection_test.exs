defmodule PlaywrightEx.ConnectionTest do
  use ExUnit.Case, async: true

  alias PlaywrightEx.{Connection, Error}

  alias PlaywrightEx.FakeTransport

  defp push(conn, message), do: FakeTransport.push(conn, message)

  setup do
    conn = start_supervised!({Connection, transport: {FakeTransport, test: self()}})
    %{conn: conn}
  end

  defp create(conn, parent, type, guid, initializer \\ %{}) do
    push(conn, %{
      "guid" => parent,
      "method" => "__create__",
      "params" => %{"type" => type, "guid" => guid, "initializer" => initializer}
    })
  end

  defp call_async(conn, guid, method, params \\ %{}, opts \\ []) do
    Task.async(fn -> Connection.send_message(conn, guid, method, params, opts) end)
  end

  test "initialize registers objects created before the response", %{conn: conn} do
    task = Task.async(fn -> Connection.initialize(conn) end)

    assert_receive {:sent,
                    %{
                      "id" => id,
                      "guid" => "",
                      "method" => "initialize",
                      "params" => %{"sdkLanguage" => "javascript"},
                      "metadata" => %{}
                    }}

    create(conn, "", "BrowserType", "browser-type@1", %{"name" => "chromium"})
    create(conn, "", "Playwright", "Playwright", %{"chromium" => %{"guid" => "browser-type@1"}})
    push(conn, %{"id" => id, "result" => %{"playwright" => %{"guid" => "Playwright"}}})

    assert {:ok, %PlaywrightEx.Playwright{guid: "Playwright"}} = Task.await(task)
    assert %{initializer: init} = Connection.get_object(conn, "Playwright")
    assert init["chromium"]["guid"] == "browser-type@1"
    assert %{type: "BrowserType", parent: ""} = Connection.get_object(conn, "browser-type@1")
  end

  test "sends call metadata and matches out-of-order responses", %{conn: conn} do
    t1 = call_async(conn, "page@1", "goto", %{"url" => "a"}, timeout: 1000, title: "goto a")

    assert_receive {:sent,
                    %{"id" => id1, "metadata" => %{"timeout" => 1000, "title" => "goto a"}}}

    t2 = call_async(conn, "page@1", "title")
    assert_receive {:sent, %{"id" => id2}}

    push(conn, %{"id" => id2, "result" => %{"value" => "Title"}})
    push(conn, %{"id" => id1})

    assert Task.await(t2) == {:ok, %{"value" => "Title"}}
    assert Task.await(t1) == {:ok, %{}}
  end

  test "returns server errors with the call log", %{conn: conn} do
    task = call_async(conn, "page@1", "click")
    assert_receive {:sent, %{"id" => id}}

    push(conn, %{
      "id" => id,
      "error" => %{
        "error" => %{
          "name" => "TimeoutError",
          "message" => "Timeout 10ms exceeded",
          "stack" => "s"
        }
      },
      "log" => ["waiting for locator"]
    })

    assert {:error,
            %Error{
              name: "TimeoutError",
              message: "Timeout 10ms exceeded",
              log: ["waiting for locator"]
            }} =
             Task.await(task)
  end

  test "forwards events to subscribers", %{conn: conn} do
    create(conn, "", "Page", "page@1")
    :ok = Connection.subscribe(conn, "page@1")

    push(conn, %{"guid" => "page@1", "method" => "console", "params" => %{"text" => "hi"}})
    push(conn, %{"guid" => "page@2", "method" => "console", "params" => %{}})

    assert_receive {:playwright, "page@1", "console", %{"text" => "hi"}}
    refute_receive {:playwright, "page@2", _, _}

    :ok = Connection.unsubscribe(conn, "page@1")
    push(conn, %{"guid" => "page@1", "method" => "close"})
    refute_receive {:playwright, "page@1", "close", _}
  end

  test "dispose removes the whole subtree and notifies subscribers", %{conn: conn} do
    create(conn, "", "BrowserContext", "context@1")
    create(conn, "context@1", "Page", "page@1")
    create(conn, "page@1", "Frame", "frame@1")
    :ok = Connection.subscribe(conn, "frame@1")

    push(conn, %{"guid" => "context@1", "method" => "__dispose__", "params" => %{}})

    assert_receive {:playwright, "frame@1", "__dispose__", %{}}
    for guid <- ~w(context@1 page@1 frame@1), do: assert(Connection.get_object(conn, guid) == nil)
  end

  test "adopt moves an object to a new parent", %{conn: conn} do
    create(conn, "", "Browser", "browser@1")
    create(conn, "", "BrowserContext", "context@1")

    push(conn, %{
      "guid" => "browser@1",
      "method" => "__adopt__",
      "params" => %{"guid" => "context@1"}
    })

    assert %{parent: "browser@1"} = Connection.get_object(conn, "context@1")

    push(conn, %{"guid" => "browser@1", "method" => "__dispose__", "params" => %{}})
    assert Connection.get_object(conn, "context@1") == nil
  end

  test "nil metadata values are left out", %{conn: conn} do
    task = call_async(conn, "page@1", "goto", %{}, timeout: nil, title: "t")
    assert_receive {:sent, %{"id" => id, "metadata" => metadata}}
    assert metadata == %{"title" => "t"}
    push(conn, %{"id" => id, "result" => %{}})
    assert {:ok, %{}} = Task.await(task)
  end

  test "subscribing to an unknown object is an error", %{conn: conn} do
    assert {:error, :unknown_object} = Connection.subscribe(conn, "page@1")
    assert %{subscribers: subscribers, monitors: monitors} = :sys.get_state(conn)
    assert subscribers == %{} and monitors == %{}
  end

  test "the subscriber monitor is released with its last subscription", %{conn: conn} do
    create(conn, "", "Page", "page@1")
    create(conn, "", "Page", "page@2")
    :ok = Connection.subscribe(conn, "page@1")
    :ok = Connection.subscribe(conn, "page@2")

    :ok = Connection.unsubscribe(conn, "page@1")
    assert %{monitors: %{} = monitors} = :sys.get_state(conn)
    assert Map.has_key?(monitors, self())

    :ok = Connection.unsubscribe(conn, "page@2")
    assert %{subscribers: %{}, monitors: monitors} = :sys.get_state(conn)
    assert monitors == %{}
  end

  test "disposal releases monitors of processes left without subscriptions", %{conn: conn} do
    create(conn, "", "BrowserContext", "context@1")
    create(conn, "context@1", "Page", "page@1")
    create(conn, "", "Page", "page@2")
    :ok = Connection.subscribe(conn, "page@1")

    other =
      spawn_link(fn ->
        :ok = Connection.subscribe(conn, "page@1")
        :ok = Connection.subscribe(conn, "page@2")
        receive do: (:stop -> :ok)
      end)

    :sys.get_state(conn)
    push(conn, %{"guid" => "context@1", "method" => "__dispose__", "params" => %{}})
    assert_receive {:playwright, "page@1", "__dispose__", _}

    # The test process had no other subscription; `other` still has page@2.
    assert %{monitors: monitors, subscribers: subscribers} = :sys.get_state(conn)
    assert Map.keys(monitors) == [other]
    assert subscribers == %{"page@2" => MapSet.new([other])}
    send(other, :stop)
  end

  test "subscriptions are dropped when the subscriber dies", %{conn: conn} do
    create(conn, "", "Page", "page@1")

    {pid, ref} = spawn_monitor(fn -> Connection.subscribe(conn, "page@1") end)
    assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

    assert %{subscribers: subscribers} = :sys.get_state(conn)
    assert subscribers == %{}
  end

  test "driver exit fails pending calls and stops the connection", %{conn: conn} do
    Process.flag(:trap_exit, true)
    ref = Process.monitor(conn)
    task = call_async(conn, "page@1", "goto")
    assert_receive {:sent, _}

    FakeTransport.exit(conn, 1)

    assert {:error, %Error{name: "TargetClosedError"}} = Task.await(task)
    assert_receive {:DOWN, ^ref, :process, ^conn, {:shutdown, {:driver_exited, 1}}}
    assert_receive :closed
  end

  test "stop fails pending calls", %{conn: conn} do
    task = call_async(conn, "page@1", "goto")
    assert_receive {:sent, _}

    :ok = Connection.stop(conn)

    assert {:error, %Error{name: "TargetClosedError"}} = Task.await(task)
    assert_receive :closed
  end

  test "unencodable params raise in the caller, not the connection", %{conn: conn} do
    assert_raise Protocol.UndefinedError, fn ->
      Connection.send_message(conn, "page@1", "goto", %{"url" => {:not, :json}})
    end

    task = call_async(conn, "page@1", "title")
    assert_receive {:sent, %{"id" => id, "guid" => "page@1", "params" => %{}}}
    push(conn, %{"id" => id, "result" => %{"value" => "ok"}})
    assert Task.await(task) == {:ok, %{"value" => "ok"}}
  end
end
