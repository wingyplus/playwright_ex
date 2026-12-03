defmodule PlaywrightEx.BrowserTest do
  use ExUnit.Case, async: true

  alias PlaywrightEx.{Browser, BrowserContext, BrowserType, Frame, Page, Playwright, Response}

  @moduletag :browser
  @moduletag timeout: 120_000

  setup do
    {:ok, playwright} = PlaywrightEx.start()
    on_exit(fn -> Process.alive?(playwright.connection) && PlaywrightEx.stop(playwright) end)

    launch_opts =
      if channel = System.get_env("PLAYWRIGHT_CHANNEL"), do: [channel: channel], else: []

    {:ok, browser} = BrowserType.launch(Playwright.chromium(playwright), launch_opts)
    %{playwright: playwright, browser: browser}
  end

  test "launch, navigate, inspect, screenshot, close", %{browser: browser} do
    assert Browser.connected?(browser)
    assert Browser.browser_name(browser) == "chromium"

    {:ok, context} = Browser.new_context(browser, viewport: %{width: 800, height: 600})
    {:ok, page} = BrowserContext.new_page(context)
    assert Browser.contexts(browser) == [context]
    assert BrowserContext.browser(context) == browser
    assert Page.context(page) == context
    assert Page.viewport_size(page) == %{"width" => 800, "height" => 600}

    html = "<title>Hello</title><iframe name='child' src='data:text/html,x'></iframe>"
    assert {:ok, nil} = Page.goto(page, "data:text/html," <> html)
    assert {:ok, "Hello"} = Page.title(page)
    assert Page.url(page) == "data:text/html," <> html

    main = Page.main_frame(page)
    assert [^main, child] = Page.frames(page)
    assert Frame.name(child) == "child"
    assert Frame.page(child) == page
    assert Frame.parent_frame(child) == main
    assert Frame.child_frames(main) == [child]
    assert "load" in Frame.load_states(main)

    assert {:ok, <<0x89, "PNG", _::binary>>} = Page.screenshot(page)

    {:ok, page2} = BrowserContext.new_page(context)
    assert BrowserContext.pages(context) == [page, page2]

    assert :ok = Page.close(page)
    assert Page.closed?(page)
    assert BrowserContext.pages(context) == [page2]
    assert :ok = Page.close(page)

    assert :ok = Browser.close(browser)
    refute Browser.connected?(browser)
  end

  test "goto returns the HTTP response", %{browser: browser} do
    bypass = open_bypass()

    Bypass.expect_once(bypass, "GET", "/", fn conn ->
      conn
      |> Plug.Conn.put_resp_content_type("text/html")
      |> Plug.Conn.put_resp_header("x-test", "yes")
      |> Plug.Conn.resp(200, "<title>Served</title>")
    end)

    {:ok, context} = Browser.new_context(browser)
    {:ok, page} = BrowserContext.new_page(context)

    {:ok, response} = Page.goto(page, url(bypass, "/"))
    assert %Response{} = response
    assert Response.status(response) == 200
    assert Response.ok?(response)
    assert Response.headers(response)["x-test"] == "yes"
    assert PlaywrightEx.Request.method(Response.request(response)) == "GET"
    assert {:ok, "Served"} = Page.title(page)
  end

  test "redirects and error statuses", %{browser: browser} do
    bypass = open_bypass()

    Bypass.expect_once(bypass, "GET", "/old", fn conn ->
      conn
      |> Plug.Conn.put_resp_header("location", "/missing")
      |> Plug.Conn.resp(302, "")
    end)

    Bypass.expect_once(bypass, "GET", "/missing", fn conn ->
      Plug.Conn.resp(conn, 404, "<title>Not here</title>")
    end)

    {:ok, context} = Browser.new_context(browser)
    {:ok, page} = BrowserContext.new_page(context)

    # A 404 is a successful navigation, not an error.
    {:ok, response} = Page.goto(page, url(bypass, "/old"))
    assert Response.status(response) == 404
    refute Response.ok?(response)
    assert Response.url(response) == url(bypass, "/missing")

    request = Response.request(response)
    assert PlaywrightEx.Request.navigation_request?(request)

    assert PlaywrightEx.Request.url(PlaywrightEx.Request.redirected_from(request)) ==
             url(bypass, "/old")

    assert Page.url(page) == url(bypass, "/missing")
  end

  test "connection errors come back as error tuples", %{browser: browser} do
    bypass = open_bypass()
    Bypass.down(bypass)

    {:ok, context} = Browser.new_context(browser)
    {:ok, page} = BrowserContext.new_page(context)

    assert {:error, %PlaywrightEx.Error{message: message}} =
             Page.goto(page, url(bypass, "/"), timeout: 10_000)

    assert message =~ "ERR_CONNECTION_REFUSED"
  end

  # Chrome may fetch /favicon.ico after a page loads; answer it so Bypass
  # does not count it as an unexpected request.
  defp open_bypass do
    bypass = Bypass.open()
    Bypass.stub(bypass, "GET", "/favicon.ico", &Plug.Conn.resp(&1, 404, ""))
    bypass
  end

  defp url(bypass, path), do: "http://127.0.0.1:#{bypass.port}#{path}"
end
