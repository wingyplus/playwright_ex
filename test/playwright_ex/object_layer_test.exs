defmodule PlaywrightEx.ObjectLayerTest do
  # The test process plays the driver through FakeTransport, replaying the
  # message sequences recorded from the real 1.65 driver.
  use ExUnit.Case, async: true

  alias PlaywrightEx.{
    Browser,
    BrowserContext,
    BrowserType,
    Connection,
    FakeTransport,
    Frame,
    Page,
    Playwright,
    Response
  }

  setup do
    conn = start_supervised!({Connection, transport: {FakeTransport, test: self()}})
    task = Task.async(fn -> Connection.initialize(conn) end)
    assert_receive {:sent, %{"id" => id, "method" => "initialize"}}
    create("", "BrowserType", "browser-type@chromium", %{"name" => "chromium"}, conn)

    create(
      "",
      "Playwright",
      "Playwright",
      %{"chromium" => %{"guid" => "browser-type@chromium"}},
      conn
    )

    FakeTransport.push(conn, %{
      "id" => id,
      "result" => %{"playwright" => %{"guid" => "Playwright"}}
    })

    {:ok, playwright} = Task.await(task)
    %{conn: conn, playwright: playwright}
  end

  defp create(parent, type, guid, initializer, conn) do
    FakeTransport.push(conn, %{
      "guid" => parent,
      "method" => "__create__",
      "params" => %{"type" => type, "guid" => guid, "initializer" => initializer}
    })
  end

  defp event(conn, guid, method, params \\ %{}),
    do: FakeTransport.push(conn, %{"guid" => guid, "method" => method, "params" => params})

  # Runs `fun` in a task, asserts the call it sends, lets `server` push
  # messages (creates, events), then replies with `result`.
  defp roundtrip(conn, fun, server \\ fn _ -> :ok end, result \\ %{}) do
    task = Task.async(fun)
    assert_receive {:sent, %{"id" => id} = sent}
    server.(sent)
    FakeTransport.push(conn, %{"id" => id, "result" => result})
    {sent, Task.await(task)}
  end

  defp launch(conn, playwright) do
    {_, {:ok, browser}} =
      roundtrip(
        conn,
        fn -> BrowserType.launch(Playwright.chromium(playwright)) end,
        fn _ ->
          create("browser-type@chromium", "Browser", "browser@1", %{"version" => "1"}, conn)
        end,
        %{"browser" => %{"guid" => "browser@1"}}
      )

    browser
  end

  defp new_context(conn, browser) do
    {_, {:ok, context}} =
      roundtrip(
        conn,
        fn -> Browser.new_context(browser) end,
        fn _ -> create("browser@1", "BrowserContext", "context@1", %{}, conn) end,
        %{"context" => %{"guid" => "context@1"}}
      )

    context
  end

  # Mirrors the real driver: frame created under the context, page created,
  # frame adopted by the page, `page` event on the context, then the result.
  defp new_page(conn, context, n) do
    {_, {:ok, page}} =
      roundtrip(
        conn,
        fn -> BrowserContext.new_page(context) end,
        fn _ ->
          create(
            "context@1",
            "Frame",
            "frame@#{n}",
            %{"url" => "about:blank", "name" => "", "loadStates" => ["commit"]},
            conn
          )

          create(
            "context@1",
            "Page",
            "page@#{n}",
            %{
              "mainFrame" => %{"guid" => "frame@#{n}"},
              "isClosed" => false,
              "viewportSize" => %{"width" => 1280, "height" => 720}
            },
            conn
          )

          FakeTransport.push(conn, %{
            "guid" => "page@#{n}",
            "method" => "__adopt__",
            "params" => %{"guid" => "frame@#{n}"}
          })

          event(conn, "context@1", "page", %{"page" => %{"guid" => "page@#{n}"}})
        end,
        %{"page" => %{"guid" => "page@#{n}"}}
      )

    page
  end

  defp setup_page(%{conn: conn, playwright: playwright}) do
    browser = launch(conn, playwright)
    context = new_context(conn, browser)
    %{browser: browser, context: context, page: new_page(conn, context, 1)}
  end

  test "root object gives browser types", %{playwright: playwright} do
    chromium = Playwright.chromium(playwright)
    assert %BrowserType{guid: "browser-type@chromium"} = chromium
    assert BrowserType.name(chromium) == "chromium"
    assert Playwright.firefox(playwright) == nil
  end

  test "launch converts options and sends the launch timeout", %{playwright: playwright} do
    chromium = Playwright.chromium(playwright)

    task =
      Task.async(fn ->
        BrowserType.launch(chromium,
          channel: "chrome",
          slow_mo: nil,
          handle_sigint: false,
          ignore_default_args: true,
          env: %{"FOO" => "bar"}
        )
      end)

    assert_receive {:sent, %{"method" => "launch", "params" => params, "metadata" => metadata}}
    Task.shutdown(task, :brutal_kill)

    assert params == %{
             "channel" => "chrome",
             "headless" => true,
             "handleSIGINT" => false,
             "ignoreAllDefaultArgs" => true,
             "env" => [%{"name" => "FOO", "value" => "bar"}]
           }

    assert metadata == %{"timeout" => 180_000}
  end

  test "unknown options raise before anything is sent", %{playwright: playwright} do
    assert_raise ArgumentError, ~r/unknown option :hedless/, fn ->
      BrowserType.launch(Playwright.chromium(playwright), hedless: false)
    end

    refute_receive {:sent, _}
  end

  test "results resolve to handle structs", ctx do
    %{browser: browser, context: context, page: page} = setup_page(ctx)

    assert %Browser{guid: "browser@1"} = browser
    assert Browser.version(browser) == "1"
    assert Browser.contexts(browser) == [context]
    assert BrowserContext.browser(context) == browser
    assert %Page{guid: "page@1"} = page
    assert Page.context(page) == context
    assert %Frame{guid: "frame@1"} = Page.main_frame(page)
    assert Frame.page(Page.main_frame(page)) == page
    assert Page.viewport_size(page) == %{"width" => 1280, "height" => 720}
  end

  test "a closed context leaves Browser.contexts before it is disposed", %{conn: conn} = ctx do
    %{browser: browser, context: context} = setup_page(ctx)

    event(conn, context.guid, "close")
    # Events are processed asynchronously; wait until the connection has.
    :sys.get_state(conn)
    assert BrowserContext.closed?(context)
    assert Browser.contexts(browser) == []

    event(conn, context.guid, "__dispose__")
    assert Browser.contexts(browser) == []
  end

  test "handle structs encode as guid references", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)
    frame = Page.main_frame(page)

    task = Task.async(fn -> Connection.send_message(conn, "page@1", "x", %{"frame" => frame}) end)
    assert_receive {:sent, %{"params" => %{"frame" => %{"guid" => "frame@1"}}}}
    Task.shutdown(task, :brutal_kill)
  end

  test "generic handles for unmodelled types also encode as guids", %{conn: conn} do
    create("", "Tracing", "tracing@1", %{}, conn)

    handle =
      PlaywrightEx.ChannelOwner.ref(
        %{connection: conn, table: Connection.table(conn)},
        "tracing@1"
      )

    assert %PlaywrightEx.ChannelOwner{type: "Tracing"} = handle
    assert JSON.encode!(%{"t" => handle}) == ~s({"t":{"guid":"tracing@1"}})
  end

  test "start/1 returns driver errors without killing the caller" do
    assert {:error, {:driver_not_found, "/nonexistent/cli.js"}} =
             PlaywrightEx.start(driver_path: "/nonexistent")
  end

  test "frame state follows navigated and loadstate events", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)
    frame = Page.main_frame(page)
    assert Page.url(page) == "about:blank"

    event(conn, "frame@1", "loadstate", %{"remove" => "commit"})
    event(conn, "frame@1", "loadstate", %{"add" => "commit"})

    event(conn, "frame@1", "navigated", %{
      "url" => "https://a.test/",
      "name" => "main",
      "newDocument" => %{}
    })

    event(conn, "frame@1", "loadstate", %{"add" => "load"})

    {_, {:ok, "T"}} =
      roundtrip(conn, fn -> Page.title(page) end, fn _ -> :ok end, %{"value" => "T"})

    assert Page.url(page) == "https://a.test/"
    assert Frame.name(frame) == "main"
    assert Frame.load_states(frame) == ["commit", "load"]
  end

  test "frames follow attach and detach", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)
    main = Page.main_frame(page)

    create(
      "page@1",
      "Frame",
      "frame@child",
      %{"url" => "", "name" => "", "parentFrame" => %{"guid" => "frame@1"}, "loadStates" => []},
      conn
    )

    event(conn, "page@1", "frameAttached", %{"frame" => %{"guid" => "frame@child"}})
    _ = Connection.table(conn)

    [^main, child] = Page.frames(page)
    assert Frame.parent_frame(child) == main
    assert Frame.child_frames(main) == [child]
    refute Frame.detached?(child)

    event(conn, "page@1", "frameDetached", %{"frame" => %{"guid" => "frame@child"}})
    _ = Connection.table(conn)

    assert Page.frames(page) == [main]
    assert Frame.child_frames(main) == []
    assert Frame.detached?(child)
  end

  test "pages keep creation order and closed pages drop out", %{conn: conn} = ctx do
    %{context: context, page: page1} = setup_page(ctx)
    page2 = new_page(conn, context, 2)
    page3 = new_page(conn, context, 3)
    assert BrowserContext.pages(context) == [page1, page2, page3]

    # Recorded close sequence: close event, dispose, then the response.
    {sent, :ok} =
      roundtrip(conn, fn -> Page.close(page2) end, fn _ ->
        event(conn, "page@2", "close")
        event(conn, "page@2", "__dispose__")
      end)

    assert sent["guid"] == "page@2"
    assert Page.closed?(page2)
    assert Page.url(page2) == nil
    assert Page.frames(page2) == []
    assert {:error, %PlaywrightEx.Error{name: "TargetClosedError"}} = Page.title(page2)
    assert BrowserContext.pages(context) == [page1, page3]
    refute Page.closed?(page1)
  end

  test "goto returns a response handle", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)

    {sent, {:ok, response}} =
      roundtrip(
        conn,
        fn -> Page.goto(page, "https://a.test/", timeout: 5000) end,
        fn _ ->
          create(
            "frame@1",
            "Request",
            "request@1",
            %{
              "url" => "https://a.test/",
              "method" => "GET",
              "headers" => [],
              "isNavigationRequest" => true,
              "resourceType" => "document"
            },
            conn
          )

          create(
            "request@1",
            "Response",
            "response@1",
            %{
              "request" => %{"guid" => "request@1"},
              "url" => "https://a.test/",
              "status" => 200,
              "statusText" => "OK",
              "headers" => [
                %{"name" => "Set-Cookie", "value" => "a=1"},
                %{"name" => "set-cookie", "value" => "b=2"}
              ]
            },
            conn
          )
        end,
        %{"response" => %{"guid" => "response@1"}}
      )

    assert sent["guid"] == "frame@1"
    assert sent["params"] == %{"url" => "https://a.test/", "waitUntil" => "load"}
    assert sent["metadata"] == %{"timeout" => 5000}

    assert Response.status(response) == 200
    assert Response.ok?(response)
    assert Response.headers(response) == %{"set-cookie" => "a=1\nb=2"}
    assert PlaywrightEx.Request.method(Response.request(response)) == "GET"
  end

  test "goto without a response returns nil", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)
    assert {_, {:ok, nil}} = roundtrip(conn, fn -> Page.goto(page, "about:blank") end)
  end

  test "screenshot decodes the image and writes :path", %{conn: conn} = ctx do
    %{page: page} = setup_page(ctx)
    path = Path.join(System.tmp_dir!(), "pw_ex_#{System.unique_integer([:positive])}.jpg")
    on_exit(fn -> File.rm(path) end)

    {sent, {:ok, "IMG"}} =
      roundtrip(
        conn,
        fn -> Page.screenshot(page, path: path, full_page: true) end,
        fn _ -> :ok end,
        %{
          "binary" => Base.encode64("IMG")
        }
      )

    assert sent["params"] == %{"type" => "jpeg", "fullPage" => true}
    assert File.read!(path) == "IMG"
  end

  test "subscribers get events with resolved handles", %{conn: conn} = ctx do
    %{context: context} = setup_page(ctx)
    :ok = Connection.subscribe(conn, context.guid)
    page2 = new_page(conn, context, 2)
    assert_receive {:playwright, "context@1", "page", %{"page" => ^page2}}
  end

  test "accessors degrade once the connection is gone", %{conn: conn} = ctx do
    %{context: context, page: page} = setup_page(ctx)
    :ok = Connection.stop(conn)

    assert Page.closed?(page)
    assert Page.url(page) == nil
    assert BrowserContext.pages(context) == []
    refute PlaywrightEx.ChannelOwner.alive?(page)
  end
end
